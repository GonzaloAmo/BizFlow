import { computed, effectScope, onScopeDispose, ref, watch } from 'vue'
import { supabase } from '../lib/supabase'
import { logDbError } from '../lib/errors'
import { useClinic } from './useClinic'
import type { AppNotification } from '../types/clinic'

const { clinicId, canManageAppointments } = useClinic()

const notifications = ref<AppNotification[]>([])
const loading = ref(false)
let timer: ReturnType<typeof setInterval> | undefined
let token = 0

async function load(): Promise<void> {
  const id = clinicId.value
  if (!supabase || !id || !canManageAppointments.value) return
  const current = ++token
  loading.value = true
  const { data, error } = await supabase
    .from('notifications')
    .select('id, kind, title, body, appointment_id, created_at, read_at')
    .eq('clinic_id', id)
    .order('created_at', { ascending: false })
    .limit(40)
  if (current !== token) return
  loading.value = false
  if (error) {
    logDbError('Error al cargar las notificaciones:', error)
    return
  }
  notifications.value = (data ?? []) as AppNotification[]
}

async function markAllRead(): Promise<void> {
  if (!supabase || !clinicId.value) return
  const unread = notifications.value.filter((n) => !n.read_at)
  if (!unread.length) return
  const now = new Date().toISOString()
  const { error } = await supabase
    .from('notifications')
    .update({ read_at: now })
    .eq('clinic_id', clinicId.value)
    .is('read_at', null)
  if (error) {
    logDbError('Error al marcar las notificaciones:', error)
    return
  }
  notifications.value = notifications.value.map((n) => (n.read_at ? n : { ...n, read_at: now }))
}

effectScope(true).run(() => {
  watch(
    clinicId,
    (id) => {
      token++
      notifications.value = []
      clearInterval(timer)
      if (id) {
        void load()
        // Actualización periódica sencilla (cada minuto, solo con la pestaña visible)
        timer = setInterval(() => {
          if (document.visibilityState === 'visible') void load()
        }, 60_000)
      }
    },
    { immediate: true }
  )
  onScopeDispose(() => clearInterval(timer))
})

export function useNotifications() {
  return {
    notifications,
    loading,
    unreadCount: computed(() => notifications.value.filter((n) => !n.read_at).length),
    load,
    markAllRead
  }
}
