// Cliente de la Edge Function pública «public-booking». No usa sesión: cualquier visitante puede
// llamarla. Solo se envía la clave publishable (pública por diseño) y nunca se reciben ids internos
// de clientes o citas.

const url = import.meta.env.VITE_SUPABASE_URL?.trim()
const key = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim()

export interface PublicService { id: string; name: string; description: string | null; duration_minutes: number; price: number }
export interface PublicProfessional { id: string; name: string; specialty: string | null; service_ids: string[] }
export interface PublicClinic {
  found: boolean
  clinic?: { name: string; slug: string; description: string | null; address: string | null; phone: string | null; email: string | null; timezone: string }
  branding?: { logo_url: string | null; cover_url: string | null; primary_color: string; accent_color: string; welcome_message: string | null }
  booking?: { cancellation_deadline_hours: number; cancellation_policy: string | null; min_notice_hours: number; max_advance_days: number; verify_minutes?: number }
  services?: PublicService[]
  professionals?: PublicProfessional[]
}
export interface PublicAvailability { ok: boolean; error?: string; timezone?: string; duration_minutes?: number; slots?: string[] }
export interface PublicBookingResult {
  ok: boolean
  error?: string
  code?: string
  clinic_name?: string
  service_name?: string
  professional_name?: string
  date_text?: string
  time_text?: string
  will_email?: boolean
  needs_verification?: boolean
  verify_minutes?: number
}
export interface PublicCancelInfo {
  found: boolean
  status?: string
  can_cancel?: boolean
  clinic_name?: string
  clinic_phone?: string | null
  service_name?: string
  professional_name?: string
  date_text?: string
  time_text?: string
  deadline_hours?: number
  cancellation_policy?: string | null
}
export interface PublicCancelResult { ok: boolean; already?: boolean; error?: string; code?: string }
export interface PublicVerifyInfo {
  found: boolean
  state?: 'pending' | 'verified' | 'expired' | 'cancelled'
  clinic_name?: string
  service_name?: string
  professional_name?: string
  date_text?: string
  time_text?: string
  deadline_text?: string | null
}

async function call<T>(payload: Record<string, unknown>): Promise<T> {
  if (!url || !key) throw new Error('La reserva online no está configurada.')
  let response: Response
  try {
    response = await fetch(`${url}/functions/v1/public-booking`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', apikey: key },
      body: JSON.stringify(payload)
    })
  } catch {
    throw new Error('No se pudo conectar. Comprueba tu conexión e inténtalo de nuevo.')
  }
  let data: unknown = null
  try {
    data = await response.json()
  } catch {
    // respuesta sin JSON
  }
  if (response.status === 429) throw new Error('Demasiadas solicitudes. Espera un momento e inténtalo de nuevo.')
  if (!response.ok && !(data && typeof data === 'object')) throw new Error('No se ha podido completar la operación.')
  return data as T
}

export const publicBooking = {
  clinic: (slug: string) => call<PublicClinic>({ action: 'clinic', slug }),
  availability: (slug: string, serviceId: string, professionalId: string | null, from: string, to: string) =>
    call<PublicAvailability>({ action: 'availability', slug, service_id: serviceId, professional_id: professionalId, from, to }),
  book: (input: {
    slug: string; serviceId: string; professionalId: string | null; startsAt: string
    firstName: string; lastName: string; phone: string; email: string; website: string; elapsedMs: number; captchaToken: string
  }) =>
    call<PublicBookingResult>({
      action: 'book', slug: input.slug, service_id: input.serviceId, professional_id: input.professionalId,
      starts_at: input.startsAt, first_name: input.firstName, last_name: input.lastName, phone: input.phone,
      email: input.email, website: input.website, elapsed_ms: input.elapsedMs,
      captcha_token: input.captchaToken
    }),
  cancelInfo: (token: string) => call<PublicCancelInfo>({ action: 'cancel_info', token }),
  cancel: (token: string, reason: string) => call<PublicCancelResult>({ action: 'cancel', token, reason }),
  verifyInfo: (token: string) => call<PublicVerifyInfo>({ action: 'verify_info', token }),
  verify: (token: string) => call<PublicCancelResult>({ action: 'verify', token })
}
