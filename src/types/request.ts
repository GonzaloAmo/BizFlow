export const REQUEST_STATUSES = ['Pendiente', 'Contactado', 'Cerrado'] as const
export type RequestStatus = (typeof REQUEST_STATUSES)[number]

export const SERVICES = ['Fisioterapia', 'Rehabilitación', 'Consulta general', 'Otros'] as const
export type ServiceType = (typeof SERVICES)[number]

export interface ClientRequest {
  id: string
  name: string
  email: string
  phone?: string
  service: ServiceType
  message?: string
  status: RequestStatus
  /** Fecha de creación en formato ISO 8601 */
  createdAt: string
}

/** Datos que introduce el usuario en el formulario de nueva solicitud */
export interface NewRequestInput {
  name: string
  email: string
  phone: string
  service: ServiceType
  message: string
}
