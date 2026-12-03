// Validación de entrada compartida por las Edge Functions (B-02, B-03).

export class BodyTooLargeError extends Error {}

/**
 * Lee el cuerpo como texto sin superar `maxBytes`, aunque no haya `content-length` o mienta:
 * se corta en cuanto se pasa del límite (no se lee entero ni se deja colgada la función).
 */
export async function readBodyWithLimit(req: Request, maxBytes: number): Promise<string> {
  const declared = Number(req.headers.get("content-length"));
  if (Number.isFinite(declared) && declared > maxBytes) throw new BodyTooLargeError();
  const reader = req.body?.getReader();
  if (!reader) return "";
  const chunks: Uint8Array[] = [];
  let received = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    received += value.byteLength;
    if (received > maxBytes) {
      await reader.cancel().catch(() => {});
      throw new BodyTooLargeError();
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

/** true si y-m-d es una fecha real del calendario (rechaza 2026-02-31, 2027-02-29…). */
export function isRealDate(y: number, m: number, d: number): boolean {
  if (!Number.isInteger(y) || !Number.isInteger(m) || !Number.isInteger(d) || y < 2000 || y > 2100) return false;
  const t = new Date(Date.UTC(y, m - 1, d));
  return t.getUTCFullYear() === y && t.getUTCMonth() === m - 1 && t.getUTCDate() === d;
}

const YMD = /^(\d{4})-(\d{2})-(\d{2})$/;
/** Fecha YYYY-MM-DD real del calendario. */
export function isValidYmd(value: unknown): value is string {
  if (typeof value !== "string") return false;
  const m = YMD.exec(value);
  return !!m && isRealDate(Number(m[1]), Number(m[2]), Number(m[3]));
}

// Instante ISO 8601 completo con zona explícita (Z o ±hh:mm): lo que devuelve la base de datos.
const ISO_INSTANT =
  /^(\d{4})-(\d{2})-(\d{2})T([01]\d|2[0-3]):([0-5]\d)(?::([0-5]\d)(?:\.\d{1,6})?)?(Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d)$/;
/** Devuelve el instante si es una fecha y hora reales con zona horaria; si no, null (sin «corregir» días). */
export function parseIsoInstant(value: unknown): Date | null {
  if (typeof value !== "string" || value.length > 40) return null;
  const m = ISO_INSTANT.exec(value);
  if (!m || !isRealDate(Number(m[1]), Number(m[2]), Number(m[3]))) return null;
  const t = new Date(value);
  return Number.isNaN(t.getTime()) ? null : t;
}
