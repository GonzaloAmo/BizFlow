// Validación estricta de direcciones de correo (auditoría M-04).
// Debe coincidir con private.is_valid_email (docs/sql/14) y con src/lib/email.ts: las pruebas de
// tests/unit comparan las tres implementaciones con los mismos vectores.
//
// Una sola dirección: parte local con letras, dígitos y . _ + ' - (sin empezar ni terminar en punto y
// sin dos puntos seguidos); dominio con etiquetas alfanuméricas y guiones; TLD alfabético o xn--.
// Se rechazan comas, punto y coma, espacios, comillas, <>, () y saltos de línea: una dirección válida
// nunca puede convertirse en varios destinatarios.
const EMAIL_RE =
  /^[A-Za-z0-9_](?:[A-Za-z0-9._+'-]{0,62}[A-Za-z0-9_+'-])?@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,63}|xn--[A-Za-z0-9-]{1,59})$/;

export function isValidEmail(value: unknown): value is string {
  return typeof value === "string" &&
    value.length >= 6 && value.length <= 254 &&
    value.split("@")[0].length <= 64 &&
    !value.includes("..") &&
    EMAIL_RE.test(value);
}

/** Clave para limitar por persona: minúsculas, sin +etiqueta y, en Gmail, sin puntos. */
export function emailRateKey(value: string): string {
  const v = value.trim().toLowerCase();
  const at = v.indexOf("@");
  if (at < 0) return v;
  const local = v.slice(0, at).split("+")[0];
  const domain = v.slice(at + 1);
  if (domain === "gmail.com" || domain === "googlemail.com") return `${local.replace(/\./g, "")}@gmail.com`;
  return `${local}@${domain}`;
}
