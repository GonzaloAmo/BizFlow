<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { AlertCircle, CalendarClock, Check, Loader2, Pencil, Repeat, X, XCircle } from 'lucide-vue-next'
import ConfirmModal from './ConfirmModal.vue'
import { useClinic } from '../composables/useClinic'
import { useCatalog } from '../composables/useCatalog'
import {
  fetchHistory,
  findAvailableProfessionals,
  reassignAppointment,
  setAppointmentStatus
} from '../composables/useAppointments'
import { formatDateTime, formatDayFull, formatTime, ymdInZone } from '../lib/dates'
import type { Appointment, AppointmentHistoryEntry, AppointmentStatus } from '../types/clinic'
import { PRICE_FORMAT, STATUS_LABELS, fullName } from '../types/clinic'

const props = defineProps<{ appointment: Appointment }>()
const emit = defineEmits<{ close: []; edit: [appointment: Appointment]; changed: []; 'open-client': [clientId: string] }>()

const { clinicId, timezone } = useClinic()
const { professionalById, services } = useCatalog()
/** M-03: el servicio de la cita ya no se ofrece para citas nuevas (desactivado o eliminado) */
const serviceRetired = computed(() => {
  if (!a.value) return false
  if (!a.value.service_id) return true
  const s = services.value.find((x) => x.id === a.value?.service_id)
  return !!s && !s.active
})

const history = ref<AppointmentHistoryEntry[]>([])
const historyError = ref('')
const busy = ref(false)
const error = ref('')
const askCancel = ref(false)
const cancelReason = ref('')
const reassigning = ref(false)
const candidates = ref<{ professional_id: string; first_name: string; last_name: string }[]>([])
const newProfessional = ref('')

const a = computed(() => props.appointment)
const started = computed(() => new Date(a.value.starts_at).getTime() <= Date.now())

/** Acciones de estado permitidas (reflejan las transiciones de set_appointment_status) */
const actions = computed<{ to: AppointmentStatus; label: string; primary?: boolean }[]>(() => {
  switch (a.value.status) {
    case 'pending':
      return [{ to: 'confirmed', label: 'Confirmar', primary: true }]
    case 'confirmed':
      return started.value
        ? [
            { to: 'completed', label: 'Marcar como realizada', primary: true },
            { to: 'no_show', label: 'No se presentó' }
          ]
        : [{ to: 'pending', label: 'Volver a pendiente' }]
    case 'completed':
    case 'no_show':
      return [{ to: 'confirmed', label: 'Reabrir como confirmada' }]
    case 'cancelled':
      return [
        { to: 'confirmed', label: 'Reactivar confirmada', primary: true },
        { to: 'pending', label: 'Reactivar pendiente' }
      ]
  }
  return []
})
const editable = computed(() => a.value.status === 'pending' || a.value.status === 'confirmed')

async function loadHistory() {
  const res = await fetchHistory(a.value.id)
  if (res.error) historyError.value = res.error
  else history.value = res.data ?? []
}
onMounted(loadHistory)

async function changeStatus(to: AppointmentStatus, reason?: string | null) {
  busy.value = true
  error.value = ''
  const res = await setAppointmentStatus(a.value.id, to, reason ?? null)
  busy.value = false
  if (res.error) {
    error.value = res.error
    return false
  }
  emit('changed')
  return true
}

async function confirmCancel() {
  if (await changeStatus('cancelled', cancelReason.value.trim() || null)) askCancel.value = false
}

async function startReassign() {
  const serviceId = a.value.service_id
  // M-03: sin servicio en el catálogo no se puede comprobar qué profesionales lo ofrecen
  if (!clinicId.value || !serviceId) return void (error.value = 'El servicio de esta cita ya no existe en el catálogo: no se puede reasignar. Puedes moverla con el mismo profesional o cancelarla y crear una nueva.')
  reassigning.value = true
  error.value = ''
  const res = await findAvailableProfessionals({
    clinicId: clinicId.value,
    serviceId,
    startsAt: a.value.starts_at,
    durationMinutes: a.value.duration_minutes,
    excludeAppointmentId: a.value.id
  })
  if (res.error) error.value = res.error
  candidates.value = (res.data ?? []).filter((c) => c.professional_id !== a.value.professional_id)
  newProfessional.value = candidates.value[0]?.professional_id ?? ''
}

