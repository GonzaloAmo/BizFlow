import { createClient } from "@supabase/supabase-js";
import { buildAnalysisPrompt, minimizeForAI } from "../_shared/ai_privacy.ts";

// -----------------------------------------------------------------------------
// analyze-request
//
// Flujo (el navegador solo envía { request_id }):
//   1. Valida el token del usuario (401 si no hay un usuario autenticado).
//   2. Valida el tamaño y el formato del body.
//   3. Lee la solicitud con la identidad del usuario (RLS) y comprueba que es suya.
//   4. Si ya existe un análisis guardado, lo devuelve sin llamar a Gemini.
//   5. Consume cuota de la CLÍNICA y del usuario (RPC consume_ai_quota_for_request, docs/sql/16):
//      la clínica sale de la solicitud; si la clínica tiene la IA desactivada, no se llama a Gemini.
//   6. Llama a Gemini con timeout y límite de tokens, solo con el servicio y el mensaje
//      minimizado (sin nombre ni datos de contacto; ver _shared/ai_privacy.ts).
//   7. Valida la salida y la guarda en request_analyses.
//
// Esta función se despliega con verify_jwt = false (ver supabase/config.jsonc):
// la autenticación se hace aquí dentro, en validateUser().
// -----------------------------------------------------------------------------

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

// --- Límites -----------------------------------------------------------------
const MAX_BODY_BYTES = 2048; // el body legítimo es { "request_id": "<uuid>" }
const MAX_MESSAGE_CHARS = 3000;
const MIN_MESSAGE_CHARS = 3;
const MAX_SERVICE_CHARS = 100;
const GEMINI_TIMEOUT_MS = 25_000;
const GEMINI_MAX_OUTPUT_TOKENS = 2048;

// Longitudes máximas de lo que se guarda y se devuelve al navegador
const MAX_SUMMARY_CHARS = 800;
const MAX_CATEGORY_CHARS = 100;
const MAX_REASON_CHARS = 500;
const MAX_REPLY_CHARS = 2000;

const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const PRIORITIES = ["Baja", "Media", "Alta"] as const;
type Priority = (typeof PRIORITIES)[number];

interface Analysis {
  summary: string;
  priority: Priority;
  category: string;
  reason: string;
  suggested_reply: string;
}

/** Error con código HTTP y mensaje apto para el usuario. */
class HttpError extends Error {
  constructor(
    public status: number,
    message: string,
    public headers: Record<string, string> = {},
  ) {
    super(message);
  }
}

function errorResponse(status: number, message: string, extra = {}) {
  return Response.json(
    { error: message },
    { status, headers: { ...corsHeaders, ...extra } },
  );
}

// --- Dependencias (inyectables para las pruebas) -----------------------------
export interface AnalyzeDeps {
  env: (name: string) => string | undefined;
  createClient: typeof createClient;
  fetch: typeof fetch;
}

// --- C1: autenticación -------------------------------------------------------

/**
 * Valida el token del usuario contra Supabase Auth.
 * La anon/publishable key NO sirve: no representa a ningún usuario y
 * auth.getUser() la rechaza, así que cualquier petición sin sesión recibe 401.
 */
async function validateUser(req: Request, deps: AnalyzeDeps) {
  const authHeader = req.headers.get("Authorization") ?? "";
  const match = authHeader.match(/^Bearer\s+(\S+)$/i);
  if (!match) throw new HttpError(401, "No autenticado.");

  const url = deps.env("SUPABASE_URL");
  const key = deps.env("SUPABASE_ANON_KEY") ??
    deps.env("BIZFLOW_SUPABASE_KEY");
  if (!url || !key) {
    console.error("Falta SUPABASE_URL o SUPABASE_ANON_KEY en la función.");
    throw new HttpError(500, "Error interno al analizar la solicitud.");
  }

  // Cliente que actúa con la identidad del usuario: todas las consultas
  // posteriores pasan por RLS.
  const supabase = deps.createClient(url, key, {
    global: { headers: { Authorization: `Bearer ${match[1]}` } },
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data, error } = await supabase.auth.getUser(match[1]);
  if (error || !data.user || data.user.is_anonymous) {
    throw new HttpError(401, "No autenticado.");
  }

  return { supabase, userId: data.user.id };
}

// --- C2: validación de entrada -----------------------------------------------

/** Lee el body con un límite estricto de bytes (no confía en Content-Length). */
async function readLimitedBody(req: Request): Promise<string> {
  const declared = Number(req.headers.get("content-length"));
  if (Number.isFinite(declared) && declared > MAX_BODY_BYTES) {
    throw new HttpError(413, "La petición es demasiado grande.");
  }

  const reader = req.body?.getReader();
  if (!reader) throw new HttpError(400, "Falta el cuerpo de la petición.");

  const chunks: Uint8Array[] = [];
  let received = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    received += value.byteLength;
    if (received > MAX_BODY_BYTES) {
      await reader.cancel();
      throw new HttpError(413, "La petición es demasiado grande.");
    }
    chunks.push(value);
  }

  const bytes = new Uint8Array(received);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return new TextDecoder().decode(bytes);
}

