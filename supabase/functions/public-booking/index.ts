import { createClient } from "@supabase/supabase-js";
import { emailRateKey, isValidEmail } from "../_shared/email.ts";
import { BodyTooLargeError, isValidYmd, parseIsoInstant, readBodyWithLimit } from "../_shared/input.ts";

// -----------------------------------------------------------------------------
// public-booking
//
// Punto de entrada ÚNICO de las páginas públicas (/reservas/<slug>, /cancelar/<token> y
// /verificar/<token>). El navegador es anónimo y NO tiene acceso directo a ninguna tabla: esta
// función valida la entrada, aplica límites de uso, verifica el CAPTCHA en el servidor y llama a
// funciones SQL que solo puede ejecutar service_role (docs/sql/10, 11 y 14). La clave service_role
// vive únicamente en el entorno de la función.
//
// Acciones (POST JSON { action, ... }):
//   clinic        { slug }
//   availability  { slug, service_id, professional_id?, from, to }
//   book          { slug, service_id, professional_id?, starts_at, first_name, last_name, phone, email,
//                   captcha_token, website (trampa, debe ir vacío), elapsed_ms }
//   verify_info   { token }      verify   { token }
//   cancel_info   { token }      cancel   { token, reason? }
//
// Secretos/variables (docs/seguridad-correo-y-reservas.md):
//   SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY  (los inyecta Supabase)
//   RATE_LIMIT_SALT            obligatoria (sin ella la función responde 503)
//   TURNSTILE_SECRET_KEY       obligatoria para reservar (sin ella "book" responde 503)
//   TURNSTILE_ALLOWED_HOSTNAMES opcional, lista separada por comas
//   TURNSTILE_EXPECTED_ACTION  opcional, por defecto "book" ("" la desactiva: claves de prueba)
//   TRUSTED_IP_HEADER          opcional. Vacía por defecto: NO se confía en ninguna cabecera de IP
//   ALLOWED_ORIGINS            opcional
//
// Se despliega con verify_jwt = false porque es pública a propósito (ver supabase/config.jsonc).
// -----------------------------------------------------------------------------

const MAX_BODY_BYTES = 4096;
const MIN_FILL_MS = 2500; // control blando (lo declara el cliente); la protección real es el CAPTCHA
const MAX_CAPTCHA_TOKEN = 2048; // longitud máxima documentada por Cloudflare
const SLUG = /^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TOKEN = /^[A-Za-z0-9_-]{43}$/;
const IPV4 = /^(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;
const IPV6 = /^[0-9a-fA-F:]{2,39}$/;
const TURNSTILE_URL = "https://challenges.cloudflare.com/turnstile/v0/siteverify";

export type Rpc = (
  fn: string,
  args: Record<string, unknown>,
) => Promise<{ data: unknown; error: { code?: string; message?: string } | null }>;

export type CaptchaVerifier = (
  token: string,
  remoteIp: string | null,
) => Promise<{ ok: boolean; reason?: string }>;

export interface Deps {
  rpc: Rpc;
  salt: string;
  allowedOrigins: string[]; // vacío = cualquier origen
  /** null = CAPTCHA no configurado: las reservas se rechazan (falla cerrado) */
  verifyCaptcha: CaptchaVerifier | null;
  /**
   * Cabecera de la que se puede leer la IP del cliente porque la infraestructura garantiza que el
   * cliente no puede falsificarla. null = no se confía en ninguna (estrategia conservadora).
   */
  trustedIpHeader: string | null;
}

class HttpError extends Error {
  constructor(public status: number, message: string, public code = "error") {
    super(message);
  }
}

function corsHeaders(req: Request, allowed: string[]): Record<string, string> {
  const origin = req.headers.get("origin") ?? "";
  const headers: Record<string, string> = {
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
  if (allowed.length === 0) headers["Access-Control-Allow-Origin"] = "*";
  else if (allowed.includes(origin)) headers["Access-Control-Allow-Origin"] = origin;
  return headers;
}

function json(body: unknown, status: number, extra: Record<string, string>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...extra },
  });
}

async function sha256Hex(text: string): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

/**
 * IP del cliente SOLO desde la cabecera de confianza configurada. No se usa nunca x-forwarded-for
 * por defecto: su primera entrada la escribe el propio cliente. Si la cabecera falta o su valor no es
 * una IP, se devuelve null y se aplican los límites conservadores.
 */
