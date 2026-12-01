import { computed, type Ref } from 'vue'
import type { ClientRequest } from '../types/request'

const DAY = 24 * 60 * 60 * 1000

export function formatPercent(value: number): string {
  return value.toLocaleString('es-ES', { minimumFractionDigits: 1, maximumFractionDigits: 1 })
}

function startOfWeek(date: Date): Date {
  const start = new Date(date)
  start.setHours(0, 0, 0, 0)
  start.setDate(start.getDate() - ((start.getDay() + 6) % 7)) // lunes
  return start
}

/** Análisis ya recuperados, indexados por id de solicitud (solo se necesita la prioridad). */
export type PriorityLookup = Record<string, { priority: string } | undefined>

/** La IA puede devolver "Alta", "alta" o " Alta ": se compara sin distinguir mayúsculas ni espacios. */
function isHighPriority(priority: string | undefined): boolean {
  return priority?.trim().toLowerCase() === 'alta'
}

/**
 * Todas las estadísticas del dashboard se derivan de la lista de solicitudes.
 * `analyses` es opcional: son los análisis de IA ya cargados (no se vuelve a consultar nada).
 */
export function useRequestStats(requests: Ref<ClientRequest[]>, analyses?: Ref<PriorityLookup>) {
  const total = computed(() => requests.value.length)
  const pending = computed(() => requests.value.filter((r) => r.status === 'Pendiente').length)
  const contacted = computed(() => requests.value.filter((r) => r.status === 'Contactado').length)
  const closed = computed(() => requests.value.filter((r) => r.status === 'Cerrado').length)

  const conversionRate = computed(() => (total.value ? (closed.value / total.value) * 100 : 0))

  function share(count: number): number {
    return total.value ? (count / total.value) * 100 : 0
  }

  const createdToday = computed(() => {
    const today = new Date().setHours(0, 0, 0, 0)
    return requests.value.filter((r) => new Date(r.createdAt).getTime() >= today).length
  })

  /** Solicitudes por día (lunes a domingo) de la semana actual y total de la anterior. */
  const weekly = computed(() => {
    const start = startOfWeek(new Date()).getTime()
    const counts = [0, 0, 0, 0, 0, 0, 0]
    let previous = 0

    for (const request of requests.value) {
      const time = new Date(request.createdAt).getTime()
      if (time >= start) {
        const index = Math.min(6, Math.floor((time - start) / DAY))
        counts[index] = (counts[index] ?? 0) + 1
      } else if (time >= start - 7 * DAY) {
        previous++
      }
    }

    const sum = counts.reduce((acc, n) => acc + n, 0)
    const trend = previous > 0 ? ((sum - previous) / previous) * 100 : null
    return { counts, total: sum, trend }
  })

  // --- Prioridad alta ---
  // Criterio: solicitudes ABIERTAS (Pendiente o Contactado) cuyo análisis guardado tiene prioridad Alta.
  // Las cerradas no cuentan: ya no requieren atención. Solo se cuentan solicitudes de la lista actual,
  // así que un análisis huérfano (de una solicitud que ya no existe) nunca suma.
  const open = computed(() => requests.value.filter((r) => r.status !== 'Cerrado'))
  const openCount = computed(() => open.value.length)
  const openAnalyzed = computed(() => open.value.filter((r) => !!analyses?.value[r.id]).length)
  const highPriorityOpen = computed(
    () => open.value.filter((r) => isHighPriority(analyses?.value[r.id]?.priority)).length
  )

  return {
    total,
    pending,
    contacted,
    closed,
    conversionRate,
    createdToday,
    weekly,
    share,
    openCount,
    openAnalyzed,
    highPriorityOpen
  }
}
