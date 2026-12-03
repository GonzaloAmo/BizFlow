import { effectScope, ref, watch } from 'vue'
import { supabase } from '../lib/supabase'
import { useAuth } from './useAuth'
import { useClinic } from './useClinic'
import {
  REQUEST_STATUSES,
  SERVICES,
  type ClientRequest,
  type NewRequestInput,
  type RequestStatus,
  type ServiceType
} from '../types/request'

const TABLE = 'requests'

/** Fila de public.requests tal y como la devuelve Supabase. */
interface RequestRow {
  id: string
  user_id: string
  clinic_id?: string
  first_name: string | null
  last_name: string | null
  email: string | null
  phone: string | null
  service: string | null
  message: string | null
  status: string | null
  created_at: string
}

export type UpdateStatusResult = { ok: true } | { ok: false; message: string }

/** El formulario tiene un único campo "Nombre y apellidos"; la tabla guarda dos columnas. */
function splitName(fullName: string): { first_name: string; last_name: string } {
  const [first = '', ...rest] = fullName.trim().replace(/\s+/g, ' ').split(' ')
  return { first_name: first, last_name: rest.join(' ') }
}

function matchOption<T extends string>(value: string | null, options: readonly T[], fallback: T): T {
  const normalized = (value ?? '').trim().toLowerCase()
  const found = options.find((option) => option.toLowerCase() === normalized)
  if (!found) console.warn(`[BizFlow] Valor desconocido en la base de datos: "${value}". Se usa "${fallback}".`)
  return found ?? fallback
}

function rowToRequest(row: RequestRow): ClientRequest {
  return {
    id: row.id,
    name: [row.first_name, row.last_name].filter(Boolean).join(' ').trim(),
    email: row.email ?? '',
    phone: row.phone || undefined,
    service: matchOption<ServiceType>(row.service, SERVICES, 'Otros'),
    message: row.message || undefined,
    status: matchOption<RequestStatus>(row.status, REQUEST_STATUSES, 'Pendiente'),
    createdAt: row.created_at
  }
}

/** Lee las claims de un JWT (solo para diagnóstico local: nunca se registra el token). */
function decodeJwt(token: string): { sub?: string; role?: string; exp?: number } | null {
  try {
    const payload = token.split('.')[1] ?? ''
    return JSON.parse(atob(payload.replace(/-/g, '+').replace(/_/g, '/')))
  } catch {
    return null
  }
}

/**
 * Ante un error 42501 registra en consola (sin tokens) con qué identidad viaja realmente la petición:
 * si el cliente tiene sesión, qué rol lleva el JWT y si su `sub` coincide con el usuario de la app.
 */
async function logAuthDiagnostics(appUserId: string | undefined): Promise<void> {
  if (!supabase) return
  try {
    const { data } = await supabase.auth.getSession()
    const session = data.session
    const claims = session ? decodeJwt(session.access_token) : null
    console.warn('[BizFlow] Diagnóstico de identidad (no incluye tokens):', {
      clienteTieneSesion: !!session,
      userIdEnLaApp: appUserId,
      userIdEnLaSesionDelCliente: session?.user.id,
      subDelJwt: claims?.sub,
      rolDelJwt: claims?.role, // debe ser "authenticated"; si es "anon" la petición va sin autenticar
      jwtCaducado: claims?.exp ? claims.exp * 1000 < Date.now() : undefined,
      coincidenIds: !!appUserId && appUserId === session?.user.id && appUserId === claims?.sub
    })
  } catch (error) {
    console.warn('[BizFlow] No se pudo obtener el diagnóstico de identidad.', error)
  }
}

/** Convierte un error de Supabase/PostgREST en un mensaje comprensible (el detalle va a la consola). */
function describeError(error: unknown, userId?: string): string {
  console.warn('[BizFlow] Error de Supabase:', error)
  const { code, message } = (error ?? {}) as { code?: string; message?: string }
  const text = message ?? ''

  if (/failed to fetch|networkerror|load failed/i.test(text)) {
    return 'No se pudo conectar con el servidor. Comprueba tu conexión.'
  }

  switch (code) {
    case 'PGRST301':
    case 'PGRST303':
      return 'Tu sesión ha caducado. Cierra sesión y vuelve a entrar.'
    case '42501':
      void logAuthDiagnostics(userId)
      // Postgres usa el mismo código para dos causas distintas; el texto las diferencia
      if (/row-level security/i.test(text)) {
        return 'Una política RLS de la tabla «requests» ha rechazado la operación (revisa que la política sea para el rol authenticated y su condición WITH CHECK / USING).'
      }
      if (/permission denied for (table|schema)/i.test(text)) {
        return 'El rol «authenticated» no tiene permiso GRANT sobre la tabla «requests». No es un problema de las políticas RLS: falta el GRANT (ver consola).'
      }
      return 'No tienes permiso para realizar esta operación.'
    case '42P01':
    case 'PGRST205':
      return 'No se encuentra la tabla «requests» en la base de datos.'
    case '42703':
    case 'PGRST204':
      return 'La estructura de la tabla «requests» no coincide con la esperada (falta alguna columna).'
    case '23502':
      return 'Falta un valor obligatorio en la base de datos (revisa los valores por defecto de id y created_at).'
    case '23514':
      return 'La base de datos ha rechazado alguno de los valores enviados (restricción CHECK).'
    default:
      return `No se pudo completar la operación${code ? ` (código ${code})` : ''}. Inténtalo de nuevo.`
  }
}