export function trustedClientIp(req: Request, header: string | null): string | null {
  if (!header) return null;
  const value = req.headers.get(header)?.trim() ?? "";
  if (!value || value.includes(",")) return null; // una lista nunca es una IP de confianza
  return IPV4.test(value) || (IPV6.test(value) && value.includes(":")) ? value : null;
}

function str(value: unknown, max: number): string {
  if (typeof value !== "string") return "";
  return value.length > max ? value.slice(0, max + 1) : value;
}

function optionalUuid(value: unknown): string | null {
  if (value === undefined || value === null || value === "") return null;
  if (typeof value !== "string" || !UUID.test(value)) throw new HttpError(400, "Datos no válidos.", "invalid");
  return value;
}

function requireUuid(value: unknown): string {
  if (typeof value !== "string" || !UUID.test(value)) throw new HttpError(400, "Datos no válidos.", "invalid");
  return value;
}

function requireSlug(value: unknown): string {
  if (typeof value !== "string" || !SLUG.test(value)) throw new HttpError(404, "Clínica no encontrada.", "not_found");
  return value;
}

// B-02: fecha real del calendario (2026-02-31 ya no llega a la base de datos)
function requireDate(value: unknown): string {
  if (!isValidYmd(value)) throw new HttpError(400, "Fecha no válida.", "invalid");
  return value;
}

function requireToken(value: unknown): string {
  if (typeof value !== "string" || !TOKEN.test(value)) {
    throw new HttpError(404, "Enlace no válido o caducado.", "not_found");
  }
  return value;
}

async function limit(deps: Deps, key: string, max: number, windowSeconds: number): Promise<void> {
  const { data, error } = await deps.rpc("public_rate_limit", {
    p_key: key,
    p_max: max,
    p_window_seconds: windowSeconds,
  });
  if (error) throw new Error("rate_limit_failed");
  if (data !== true) {
    throw new HttpError(429, "Demasiadas solicitudes. Espera un momento e inténtalo de nuevo.", "rate_limited");
  }
}

async function call(deps: Deps, fn: string, args: Record<string, unknown>): Promise<unknown> {
  const { data, error } = await deps.rpc(fn, args);
  if (error) {
    console.error(`public-booking: fallo en ${fn}`, error.code ?? "", error.message ?? "");
    throw new Error("rpc_failed");
  }
  return data;
}

/** Verificador de Cloudflare Turnstile (siteverify). Falla cerrado ante cualquier error. */
export function turnstileVerifier(
  secret: string,
  opts: { allowedHostnames: string[]; expectedAction: string; fetchImpl?: typeof fetch; timeoutMs?: number },
): CaptchaVerifier {
  const doFetch = opts.fetchImpl ?? fetch;
  return async (token, remoteIp) => {
    const body = new URLSearchParams({ secret, response: token });
    if (remoteIp) body.set("remoteip", remoteIp);
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), opts.timeoutMs ?? 5000);
    try {
      const res = await doFetch(TURNSTILE_URL, { method: "POST", body, signal: controller.signal });
      if (!res.ok) return { ok: false, reason: `http_${res.status}` };
      const data = await res.json() as { success?: boolean; hostname?: string; action?: string; "error-codes"?: string[] };
      if (data?.success !== true) return { ok: false, reason: (data?.["error-codes"] ?? []).join(",") || "rejected" };
      if (opts.expectedAction && data.action !== opts.expectedAction) return { ok: false, reason: "action" };
      if (opts.allowedHostnames.length && !opts.allowedHostnames.includes(data.hostname ?? "")) {
        return { ok: false, reason: "hostname" };
      }
      return { ok: true };
    } catch {
      return { ok: false, reason: "network" };
    } finally {
      clearTimeout(timer);
    }
  };
}