async function parseRequestId(req: Request): Promise<string> {
  let body: unknown;
  try {
    body = JSON.parse(await readLimitedBody(req));
  } catch (error) {
    if (error instanceof HttpError) throw error;
    throw new HttpError(400, "El cuerpo debe ser un JSON válido.");
  }

  const requestId = (body as { request_id?: unknown } | null)?.request_id;
  if (typeof requestId !== "string" || !UUID_PATTERN.test(requestId)) {
    throw new HttpError(400, "request_id no es válido.");
  }
  return requestId;
}

// --- Gemini ------------------------------------------------------------------

async function callGemini(apiKey: string, prompt: string, doFetch: typeof fetch): Promise<string> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), GEMINI_TIMEOUT_MS);

  try {
    const response = await doFetch(
      "https://generativelanguage.googleapis.com/v1beta/interactions",
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "x-goog-api-key": apiKey,
        },
        body: JSON.stringify({
          model: "gemini-3-flash-preview",
          input: [{ type: "user_input", content: prompt }],
          store: false,
          generation_config: { max_output_tokens: GEMINI_MAX_OUTPUT_TOKENS },
        }),
        signal: controller.signal,
      },
    );

    if (!response.ok) {
      const detail = (await response.text()).slice(0, 500);
      console.error("Error de Gemini:", response.status, detail);
      throw new HttpError(
        502,
        "No se ha podido analizar la solicitud con IA.",
      );
    }

    const result = await response.json();
    const outputText = result.steps
      ?.filter((step: { type: string }) => step.type === "model_output")
      .flatMap((step: { content?: Array<{ type: string; text?: string }> }) =>
        step.content ?? []
      )
      .find((content: { type: string }) => content.type === "text")
      ?.text;

    if (typeof outputText !== "string" || !outputText.trim()) {
      throw new HttpError(502, "La IA no ha devuelto ningún resultado.");
    }
    return outputText;
  } catch (error) {
    if (error instanceof HttpError) throw error;
    if (error instanceof DOMException && error.name === "AbortError") {
      console.error("Timeout al llamar a Gemini.");
      throw new HttpError(504, "La IA ha tardado demasiado. Inténtalo de nuevo.");
    }
    console.error("Error al llamar a Gemini:", error);
    throw new HttpError(502, "No se ha podido analizar la solicitud con IA.");
  } finally {
    clearTimeout(timer);
  }
}

/** Valida la respuesta de Gemini: tipos, prioridad permitida y longitudes. */
function parseAnalysis(outputText: string): Analysis {
  const cleaned = outputText
    .trim()
    .replace(/^```(?:json)?\s*/i, "")
    .replace(/\s*```$/, "")
    .trim();

  const start = cleaned.indexOf("{");
  const end = cleaned.lastIndexOf("}");
  const invalid = () =>
    new HttpError(502, "La IA no ha devuelto un análisis válido.");

  if (start === -1 || end === -1) throw invalid();

  let raw: Record<string, unknown>;
  try {
    raw = JSON.parse(cleaned.slice(start, end + 1));
  } catch {
    throw invalid();
  }

  const text = (value: unknown, max: number): string => {
    if (typeof value !== "string" || !value.trim()) throw invalid();
    return value.trim().slice(0, max);
  };

  const priority = PRIORITIES.find(
    (item) =>
      typeof raw.priority === "string" &&
      item.toLowerCase() === raw.priority.trim().toLowerCase(),
  );
  if (!priority) throw invalid();

  return {
    summary: text(raw.summary, MAX_SUMMARY_CHARS),
    priority,
    category: text(raw.category, MAX_CATEGORY_CHARS),
    reason: text(raw.reason, MAX_REASON_CHARS),
    suggested_reply: text(raw.suggested_reply, MAX_REPLY_CHARS),
  };
}

// --- Manejador ---------------------------------------------------------------

