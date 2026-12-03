// Carga y muestra el widget de Cloudflare Turnstile (sin dependencias). El token que devuelve el widget
// NO demuestra nada por sí solo: la Edge Function public-booking lo verifica con Cloudflare en el
// servidor usando el secreto TURNSTILE_SECRET_KEY, que nunca llega al navegador.

interface TurnstileApi {
  render: (el: HTMLElement, opts: Record<string, unknown>) => string
  reset: (id?: string) => void
  remove: (id?: string) => void
}
declare global {
  interface Window { turnstile?: TurnstileApi }
}

const SCRIPT_URL = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit'
let loading: Promise<TurnstileApi> | null = null

export const turnstileSiteKey = import.meta.env.VITE_TURNSTILE_SITE_KEY?.trim() ?? ''

export function loadTurnstile(): Promise<TurnstileApi> {
  if (window.turnstile) return Promise.resolve(window.turnstile)
  if (loading) return loading
  loading = new Promise<TurnstileApi>((resolve, reject) => {
    const script = document.createElement('script')
    script.src = SCRIPT_URL
    script.async = true
    script.defer = true
    script.onload = () => (window.turnstile ? resolve(window.turnstile) : reject(new Error('turnstile')))
    script.onerror = () => {
      loading = null
      reject(new Error('turnstile'))
    }
    document.head.appendChild(script)
  })
  return loading
}

export interface TurnstileHandlers {
  onToken: (token: string) => void
  onExpire: () => void
  onError: () => void
}

/** Muestra el widget en `el` y devuelve su id (para reiniciarlo o quitarlo). */
export async function renderTurnstile(el: HTMLElement, handlers: TurnstileHandlers): Promise<string> {
  const api = await loadTurnstile()
  return api.render(el, {
    sitekey: turnstileSiteKey,
    action: 'book',
    language: 'es',
    callback: handlers.onToken,
    'expired-callback': handlers.onExpire,
    'error-callback': handlers.onError
  })
}

export function resetTurnstile(id: string | null) {
  if (id && window.turnstile) window.turnstile.reset(id)
}

export function removeTurnstile(id: string | null) {
  if (id && window.turnstile) window.turnstile.remove(id)
}