export function createHandler(deps: Deps) {
  return async (req: Request): Promise<Response> => {
    const cors = corsHeaders(req, deps.allowedOrigins);
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });

    try {
      if (req.method !== "POST") throw new HttpError(405, "Método no permitido.", "method");
      if (deps.allowedOrigins.length && !deps.allowedOrigins.includes(req.headers.get("origin") ?? "")) {
        throw new HttpError(403, "Origen no permitido.", "origin");
      }
      if (!deps.salt) {
        // Sin sal los hashes de IP/correo serían predecibles: no se atiende nada (falla cerrado)
        throw new HttpError(503, "La reserva online no está configurada.", "not_configured");
      }

      // B-03: lectura con tope (no se lee entero un cuerpo enorme ni infinito)
      let raw: string;
      try {
        raw = await readBodyWithLimit(req, MAX_BODY_BYTES);
      } catch (e) {
        if (e instanceof BodyTooLargeError) throw new HttpError(413, "Solicitud demasiado grande.", "too_large");
        throw new HttpError(400, "Solicitud no válida.", "invalid");
      }
      let body: Record<string, unknown>;
      try {
        const parsed = JSON.parse(raw);
        if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) throw new Error();
        body = parsed as Record<string, unknown>;
      } catch {
        throw new HttpError(400, "Solicitud no válida.", "invalid");
      }

      const ip = trustedClientIp(req, deps.trustedIpHeader);
      const ipHash = ip ? await sha256Hex(`${deps.salt}|${ip}`) : null;
      const action = body.action;

      switch (action) {
        case "clinic": {
          const slug = requireSlug(body.slug);
          if (ipHash) await limit(deps, `ip:${ipHash}:clinic`, 60, 60);
          else await limit(deps, `slug:${slug}:clinic`, 300, 60);
          return json(await call(deps, "public_clinic_info", { p_slug: slug }), 200, cors);
        }

        case "availability": {
          const slug = requireSlug(body.slug);
          const args = {
            p_slug: slug,
            p_service: requireUuid(body.service_id),
            p_professional: optionalUuid(body.professional_id),
            p_from: requireDate(body.from),
            p_to: requireDate(body.to),
          };
          if (ipHash) await limit(deps, `ip:${ipHash}:availability`, 60, 60);
          else await limit(deps, `slug:${slug}:availability`, 300, 60);
          return json(await call(deps, "public_availability", args), 200, cors);
        }

        case "book": {
          const slug = requireSlug(body.slug);
          const service = requireUuid(body.service_id);
          const professional = optionalUuid(body.professional_id);
          // B-02: instante ISO con zona y fecha real (sin que JS «corrija» 31 de febrero a marzo)
          const startsAt = parseIsoInstant(body.starts_at);
          if (!startsAt) throw new HttpError(400, "Hora no válida.", "invalid");

          const first = str(body.first_name, 80);
          const last = str(body.last_name, 120);
          const phone = str(body.phone, 30);
          const email = str(body.email, 254).trim().toLowerCase();
          if (!isValidEmail(email)) throw new HttpError(400, "Indica un correo electrónico válido.", "invalid");

          // Trampas para bots: no se avisa de que han sido detectados
          const honeypot = str(body.website, 200);
          const elapsed = typeof body.elapsed_ms === "number" ? body.elapsed_ms : 0;
          if (honeypot !== "" || elapsed < MIN_FILL_MS) {
            await limit(deps, ipHash ? `ip:${ipHash}:bot` : `slug:${slug}:bot`, 20, 600);
            return json({
              ok: true,
              status: "pending",
              needs_verification: true,
              clinic_name: "",
              service_name: "",
              professional_name: "",
              starts_at: startsAt.toISOString(),
              date_text: "",
              time_text: "",
              will_email: false,
              ignored: true,
            }, 200, cors);
          }

          if (!deps.verifyCaptcha) {
            throw new HttpError(503, "La reserva online no está disponible en este momento.", "not_configured");
          }
          const captcha = typeof body.captcha_token === "string" ? body.captcha_token : "";
          if (!captcha || captcha.length > MAX_CAPTCHA_TOKEN) {
            throw new HttpError(403, "Completa la verificación de seguridad.", "captcha");
          }

          // Con IP de confianza, su límite va ANTES del CAPTCHA (el cupo es solo de esa IP).
          if (ipHash) {
            await limit(deps, `ip:${ipHash}:book`, 5, 600);
            await limit(deps, `ip:${ipHash}:book-day`, 20, 86400);
          }

          const verdict = await deps.verifyCaptcha(captcha, ip);
          if (!verdict.ok) {
            console.warn("public-booking: CAPTCHA rechazado", verdict.reason ?? "");
            throw new HttpError(403, "No hemos podido comprobar que no eres un robot. Inténtalo de nuevo.", "captcha");
          }

          // Los cupos que comparten varias personas (el de la clínica sin IP de confianza y el de un
          // correo) se consumen DESPUÉS del CAPTCHA: sin resolverlo nadie puede agotar el cupo ajeno.
          if (!ipHash) {
            await limit(deps, `slug:${slug}:book`, 20, 600);
            await limit(deps, `slug:${slug}:book-day`, 100, 86400);
          }
          const emailKey = await sha256Hex(`${deps.salt}|${emailRateKey(email)}`);
          await limit(deps, `email:${emailKey}:book`, 3, 3600);
          await limit(deps, `email:${emailKey}:book-day`, 5, 86400);

          const result = await call(deps, "public_create_booking", {
            p_slug: slug,
            p_service: service,
            p_professional: professional,
            p_starts_at: startsAt.toISOString(),
            p_first_name: first,
            p_last_name: last,
            p_phone: phone,
            p_email: email,
          });
          return json(result, 200, cors);
        }

        case "verify_info":
        case "cancel_info": {
          const token = requireToken(body.token);
          // Sin IP de confianza el límite es por token: no hay cubo global que alguien pueda agotar
          // con tokens inventados para impedir que los clientes reales confirmen o cancelen.
          if (ipHash) await limit(deps, `ip:${ipHash}:info`, 30, 60);
          else await limit(deps, `tok:${await sha256Hex(`${deps.salt}|${token}`)}:info`, 10, 60);
          const fn = action === "verify_info" ? "public_verify_info" : "public_cancel_info";
          return json(await call(deps, fn, { p_token: token }), 200, cors);
        }

        case "verify":
        case "cancel": {
          const token = requireToken(body.token);
          if (ipHash) await limit(deps, `ip:${ipHash}:${action}`, 10, 600);
          else await limit(deps, `tok:${await sha256Hex(`${deps.salt}|${token}`)}:${action}`, 5, 600);
          const result = action === "verify"
            ? await call(deps, "public_verify_booking", { p_token: token })
            : await call(deps, "public_cancel_appointment", { p_token: token, p_reason: str(body.reason, 300) || null });
          return json(result, 200, cors);
        }

        default:
          throw new HttpError(400, "Acción no válida.", "invalid");
      }
    } catch (error) {
      if (error instanceof HttpError) {
        return json({ ok: false, found: false, code: error.code, error: error.message }, error.status, cors);
      }
      console.error("public-booking: error inesperado");
      return json({ ok: false, code: "server", error: "No se ha podido completar la operación." }, 500, cors);
    }
  };
}

