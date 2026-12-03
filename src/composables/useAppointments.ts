import { supabase } from '../lib/supabase'
import { describeDbError, logDbError } from '../lib/errors'
import { fetchAllRows } from '../lib/pagination'
import type { Appointment, AppointmentHistoryEntry, AppointmentStatus } from '../types/clinic'

const SELECT =
  '*, client:clients(first_name, last_name, phone, email), professional:professionals(first_name, last_name, color)'

type Result<T = undefined> = { error: string | null; data?: T }
/** Listados: `truncated` indica que no se han podido traer todas las filas (la interfaz debe avisar) */
type ListResult<T> = Result<T[]> & { truncated?: boolean }

/** Máximo de días que puede abarcar una consulta del calendario (la vista mensual usa 42) */
const MAX_WINDOW_DAYS = 62

/** Consultas y operaciones sobre citas. Toda la validación (horario, solapamientos…) ocurre en PostgreSQL. */
export async function fetchAppointments(
  clinicId: string,
  fromIso: string,
  toIso: string,
  professionalId?: string | null
): Promise<ListResult<Appointment>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const client = supabase
  // M-05: el calendario siempre pide una ventana acotada (día, semana o 6 semanas) y la lee completa por
  // páginas, con recuento exacto, para no perder citas por el máximo de filas del servidor.
  const span = (Date.parse(toIso) - Date.parse(fromIso)) / 86400000
  if (!(span > 0) || span > MAX_WINDOW_DAYS) return { error: 'El intervalo de fechas del calendario no es válido.' }
  const res = await fetchAllRows<Appointment>((from, to, withCount) => {
    let query = client
      .from('appointments')
      .select(SELECT, withCount ? { count: 'exact' } : undefined)
      .eq('clinic_id', clinicId)
      .gte('starts_at', fromIso)
      .lt('starts_at', toIso)
    if (professionalId) query = query.eq('professional_id', professionalId)
    return query.order('starts_at').order('id').range(from, to) as unknown as PromiseLike<{ data: Appointment[] | null; error: { code?: string; message?: string } | null; count?: number | null }>
  })
  if (res.error) {
    logDbError('Error al cargar las citas:', res.error)
    return { error: describeDbError(res.error, 'No se han podido cargar las citas.') }
  }
  return { error: null, data: res.data, truncated: res.truncated }
}

export async function fetchAppointment(id: string): Promise<Result<Appointment>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { data, error } = await supabase.from('appointments').select(SELECT).eq('id', id).maybeSingle()
  if (error) {
    logDbError('Error al cargar la cita:', error)
    return { error: describeDbError(error, 'No se ha podido cargar la cita.') }
  }
  if (!data) return { error: 'No se ha encontrado la cita.' }
  return { error: null, data: data as unknown as Appointment }
}

export async function fetchClientAppointments(clinicId: string, clientId: string): Promise<ListResult<Appointment>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const client = supabase
  const res = await fetchAllRows<Appointment>((from, to, withCount) =>
    client
      .from('appointments')
      .select(SELECT, withCount ? { count: 'exact' } : undefined)
      .eq('clinic_id', clinicId)
      .eq('client_id', clientId)
      .order('starts_at', { ascending: false })
      .order('id')
      .range(from, to) as unknown as PromiseLike<{ data: Appointment[] | null; error: { code?: string; message?: string } | null; count?: number | null }>,
    { maxRows: 5000 }
  )
  if (res.error) {
    logDbError('Error al cargar las citas del cliente:', res.error)
    return { error: describeDbError(res.error, 'No se han podido cargar las citas del cliente.') }
  }
  return { error: null, data: res.data, truncated: res.truncated }
}

export async function fetchHistory(appointmentId: string): Promise<Result<AppointmentHistoryEntry[]>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { data, error } = await supabase
    .from('appointment_history')
    .select('id, at, actor, action, changes')
    .eq('appointment_id', appointmentId)
    .order('at', { ascending: false })
    .order('id', { ascending: false })
  if (error) {
    logDbError('Error al cargar el historial:', error)
    return { error: describeDbError(error, 'No se ha podido cargar el historial.') }
  }
  return { error: null, data: (data ?? []) as AppointmentHistoryEntry[] }
}

export interface AppointmentInput {
  clinicId: string
  clientId: string
  professionalId: string
  /** null solo al editar una cita cuyo servicio ya no existe en el catálogo (M-03) */
  serviceId: string | null
  startsAt: string
  durationMinutes: number | null
  notes: string | null
}

export async function createAppointment(
  input: AppointmentInput & { requestId?: string | null; status: 'pending' | 'confirmed' }
): Promise<Result<string>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { data, error } = await supabase.rpc('create_appointment', {
    p_clinic: input.clinicId,
    p_client: input.clientId,
    p_professional: input.professionalId,
    p_service: input.serviceId,
    p_starts_at: input.startsAt,
    p_duration_minutes: input.durationMinutes,
    p_notes: input.notes,
    p_request_id: input.requestId ?? null,
    p_status: input.status
  })
  if (error) {
    logDbError('Error al crear la cita:', error)
    return { error: describeDbError(error, 'No se ha podido crear la cita.') }
  }
  return { error: null, data: data as string }
}

