import { ref } from 'vue'

export interface ToastMessage {
  id: number
  title: string
  message?: string
  variant: 'success' | 'error'
}

const toast = ref<ToastMessage | null>(null)
let counter = 0

/** Aviso visual compartido por las vistas nuevas (el Dashboard conserva el suyo propio). */
export function useToast() {
  return {
    toast,
    showToast(title: string, variant: 'success' | 'error' = 'success', message?: string) {
      toast.value = { id: ++counter, title, message, variant }
    },
    clearToast() {
      toast.value = null
    }
  }
}
