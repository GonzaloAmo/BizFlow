import { computed, ref } from 'vue'

export const VIEWS = [
  'dashboard',
  'requests',
  'appointments',
  'clients',
  'professionals',
  'services',
  'stats',
  'settings'
] as const
export type ViewName = (typeof VIEWS)[number]

const isView = (value: string): value is ViewName => (VIEWS as readonly string[]).includes(value)

function readHash(): { view: ViewName; params: URLSearchParams } {
  const raw = window.location.hash.replace(/^#\/?/, '')
  const [path, query = ''] = raw.split('?')
  return { view: isView(path) ? path : 'dashboard', params: new URLSearchParams(query) }
}

const current = ref(readHash())

if (typeof window !== 'undefined') {
  window.addEventListener('hashchange', () => {
    current.value = readHash()
  })
}

/** Navegación mínima basada en el hash (#/citas…): no requiere configurar el servidor. */
export function useRoute() {
  return {
    view: computed(() => current.value.view),
    params: computed(() => current.value.params),
    navigate(view: ViewName, params?: Record<string, string>) {
      const query = params && Object.keys(params).length ? `?${new URLSearchParams(params).toString()}` : ''
      window.location.hash = `#/${view}${query}`
    }
  }
}
