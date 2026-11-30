import { createClient, type SupabaseClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL?.trim()
const key = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim()

/** Detecta claves privilegiadas que jamás deben llegar al navegador. */
function isPrivilegedKey(value: string): boolean {
  if (value.startsWith('sb_secret_')) return true

  // Claves heredadas: JWT cuyo payload contiene role = "service_role"
  const payload = value.split('.')[1]
  if (!payload) return false
  try {
    const json = atob(payload.replace(/-/g, '+').replace(/_/g, '/'))
    return (JSON.parse(json) as { role?: string }).role === 'service_role'
  } catch {
    return false
  }
}

function resolveConfigError(): string | null {
  if (!url || !key) {
    return 'Faltan VITE_SUPABASE_URL y/o VITE_SUPABASE_PUBLISHABLE_KEY en tu archivo .env.local.'
  }
  try {
    new URL(url)
  } catch {
    return 'VITE_SUPABASE_URL no es una URL válida.'
  }
  if (isPrivilegedKey(key)) {
    return 'VITE_SUPABASE_PUBLISHABLE_KEY contiene una clave secret/service_role. Usa solo la clave publishable.'
  }
  return null
}

/** Mensaje de error de configuración, o null si todo está correcto. */
export const supabaseConfigError = resolveConfigError()
export const isSupabaseConfigured = supabaseConfigError === null

/**
 * Cliente único de Supabase para toda la aplicación.
 * Es null si la configuración falta o no es válida (la UI lo muestra en la pantalla de acceso).
 * La sesión se guarda y renueva automáticamente en el almacenamiento del navegador.
 */
export const supabase: SupabaseClient | null = isSupabaseConfigured
  ? createClient(url as string, key as string, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
    })
  : null