async function confirmReassign() {
  if (!newProfessional.value) return
  busy.value = true
  const res = await reassignAppointment(a.value.id, newProfessional.value)
  busy.value = false
  if (res.error) {
    error.value = res.error
    return
  }
  reassigning.value = false
  emit('changed')
}

const FIELD_LABELS: Record<string, string> = {
  client_verified: 'Confirmada por el cliente',
  status: 'Estado',
  starts_at: 'Fecha y hora',
  duration_minutes: 'Duración',
  professional: 'Profesional',
  service: 'Servicio',
  client: 'Cliente',
  notes: 'Notas',
  cancel_reason: 'Motivo',
  source: 'Origen'
}
const ACTION_LABELS: Record<string, string> = {
  created: 'Cita creada',
  updated: 'Cita modificada',
  status_changed: 'Cambio de estado',
  reassigned: 'Reasignada',
  cancelled: 'Cancelada'
}
const ACTORS: Record<string, string> = { clinic: 'Clínica', client: 'Cliente', system: 'Sistema' }

function formatValue(key: string, value: unknown): string {
  if (value === null || value === undefined || value === '') return '—'
  if (key === 'status') return STATUS_LABELS[value as AppointmentStatus] ?? String(value)
  if (key === 'starts_at') return formatDateTime(String(value), timezone.value)
  if (key === 'duration_minutes') return `${value} min`
  if (key === 'client_verified') return formatDateTime(String(value), timezone.value)
  if (key === 'professional') {
    return fullName(professionalById(String(value))) || String(value)
  }
  return String(value)
}

function describeChange(entry: AppointmentHistoryEntry): string[] {
  return Object.entries(entry.changes ?? {})
    .filter(([key]) => key !== 'source' || entry.action !== 'created')
    .map(([key, c]) => `${FIELD_LABELS[key] ?? key}: ${formatValue(key, c.old)} → ${formatValue(key, c.new)}`)
}
</script>