if (import.meta.main) {
  const env = (name: string) => Deno.env.get(name) ?? "";
  const url = env("SUPABASE_URL");
  const serviceKey = env("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) console.error("Faltan SUPABASE_URL o SUPABASE_SERVICE_ROLE_KEY en el entorno de la función.");
  if (!env("RATE_LIMIT_SALT")) console.error("Falta RATE_LIMIT_SALT: la función responderá 503 hasta que se defina.");
  if (!env("TURNSTILE_SECRET_KEY")) console.error("Falta TURNSTILE_SECRET_KEY: las reservas responderán 503.");

  const admin = url && serviceKey
    ? createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } })
    : null;
  const list = (name: string) => env(name).split(",").map((s) => s.trim()).filter(Boolean);
  const expectedAction = Deno.env.get("TURNSTILE_EXPECTED_ACTION") ?? "book";

  const handler = createHandler({
    rpc: async (fn, args) => {
      if (!admin) return { data: null, error: { message: "not_configured" } };
      const { data, error } = await admin.rpc(fn, args);
      return { data, error };
    },
    salt: env("RATE_LIMIT_SALT"),
    allowedOrigins: list("ALLOWED_ORIGINS"),
    verifyCaptcha: env("TURNSTILE_SECRET_KEY")
      ? turnstileVerifier(env("TURNSTILE_SECRET_KEY"), { allowedHostnames: list("TURNSTILE_ALLOWED_HOSTNAMES"), expectedAction })
      : null,
    trustedIpHeader: env("TRUSTED_IP_HEADER").trim().toLowerCase() || null,
  });
  Deno.serve(handler);
}
