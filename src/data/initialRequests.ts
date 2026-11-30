import type { ClientRequest } from '../types/request'

const HOUR = 60 * 60 * 1000

function hoursAgo(hours: number): string {
  return new Date(Date.now() - hours * HOUR).toISOString()
}

/** Datos de ejemplo en memoria (ordenados de más reciente a más antigua). */
export function createInitialRequests(): ClientRequest[] {
  return [
    { id: 'seed-1', name: 'Laura Martínez', email: 'laura@email.com', service: 'Fisioterapia', status: 'Pendiente', createdAt: hoursAgo(1) },
    { id: 'seed-2', name: 'Carlos Sánchez', email: 'carlos@email.com', service: 'Rehabilitación', status: 'Contactado', createdAt: hoursAgo(2.5) },
    { id: 'seed-3', name: 'Ana García', email: 'ana@email.com', service: 'Consulta general', status: 'Cerrado', createdAt: hoursAgo(18) },
    { id: 'seed-4', name: 'David López', email: 'david@email.com', service: 'Fisioterapia', status: 'Pendiente', createdAt: hoursAgo(19) },
    { id: 'seed-5', name: 'Marta Ruiz', email: 'marta@email.com', service: 'Rehabilitación', status: 'Cerrado', createdAt: hoursAgo(44) },
    { id: 'seed-6', name: 'Javier Torres', email: 'javier@email.com', service: 'Fisioterapia', status: 'Contactado', createdAt: hoursAgo(70) },
    { id: 'seed-7', name: 'Elena Navarro', email: 'elena@email.com', service: 'Otros', status: 'Cerrado', createdAt: hoursAgo(96) },
    { id: 'seed-8', name: 'Pablo Gil', email: 'pablo@email.com', service: 'Consulta general', status: 'Pendiente', createdAt: hoursAgo(120) }
  ]
}
