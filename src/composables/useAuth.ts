import { computed, ref, shallowRef } from 'vue'
import type { AuthError, Session } from '@supabase/supabase-js'
import { supabase, isSupabaseConfigured, supabaseConfigError } from '../lib/supabase'

export type AuthResult =
  | { ok: true; needsEmailConfirmation?: boolean }
  | { ok: false; message: string }

const session = shallowRef<Session | null>(null)
/** false hasta que se ha comprobado si existe una sesión guardada */
const initialized = ref(false)
let initPromise: Promise<void> | null = null

function translateError(error: AuthError | null | undefined): string {
  switch (error?.code) {
    case 'invalid_credentials':
      return 'Correo o contraseña incorrectos.'
    case 'email_not_confirmed':
      return 'Debes confirmar tu correo antes de iniciar sesión. Revisa tu bandeja de entrada.'
    case 'user_already_exists':
    case 'email_exists':
      return 'Ya existe una cuenta con este correo. Inicia sesión.'
    case 'weak_password':
      return 'La contraseña es demasiado débil. Usa al menos 8 caracteres, combinando letras y números.'
    case 'email_address_invalid':
    case 'validation_failed':
      return 'El correo electrónico no es válido.'
    case 'signup_disabled':
      return 'El registro de nuevas cuentas está desactivado.'
    case 'over_request_rate_limit':
    case 'over_email_send_rate_limit':
      return 'Demasiados intentos. Espera un momento y vuelve a intentarlo.'
    default:
      return error?.status === 0 || error?.name === 'AuthRetryableFetchError'
        ? 'No se pudo conectar con el servidor. Comprueba tu conexión.'
        : 'No se pudo completar la operación. Inténtalo de nuevo.'
  }
}

/** Recupera la sesión guardada (si existe) y se suscribe a sus cambios. Seguro llamarla varias veces. */
function init(): Promise<void> {
  if (initPromise) return initPromise
  const client = supabase

  if (!client) {
    initialized.value = true
    return (initPromise = Promise.resolve())
  }

  // Solo actualiza el estado: no se deben hacer llamadas a Supabase dentro de este callback
  client.auth.onAuthStateChange((_event, next) => {
    session.value = next
  })

  initPromise = client.auth
    .getSession()
    .then(({ data }) => {
      session.value = data.session
    })
    .catch((error) => {
      console.warn('[BizFlow] No se pudo recuperar la sesión.', error)
      session.value = null
    })
    .finally(() => {
      initialized.value = true
    })

  return initPromise
}

async function signIn(email: string, password: string): Promise<AuthResult> {
  if (!supabase) return { ok: false, message: supabaseConfigError ?? 'Supabase no está configurado.' }
  try {
    const { data, error } = await supabase.auth.signInWithPassword({ email: email.trim(), password })
    if (error) return { ok: false, message: translateError(error) }
    session.value = data.session
    return { ok: true }
  } catch (error) {
    console.warn('[BizFlow] Error al iniciar sesión.', error)
    return { ok: false, message: translateError(null) }
  }
}

async function signUp(email: string, password: string): Promise<AuthResult> {
  if (!supabase) return { ok: false, message: supabaseConfigError ?? 'Supabase no está configurado.' }
  try {
    const { data, error } = await supabase.auth.signUp({
      email: email.trim(),
      password,
      options: { emailRedirectTo: window.location.origin }
    })
    if (error) return { ok: false, message: translateError(error) }

    // Con confirmación por correo activada y un correo ya registrado, Supabase devuelve un usuario
    // "ofuscado" sin identidades para no revelar qué cuentas existen.
    if (data.user && data.user.identities?.length === 0) {
      return { ok: false, message: 'Ya existe una cuenta con este correo. Inicia sesión.' }
    }

    if (data.session) {
      session.value = data.session
      return { ok: true }
    }
    return { ok: true, needsEmailConfirmation: true }
  } catch (error) {
    console.warn('[BizFlow] Error al registrar la cuenta.', error)
    return { ok: false, message: translateError(null) }
  }
}

async function signOut(): Promise<void> {
  try {
    // scope "local": cierra la sesión solo en este dispositivo
    await supabase?.auth.signOut({ scope: 'local' })
  } catch (error) {
    console.warn('[BizFlow] Error al cerrar sesión en el servidor.', error)
  } finally {
    session.value = null
  }
}

/** Estado de autenticación compartido por toda la app. */
export function useAuth() {
  return {
    user: computed(() => session.value?.user ?? null),
    initialized,
    isConfigured: isSupabaseConfigured,
    configError: supabaseConfigError,
    init,
    signIn,
    signUp,
    signOut
  }
}