<template>
  <Teleport to="body">
    <div class="modal-backdrop" @mousedown.self="emit('close')">
      <div class="modal modal-wide" role="dialog" aria-modal="true" aria-labelledby="detail-title">
        <header class="modal-header">
          <div>
            <h2 id="detail-title">{{ a.service_name }}</h2>
            <p>{{ formatDayFull(ymdInZone(new Date(a.starts_at), timezone)) }} · {{ formatTime(a.starts_at, timezone) }}–{{ formatTime(a.ends_at, timezone) }}</p>
          </div>
          <button type="button" class="icon-button" aria-label="Cerrar" @click="emit('close')"><X :size="18" /></button>
        </header>

        <div class="modal-body">
          <div v-if="error" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error }}</span></div>

          <div class="detail-grid">
            <div>
              <small>Estado</small>
              <span :class="['appt-status', `appt-${a.status}`]">{{ STATUS_LABELS[a.status] }}</span>
            </div>
            <div>
              <small>Cliente</small>
              <button type="button" class="text-button" @click="emit('open-client', a.client_id)">
                {{ fullName(a.client) || 'Cliente' }}
              </button>
              <span v-if="a.client?.phone" class="detail-sub">{{ a.client.phone }}</span>
              <span v-if="a.client?.email" class="detail-sub">{{ a.client.email }}</span>
            </div>
            <div>
              <small>Profesional</small>
              <strong>{{ fullName(a.professional) }}</strong>
            </div>
            <div>
              <small>Duración · precio</small>
              <strong>{{ a.duration_minutes }} min · {{ PRICE_FORMAT.format(Number(a.service_price)) }}</strong>
            </div>
            <div>
              <small>Origen</small>
              <strong>{{ a.source === 'public' ? 'Reserva online' : a.source === 'request' ? 'Solicitud' : 'Interna' }}</strong>
              <span v-if="a.source === 'public' && a.client_verified_at" class="detail-sub">Confirmada por el cliente desde su correo</span>
              <span v-else-if="a.source === 'public' && a.status === 'pending' && a.verify_deadline" class="detail-sub" data-test="unverified">Sin confirmar por el cliente: caduca a las {{ formatTime(a.verify_deadline, timezone) }} si no la confirma</span>
            </div>
            <div v-if="a.cancelled_at">
              <small>Cancelada</small>
              <strong>{{ formatDateTime(a.cancelled_at, timezone) }} · {{ a.cancelled_by === 'client' ? 'por el cliente' : a.cancelled_by === 'system' ? 'automáticamente (el cliente no confirmó la reserva online)' : 'por la clínica' }}</strong>
              <span v-if="a.cancel_reason" class="detail-sub">{{ a.cancel_reason }}</span>
            </div>
          </div>

          <p v-if="serviceRetired" class="hint" data-test="detail-service-retired">{{ a.service_id ? 'Este servicio ya no se ofrece para citas nuevas.' : 'Este servicio se eliminó del catálogo; la cita conserva su nombre, duración y precio.' }} La cita sigue siendo válida.</p>

          <p v-if="a.notes" class="detail-notes"><small>Notas administrativas</small>{{ a.notes }}</p>

          <div v-if="reassigning" class="reassign-box">
            <strong>Reasignar a otro profesional</strong>
            <p v-if="!candidates.length" class="hint">Nadie más que ofrezca este servicio está disponible a esa hora.</p>
            <div v-else class="select-wrapper">
              <select v-model="newProfessional" aria-label="Nuevo profesional">
                <option v-for="c in candidates" :key="c.professional_id" :value="c.professional_id">{{ fullName(c) }}</option>
              </select>
            </div>
            <div class="inline-actions">
              <button type="button" class="secondary-button" @click="reassigning = false">Cancelar</button>
              <button type="button" class="primary-button" :disabled="busy || !newProfessional" @click="confirmReassign">Reasignar</button>
            </div>
          </div>

          <section class="history">
            <h3>Historial</h3>
            <p v-if="historyError" class="field-error">{{ historyError }}</p>
            <p v-else-if="!history.length" class="hint">Sin movimientos.</p>
            <ol v-else>
              <li v-for="h in history" :key="h.id">
                <div>
                  <strong>{{ ACTION_LABELS[h.action] ?? h.action }}</strong>
                  <small>{{ formatDateTime(h.at, timezone) }} · {{ ACTORS[h.actor] ?? h.actor }}</small>
                </div>
                <ul v-if="describeChange(h).length">
                  <li v-for="(line, i) in describeChange(h)" :key="i">{{ line }}</li>
                </ul>
              </li>
            </ol>
          </section>
        </div>

        <footer class="modal-footer wrap">
          <button v-if="editable" type="button" class="secondary-button" :disabled="busy" @click="emit('edit', a)"><Pencil :size="14" /> Modificar</button>
          <button v-if="editable && !reassigning" type="button" class="secondary-button" :disabled="busy" @click="startReassign"><Repeat :size="14" /> Reasignar</button>
          <button v-if="editable" type="button" class="secondary-button danger-text" :disabled="busy" @click="askCancel = true"><XCircle :size="14" /> Cancelar cita</button>
          <button
            v-for="act in actions"
            :key="act.to"
            type="button"
            :class="act.primary ? 'primary-button' : 'secondary-button'"
            :disabled="busy"
            @click="changeStatus(act.to)"
          >
            <Loader2 v-if="busy" :size="14" class="spin" />
            <Check v-else-if="act.primary" :size="14" />
            <CalendarClock v-else :size="14" />
            {{ act.label }}
          </button>
        </footer>
      </div>
    </div>

    <ConfirmModal
      v-if="askCancel"
      v-model:reason="cancelReason"
      title="Cancelar la cita"
      message="El hueco quedará libre. Si el cliente tiene correo y los avisos están activados, se le informará."
      confirm-label="Cancelar cita"
      reason-label="Motivo (opcional)"
      danger
      :busy="busy"
      @confirm="confirmCancel"
      @close="askCancel = false"
    />
  </Teleport>
</template>
