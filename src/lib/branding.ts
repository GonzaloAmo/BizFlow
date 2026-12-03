// B-08: la página pública solo muestra logo y portada si son imágenes del bucket «clinic-branding» del
// PROPIO proyecto de Supabase (así el visitante no carga imágenes de terceros que puedan rastrearle).

/** Devuelve la URL si es una imagen del bucket de branding de este proyecto; si no, null. */
export function safeBrandingUrl(url: string | null | undefined, supabaseUrl: string | null | undefined): string | null {
  if (!url || !supabaseUrl) return null
  const base = supabaseUrl.trim().replace(/\/+$/, '')
  const prefix = `${base}/storage/v1/object/public/clinic-branding/`
  if (!url.startsWith(prefix)) return null
  const rest = url.slice(prefix.length)
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[A-Za-z0-9_-]{1,80}\.(png|jpg|jpeg|webp)$/.test(rest) ? url : null
}