export async function updateAppointment(id: string, input: AppointmentInput): Promise<Result> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { error } = await supabase.rpc('update_appointment', {
    p_id: id,
    p_client: input.clientId,
    p_professional: input.professionalId,
    p_service: input.serviceId,
    p_starts_at: input.startsAt,
    p_duration_minutes: input.durationMinutes,
    p_notes: input.notes
  })
  if (error) {
    logDbError('Error al modificar la cita:', error)
    return { error: describeDbError(error, 'No se ha podido modificar la cita.') }
  }
  return { error: null }
}

export async function setAppointmentStatus(id: string, status: AppointmentStatus, reason?: string | null): Promise<Result> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { error } = await supabase.rpc('set_appointment_status', { p_id: id, p_status: status, p_reason: reason ?? null })
  if (error) {
    logDbError('Error al cambiar el estado de la cita:', error)
    return { error: describeDbError(error, 'No se ha podido cambiar el estado de la cita.') }
  }
  return { error: null }
}

export async function reassignAppointment(id: string, professionalId: string): Promise<Result> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { error } = await supabase.rpc('reassign_appointment', { p_id: id, p_new_professional: professionalId })
  if (error) {
    logDbError('Error al reasignar la cita:', error)
    return { error: describeDbError(error, 'No se ha podido reasignar la cita.') }
  }
  return { error: null }
}

export interface AvailableSlot {
  professional_id: string
  slot_start: string
}

export async function fetchAvailability(params: {
  clinicId: string
  /** null solo al editar una cita cuyo servicio ya no existe en el catálogo (M-03) */
  serviceId: string | null
  professionalId: string | null
  from: string
  to: string
  durationMinutes: number | null
  excludeAppointmentId?: string | null
}): Promise<Result<AvailableSlot[]>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { data, error } = await supabase.rpc('get_availability', {
    p_clinic: params.clinicId,
    p_service: params.serviceId,
    p_professional: params.professionalId,
    p_from: params.from,
    p_to: params.to,
    p_duration_minutes: params.durationMinutes,
    p_exclude_appointment: params.excludeAppointmentId ?? null
  })
  if (error) {
    logDbError('Error al consultar la disponibilidad:', error)
    return { error: describeDbError(error, 'No se ha podido consultar la disponibilidad.') }
  }
  return { error: null, data: (data ?? []) as AvailableSlot[] }
}

export async function findAvailableProfessionals(params: {
  clinicId: string
  serviceId: string
  startsAt: string
  durationMinutes: number
  excludeAppointmentId: string
}): Promise<Result<{ professional_id: string; first_name: string; last_name: string }[]>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { data, error } = await supabase.rpc('find_available_professionals', {
    p_clinic: params.clinicId,
    p_service: params.serviceId,
    p_starts_at: params.startsAt,
    p_duration_minutes: params.durationMinutes,
    p_exclude_appointment: params.excludeAppointmentId
  })
  if (error) {
    logDbError('Error al buscar profesionales:', error)
    return { error: describeDbError(error, 'No se han podido buscar profesionales disponibles.') }
  }
  return { error: null, data: (data ?? []) as { professional_id: string; first_name: string; last_name: string }[] }
}

export interface AffectedAppointment {
  id: string
  starts_at: string
  ends_at: string
  professional_id: string
  client_name: string
  service_name: string
  status: AppointmentStatus
}

export async function fetchAffectedAppointments(
  clinicId: string,
  professionalId: string | null,
  startIso: string,
  endIso: string
): Promise<ListResult<AffectedAppointment>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const client = supabase
  const args = { p_clinic: clinicId, p_professional: professionalId, p_start: startIso, p_end: endIso }
  const res = await fetchAllRows<AffectedAppointment>((from, to, withCount) =>
    client.rpc('appointments_in_range', args, withCount ? { count: 'exact' } : undefined)
      .order('starts_at').order('id').range(from, to) as unknown as PromiseLike<{ data: AffectedAppointment[] | null; error: { code?: string; message?: string } | null; count?: number | null }>
  )
  if (res.error) {
    logDbError('Error al buscar citas afectadas:', res.error)
    return { error: describeDbError(res.error, 'No se han podido comprobar las citas afectadas.') }
  }
  return { error: null, data: res.data, truncated: res.truncated }
}

export async function fetchOutsideSchedule(
  clinicId: string,
  professionalId: string | null
): Promise<ListResult<AffectedAppointment & { reason: string }>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const client = supabase
  type Row = AffectedAppointment & { reason: string }
  const res = await fetchAllRows<Row>((from, to, withCount) =>
    client.rpc('appointments_outside_schedule', { p_clinic: clinicId, p_professional: professionalId }, withCount ? { count: 'exact' } : undefined)
      .order('starts_at').order('id').range(from, to) as unknown as PromiseLike<{ data: Row[] | null; error: { code?: string; message?: string } | null; count?: number | null }>
  )
  if (res.error) {
    logDbError('Error al comprobar el horario:', res.error)
    return { error: describeDbError(res.error, 'No se ha podido comprobar el horario.') }
  }
  return { error: null, data: res.data, truncated: res.truncated }
}
