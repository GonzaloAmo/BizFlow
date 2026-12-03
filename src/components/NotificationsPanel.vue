<script setup lang="ts">
import { ref } from 'vue'
import { Bell, CheckCheck } from 'lucide-vue-next'
import { useNotifications } from '../composables/useNotifications'
import { useClinic } from '../composables/useClinic'
import { formatDateTime } from '../lib/dates'
import { useRoute } from '../composables/useRoute'

const { notifications, unreadCount, markAllRead, load } = useNotifications()
const { timezone } = useClinic()
const { navigate } = useRoute()
const open = ref(false)

function toggle() {
  open.value = !open.value
  if (open.value) void load()
}

function openAppointment(id: string | null) {
  open.value = false
  if (id) navigate('appointments', { appointment: id })
}
</script>

<template>
  <div class="notif-wrap">
    <button type="button" class="icon-button notif-button" :aria-expanded="open" aria-label="Notificaciones" @click="toggle">
      <Bell :size="19" />
      <span v-if="unreadCount" class="notif-badge">{{ unreadCount > 9 ? '9+' : unreadCount }}</span>
    </button>
    <div v-if="open" class="notif-panel" role="dialog" aria-label="Notificaciones">
      <div class="notif-head">
        <strong>Notificaciones</strong>
        <button type="button" class="text-button" :disabled="!unreadCount" @click="markAllRead">
          <CheckCheck :size="14" /> Marcar leídas
        </button>
      </div>
      <p v-if="!notifications.length" class="notif-empty">No hay notificaciones todavía.</p>
      <ul v-else class="notif-list">
        <li v-for="n in notifications" :key="n.id">
          <button type="button" :class="['notif-item', { unread: !n.read_at }]" @click="openAppointment(n.appointment_id)">
            <strong>{{ n.title }}</strong>
            <span v-if="n.body">{{ n.body }}</span>
            <small>{{ formatDateTime(n.created_at, timezone) }}</small>
          </button>
        </li>
      </ul>
    </div>
  </div>
</template>
