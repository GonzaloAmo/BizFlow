export type MemberRole = 'admin' | 'receptionist' | 'professional'

export interface Clinic {
  id: string
  name: string
  slug: string
  timezone: string
  contact_email: string | null
  contact_phone: string | null
  address: string | null
  description: string | null
}

export interface ClinicSettings {
  clinic_id: string
  notification_email: string | null
  slot_buffer_minutes: number
  min_notice_hours: number
  max_advance_days: number
  cancellation_deadline_hours: number
  cancellation_policy: string | null
  public_booking_enabled: boolean
  welcome_message: string | null
  logo_url: string | null
  cover_url: string | null
  primary_color: string
  accent_color: string
  send_client_emails: boolean
  /** Solo lo cambia la operación de plataforma (docs/sql/14) */
  email_sending_enabled: boolean
  email_max_per_hour: number
  email_max_per_day: number
  public_verify_minutes: number
  /** M-06: plazos técnicos (días; null = no limpiar). No son plazos legales. */
  email_log_retention_days: number | null
  notification_retention_days: number | null
  /** M-06: anonimización automática por inactividad; null = desactivada (por defecto) */
  client_inactivity_anonymize_days: number | null
  /** M-08: la clínica puede desactivar la IA; los límites solo los cambia la plataforma */
  ai_enabled?: boolean
  ai_max_per_day?: number
  ai_max_per_minute?: number
}

export interface Professional {
  id: string
  clinic_id: string
  first_name: string
  last_name: string
  email: string | null
  phone: string | null
  specialty: string | null
  color: string
  active: boolean
  created_at: string
}

export interface Service {
  id: string
  clinic_id: string
  name: string
  description: string | null
  duration_minutes: number
  price: number
  active: boolean
}

export interface WorkingHour {
  id?: string
  weekday: number // 1 = lunes ... 7 = domingo
  start_minute: number
  end_minute: number
}

export interface ProfessionalWorkingHour extends WorkingHour {
  professional_id: string
}

export type TimeOffKind = 'vacation' | 'sick_leave' | 'permit' | 'absence' | 'holiday' | 'closure'

export interface TimeOff {
  id: string
  clinic_id: string
  professional_id: string | null
  kind: TimeOffKind
  starts_at: string
  ends_at: string
  note: string | null
}

export interface Client {
  id: string
  clinic_id: string
  first_name: string
  last_name: string
  phone: string | null
  email: string | null
  notes: string | null
  created_at: string
  /** M-06: fecha de anonimización (los datos de contacto ya no existen) */
  anonymized_at?: string | null
  /** M-06: conservación de datos activa (impide anonimizar o eliminar) */
  retention_hold?: boolean
  retention_hold_reason?: string | null
}

export type AppointmentStatus = 'pending' | 'confirmed' | 'completed' | 'cancelled' | 'no_show'

export interface Appointment {
  id: string
  clinic_id: string
  client_id: string
  professional_id: string
  service_id: string | null
  service_name: string
  service_duration_minutes: number
  service_price: number
  starts_at: string
  ends_at: string
  duration_minutes: number
  status: AppointmentStatus
  notes: string | null
  source: 'internal' | 'public' | 'request'
  request_id: string | null
  created_at: string
  confirmed_at: string | null
  cancelled_at: string | null
  cancelled_by: 'clinic' | 'client' | 'system' | null
  /** Reservas online: momento en que el cliente confirmó con el enlace del correo */
  client_verified_at: string | null
  verify_deadline: string | null
  cancel_reason: string | null
  client?: { first_name: string; last_name: string; phone: string | null; email: string | null } | null
  professional?: { first_name: string; last_name: string; color: string } | null
}

export interface AppointmentHistoryEntry {
  id: number
  at: string
  actor: 'clinic' | 'client' | 'system'
  action: 'created' | 'updated' | 'status_changed' | 'reassigned' | 'cancelled'
  changes: Record<string, { old?: unknown; new?: unknown }>
}

export interface AppNotification {
  id: number
  kind: string
  title: string
  body: string | null
  appointment_id: string | null
  created_at: string
  read_at: string | null
}

export const STATUS_LABELS: Record<AppointmentStatus, string> = {
  pending: 'Pendiente de confirmación',
  confirmed: 'Confirmada',
  completed: 'Realizada',
  cancelled: 'Cancelada',
  no_show: 'No presentado'
}

export const STATUS_SHORT: Record<AppointmentStatus, string> = {
  pending: 'Pendiente',
  confirmed: 'Confirmada',
  completed: 'Realizada',
  cancelled: 'Cancelada',
  no_show: 'No presentado'
}

export const TIME_OFF_LABELS: Record<TimeOffKind, string> = {
  vacation: 'Vacaciones',
  sick_leave: 'Baja',
  permit: 'Permiso',
  absence: 'Ausencia puntual',
  holiday: 'Festivo',
  closure: 'Cierre de la clínica'
}

export const PROFESSIONAL_TIME_OFF_KINDS: TimeOffKind[] = ['vacation', 'sick_leave', 'permit', 'absence']
export const CLINIC_TIME_OFF_KINDS: TimeOffKind[] = ['holiday', 'closure']

export const ROLE_LABELS: Record<MemberRole, string> = {
  admin: 'Administrador',
  receptionist: 'Recepción',
  professional: 'Profesional'
}

export function fullName(p: { first_name: string; last_name?: string | null } | null | undefined): string {
  return p ? `${p.first_name} ${p.last_name ?? ''}`.trim() : ''
}

/** Clave de un día de la semana ISO (1-7) a nombre corto */
export const PRICE_FORMAT = new Intl.NumberFormat('es-ES', { style: 'currency', currency: 'EUR' })