function createRequestsStore() {
  const { user } = useAuth()
  const { clinicId } = useClinic()

  const requests = ref<ClientRequest[]>([])
  /** Cargando la lista desde Supabase */
  const loading = ref(false)
  /** true cuando la lista actual proviene de una carga correcta */
  const loaded = ref(false)
  const loadError = ref<string | null>(null)

  // Cada carga recibe un número; si empieza otra (o cambia el usuario) las respuestas antiguas se descartan
  let loadToken = 0

  async function load(): Promise<void> {
    const token = ++loadToken
    const userId = user.value?.id
    const clinic = clinicId.value

    // Nunca se conservan datos de un usuario anterior
    requests.value = []
    loaded.value = false
    loadError.value = null

    if (!supabase || !userId || !clinic) {
      loading.value = false
      return
    }

    loading.value = true
    try {
      // RLS limita las filas a las clínicas del usuario; el filtro por clínica evita mezclar datos
      const { data, error } = await supabase
        .from(TABLE)
        .select('*')
        .eq('clinic_id', clinic)
        .order('created_at', { ascending: false })

      if (token !== loadToken) return
      if (error) throw error

      requests.value = (data as RequestRow[]).map(rowToRequest)
      loaded.value = true
    } catch (error) {
      if (token === loadToken) loadError.value = describeError(error, userId)
    } finally {
      if (token === loadToken) loading.value = false
    }
  }

  // Carga al iniciar sesión y vacía al cerrarla o cambiar de usuario (no al renovarse el token)
  watch([() => user.value?.id, clinicId], load, { immediate: true })

  /** Crea la solicitud en Supabase asignándola al usuario actual. Lanza un Error con mensaje legible si falla. */
  async function addRequest(input: NewRequestInput): Promise<ClientRequest> {
    const userId = user.value?.id
    const clinic = clinicId.value
    if (!supabase || !userId || !clinic) throw new Error('Tu sesión ha caducado. Vuelve a iniciar sesión.')

    const { data, error } = await supabase
      .from(TABLE)
      .insert({
        user_id: userId,
        clinic_id: clinic,
        ...splitName(input.name),
        email: input.email.trim().toLowerCase(),
        phone: input.phone.trim(),
        service: input.service,
        message: input.message.trim(),
        status: 'Pendiente'
      })
      .select()
      .single()

    if (error) throw new Error(describeError(error, userId))

    const created = rowToRequest(data as RequestRow)
    // Si el usuario cambió mientras se guardaba, no se mezcla con la lista del nuevo usuario
    if (user.value?.id === userId) requests.value.unshift(created)
    return created
  }

  /** Cambia el estado de forma inmediata en pantalla y lo guarda; si falla, revierte el cambio. */
  async function updateStatus(id: string, status: RequestStatus): Promise<UpdateStatusResult> {
    const userId = user.value?.id
    const target = requests.value.find((item) => item.id === id)
    if (!supabase || !userId || !target) {
      return { ok: false, message: 'No se encontró la solicitud.' }
    }

    const previous = target.status
    if (previous === status) return { ok: true }
    target.status = status

    const rollback = () => {
      if (target.status === status) target.status = previous
    }

    try {
      const { data, error } = await supabase
        .from(TABLE)
        .update({ status })
        .eq('id', id)
        .eq('clinic_id', clinicId.value ?? '')
        .select('id')

      if (error) throw error
      // Con RLS, una fila ajena o inexistente no da error: simplemente no se actualiza nada
      if (!data || data.length === 0) {
        rollback()
        return { ok: false, message: 'No se pudo actualizar: la solicitud no existe o no tienes permiso.' }
      }
      return { ok: true }
    } catch (error) {
      rollback()
      return { ok: false, message: describeError(error, userId) }
    }
  }

  return { requests, loading, loaded, loadError, load, addRequest, updateStatus }
}

// Singleton: toda la app comparte la misma lista, que siempre pertenece al usuario autenticado.
// Se crea en un ámbito de efectos independiente: si se creara dentro del componente que la usa por
// primera vez (Dashboard), el `watch` se destruiría al cerrar sesión y no volvería a cargar datos
// al entrar con otro usuario.
let store: ReturnType<typeof createRequestsStore> | undefined

/** Solicitudes del usuario autenticado, almacenadas en Supabase. */
export function useRequests() {
  if (!store) {
    const created = effectScope(true).run(createRequestsStore)
    if (!created) throw new Error('No se pudo inicializar el almacén de solicitudes.')
    store = created
  }
  return store
}