export function createHandler(deps: AnalyzeDeps) {
  return async (req: Request): Promise<Response> => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return errorResponse(405, "Método no permitido.");
  }

  try {
    // 1. Identidad: lo primero, antes de leer el body o tocar nada más
    const { supabase, userId } = await validateUser(req, deps);

    // 2. Body mínimo: solo request_id
    const requestId = await parseRequestId(req);

    // 3. La solicitud debe existir y pertenecer a una clínica de la que el usuario es miembro
    //    (admin/recepción). La comprueba RLS con la identidad del usuario: no se usa service_role.
    //    Si es de otra clínica o no existe, la respuesta es la misma (404).
    const { data: request, error: requestError } = await supabase
      .from("requests")
      .select("id, service, message")
      .eq("id", requestId)
      .maybeSingle();

    if (requestError) {
      console.error("Error al leer la solicitud:", requestError.code);
      throw new HttpError(500, "Error interno al analizar la solicitud.");
    }
    if (!request) throw new HttpError(404, "Solicitud no encontrada.");

    const message = typeof request.message === "string"
      ? request.message.trim()
      : "";
    const service = typeof request.service === "string"
      ? request.service.trim()
      : "";

    if (message.length < MIN_MESSAGE_CHARS) {
      throw new HttpError(
        400,
        "La solicitud no contiene un mensaje suficiente para analizar.",
      );
    }
    if (message.length > MAX_MESSAGE_CHARS) {
      throw new HttpError(
        400,
        `El mensaje supera los ${MAX_MESSAGE_CHARS} caracteres.`,
      );
    }
    if (!service || service.length > MAX_SERVICE_CHARS) {
      throw new HttpError(400, "El servicio de la solicitud no es válido.");
    }

    // 4. Si ya hay un análisis guardado no se vuelve a llamar a Gemini
    const { data: existing, error: existingError } = await supabase
      .from("request_analyses")
      .select("summary, priority, category, reason, suggested_reply")
      .eq("request_id", requestId)
      .maybeSingle();

    if (existingError) {
      console.error("Error al leer el análisis:", existingError.code);
      throw new HttpError(500, "Error interno al analizar la solicitud.");
    }
    if (existing) {
      return Response.json(
        { success: true, analysis: existing, cached: true },
        { headers: corsHeaders },
      );
    }

    // 5. Cuota por CLÍNICA (todas sus cuentas juntas) y por usuario, e interruptor de IA de la
    //    clínica. La clínica la decide la base de datos a partir de la solicitud (no el navegador).
    //    Si la RPC no existe o falla, se deniega (fail closed).
    const { data: quota, error: quotaError } = await supabase.rpc(
      "consume_ai_quota_for_request",
      { p_request: requestId },
    );
    if (quotaError) {
      console.error(
        "Error al comprobar la cuota (¿se ha ejecutado docs/sql/16?):",
        quotaError.code,
        quotaError.message,
      );
      throw new HttpError(500, "Error interno al analizar la solicitud.");
    }
    const code = (quota as { allowed?: unknown; code?: unknown } | null)?.code;
    if ((quota as { allowed?: unknown } | null)?.allowed !== true) {
      switch (code) {
        case "disabled":
          throw new HttpError(403, "El análisis con IA está desactivado en tu clínica.");
        case "clinic_limit":
          throw new HttpError(429, "Tu clínica ha alcanzado su límite de análisis con IA. Inténtalo más tarde.", { "Retry-After": "60" });
        case "user_limit":
          throw new HttpError(429, "Has alcanzado el límite de análisis con IA. Inténtalo de nuevo más tarde.", { "Retry-After": "60" });
        case "in_progress":
          throw new HttpError(409, "Esta solicitud ya se está analizando. Espera unos segundos.");
        case "not_found":
          throw new HttpError(404, "Solicitud no encontrada.");
        case "auth":
          throw new HttpError(401, "No autenticado.");
        default:
          throw new HttpError(500, "Error interno al analizar la solicitud.");
      }
    }

    // 6. Gemini (la clave solo existe como secreto de la función)
    const apiKey = deps.env("GEMINI_API_KEY");
    if (!apiKey) {
      console.error("Falta configurar GEMINI_API_KEY.");
      throw new HttpError(500, "Error interno al analizar la solicitud.");
    }

    // M-08: solo servicio y mensaje, con datos de contacto e identificadores sustituidos
    const outputText = await callGemini(
      apiKey,
      buildAnalysisPrompt(minimizeForAI(service), minimizeForAI(message)),
      deps.fetch,
    );
    const analysis = parseAnalysis(outputText);

    // 7. Guardar con la identidad del usuario: user_id sale del token
    const { error: saveError } = await supabase
      .from("request_analyses")
      .upsert(
        {
          request_id: requestId,
          user_id: userId,
          ...analysis,
          analyzed_at: new Date().toISOString(),
        },
        { onConflict: "request_id" },
      );

    if (saveError) {
      console.error("Error al guardar el análisis:", saveError.code);
      throw new HttpError(
        500,
        "El análisis se ha realizado, pero no se ha podido guardar.",
      );
    }

    return Response.json(
      { success: true, analysis, cached: false },
      { headers: corsHeaders },
    );
  } catch (error) {
    if (error instanceof HttpError) {
      return errorResponse(error.status, error.message, error.headers);
    }
    console.error("Error en analyze-request:", error);
    return errorResponse(500, "Error interno al analizar la solicitud.");
  }
  };
}

if (import.meta.main) {
  Deno.serve(createHandler({
    env: (name) => Deno.env.get(name),
    createClient,
    fetch: (input, init) => fetch(input, init),
  }));
}
