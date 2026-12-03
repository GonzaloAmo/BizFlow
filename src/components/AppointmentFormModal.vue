<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { AlertCircle, Loader2, X } from 'lucide-vue-next'
import ClientPicker from './ClientPicker.vue'
import { fetchClient } from '../composables/useClients'
import { useClinic } from '../composables/useClinic'
import { useCatalog } from '../composables/useCatalog'
import { createAppointment, fetchAvailability, updateAppointment, type AvailableSlot } from '../composables/useAppointments'
import { addDays, formatTime, todayYmd, ymdInZone } from '../lib/dates'
import type { Appointment, Client } from '../types/clinic'
import { fullName } from '../types/clinic'

const props = defineProps<{
  /** Cita existente (modo edición) */
  appointment?: Appointment | null
  initial?: {
    startsAt?: string
    professionalId?: string
    clientId?: string
    serviceId?: string
    requestId?: string
    prefill?: { name: string; email: string; phone: string; message?: string }
  } | null
}>()
const emit = defineEmits<{ close: []; saved: [id: string] }>()

const { clinicId, timezone } = useClinic()
const { activeServices, activeProfessionals, services, serviceLinks, professionalById, serviceById } = useCatalog()

const editing = !!props.appointment
const client = ref<Client | null>(null)
const serviceId = ref(props.appointment?.service_id ?? props.initial?.serviceId ?? '')
const professionalId = ref(props.appointment?.professional_id ?? props.initial?.professionalId ?? '')
const date = ref(
  ymdInZone(new Date(props.appointment?.starts_at ?? props.initial?.startsAt ?? Date.now()), timezone.value)
)
const selectedSlot = ref(props.appointment?.starts_at ?? props.initial?.startsAt ?? '')
const duration = ref<number | null>(props.appointment ? props.appointment.duration_minutes : null)
const notes = ref(props.appointment?.notes ?? props.initial?.prefill?.message?.slice(0, 500) ?? '')
const status = ref<'pending' | 'confirmed'>('confirmed')

const slots = ref<AvailableSlot[]>([])
const loadingSlots = ref(false)
const slotsError = ref('')
const saving = ref(false)
const error = ref('')
let token = 0

const serviceOptions = computed(() => {
  const list = activeServices.value.slice()
  const current = props.appointment?.service_id
  if (current && !list.some((s) => s.id === current)) {
    const s = services.value.find((x) => x.id === current)
    if (s) list.push(s)
  }
  return list
})
// M-03: una cita existente conserva su servicio y su profesional aunque esa combinación ya no se ofrezca
// para citas nuevas. Si el servicio se borró del catálogo, la cita mantiene su copia (nombre, duración).
const serviceDeleted = editing && !props.appointment?.service_id
const keepsOriginalService = computed(() => editing && (serviceDeleted || serviceId.value === props.appointment?.service_id))
const retiredService = computed(() => {
  if (!editing || serviceDeleted) return false
  const s = services.value.find((x) => x.id === props.appointment?.service_id)
  return !!s && !s.active
})
const professionalOptions = computed(() => {
  const list = activeProfessionals.value.filter(
    (p) => (!serviceId.value && !serviceDeleted) || (serviceLinks.value[p.id] ?? []).includes(serviceId.value)
  )
  const original = props.appointment ? professionalById(props.appointment.professional_id) : null
  if (keepsOriginalService.value && original?.active && !list.some((p) => p.id === original.id)) list.push(original)
  return serviceDeleted ? list.filter((p) => p.id === original?.id) : list
})
/** Profesional de la cita que ya no ofrece el servicio (se le mantiene para esta cita) */
const keptProfessionalId = computed(() => {
  const id = props.appointment?.professional_id
  if (!id || !keepsOriginalService.value || serviceDeleted) return null
  return (serviceLinks.value[id] ?? []).includes(props.appointment?.service_id ?? '') ? null : id
})
const originalProfessionalInactive = computed(() => {
  if (!props.appointment) return false
  const p = professionalById(props.appointment.professional_id)
  return !!p && !p.active
})
const service = computed(() => serviceById(serviceId.value))
const effectiveDuration = computed(() => duration.value ?? service.value?.duration_minutes ?? (serviceDeleted ? props.appointment?.duration_minutes ?? 0 : 0))

watch(serviceId, () => {
  if (professionalId.value && !professionalOptions.value.some((p) => p.id === professionalId.value)) professionalId.value = ''
  if (!editing || serviceId.value !== props.appointment?.service_id) duration.value = null
})

async function loadClientFromProps() {
  const id = props.appointment?.client_id ?? props.initial?.clientId
  if (!id) return
  const a = props.appointment?.client
  if (a) {
    client.value = { id, clinic_id: clinicId.value ?? '', first_name: a.first_name, last_name: a.last_name, phone: a.phone, email: a.email, notes: null, created_at: '' }
  } else {
    const res = await fetchClient(id)
    if (res.data) client.value = res.data
  }
}
void loadClientFromProps()

async function loadSlots() {
  slots.value = []
  slotsError.value = ''
  if (!clinicId.value || (!serviceId.value && !serviceDeleted) || !date.value) return
  const current = ++token
  loadingSlots.value = true
  const res = await fetchAvailability({
    clinicId: clinicId.value,
    serviceId: serviceId.value || null,
    professionalId: professionalId.value || null,
    from: date.value,
    to: date.value,
    durationMinutes: duration.value,
    excludeAppointmentId: props.appointment?.id ?? null
  })
  if (current !== token) return
  loadingSlots.value = false
  if (res.error) slotsError.value = res.error
  else {
    slots.value = res.data ?? []
    // Si la hora elegida ya no está libre (cambio de día, horario modificado…) se obliga a elegir otra
    if (selectedSlot.value && !slots.value.some((s) => s.slot_start === selectedSlot.value)) selectedSlot.value = ''
  }
}
watch([serviceId, professionalId, date, duration], () => void loadSlots(), { immediate: true })

/** Horas únicas (si hay varios profesionales libres a la misma hora se asigna el primero) */
const timeButtons = computed(() => {
  const seen = new Map<string, AvailableSlot>()
  for (const s of slots.value) if (!seen.has(s.slot_start)) seen.set(s.slot_start, s)
  return [...seen.values()].sort((a, b) => a.slot_start.localeCompare(b.slot_start))
})

function slotProfessional(slotStart: string): string {
  if (professionalId.value) return professionalId.value
  const candidates = slots.value.filter((s) => s.slot_start === slotStart).map((s) => s.professional_id)
  // Preferir al profesional ya asignado en edición
  if (props.appointment && candidates.includes(props.appointment.professional_id)) return props.appointment.professional_id
  return candidates[0]
}

const selectedLabel = computed(() => {
  if (!selectedSlot.value) return ''
  const pro = professionalById(slotProfessional(selectedSlot.value) || professionalId.value)
  return `${formatTime(selectedSlot.value, timezone.value)}${pro ? ' · ' + fullName(pro) : ''}`
})

const minDate = todayYmd(timezone.value)
const maxDate = addDays(minDate, 365)

async function submit() {
  error.value = ''
  if (!clinicId.value) return
  if (!client.value) return void (error.value = 'Selecciona o crea un cliente.')
  if (!serviceId.value && !serviceDeleted) return void (error.value = 'Selecciona un servicio.')
  if (!selectedSlot.value) return void (error.value = 'Elige una hora disponible.')
  const proId = slotProfessional(selectedSlot.value)
  if (!proId) return void (error.value = 'Elige una hora disponible.')

  saving.value = true
  const input = {
    clinicId: clinicId.value,
    clientId: client.value.id,
    professionalId: proId,
    serviceId: serviceId.value || null,
    startsAt: selectedSlot.value,
    durationMinutes: duration.value || null,
    notes: notes.value.trim() || null
  }
  if (props.appointment) {
    const res = await updateAppointment(props.appointment.id, input)
    saving.value = false
    if (res.error) {
      error.value = res.error
      void loadSlots()
      return
    }
    emit('saved', props.appointment.id)
  } else {
    const res = await createAppointment({ ...input, requestId: props.initial?.requestId ?? null, status: status.value })
    saving.value = false
    if (res.error || !res.data) {
      error.value = res.error ?? 'No se ha podido crear la cita.'
      // Probablemente alguien ocupó la hora: se refrescan los huecos
      selectedSlot.value = ''
      void loadSlots()
      return
    }
    emit('saved', res.data)
  }
}
</script>

<template>
  <Teleport to="body">
    <div class="modal-backdrop" @mousedown.self="emit('close')">
      <div class="modal modal-wide" role="dialog" aria-modal="true" aria-labelledby="appt-title">
        <header class="modal-header">
          <div>
            <h2 id="appt-title">{{ editing ? 'Modificar cita' : 'Nueva cita' }}</h2>
            <p>{{ editing ? 'Se volverá a comprobar la disponibilidad al guardar.' : 'Elige cliente, servicio y una hora disponible.' }}</p>
          </div>
          <button type="button" class="icon-button" aria-label="Cerrar" @click="emit('close')"><X :size="18" /></button>
        </header>

        <form class="modal-form" novalidate @submit.prevent="submit">
          <div class="modal-body">
            <div v-if="error" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error }}</span></div>

            <div class="form-field">
              <label>Cliente <span class="required">*</span></label>
              <ClientPicker
                v-if="clinicId"
                :clinic-id="clinicId"
                :selected="client"
                :prefill="initial?.prefill ?? null"
                @select="client = $event"
              />
            </div>

            <div class="form-row">
              <div class="form-field">
                <label for="appt-service">Servicio <span class="required">*</span></label>
                <div class="select-wrapper">
                  <select v-if="!serviceDeleted" id="appt-service" v-model="serviceId">
                    <option value="" disabled>Selecciona un servicio</option>
                    <option v-for="s in serviceOptions" :key="s.id" :value="s.id">{{ s.name }} · {{ s.duration_minutes }} min{{ s.active ? '' : ' (ya no se ofrece)' }}</option>
                  </select>
                  <input v-else id="appt-service" type="text" :value="`${appointment?.service_name} (eliminado del catálogo)`" disabled />
                </div>
                <p v-if="serviceDeleted" class="hint" data-test="service-deleted">El servicio ya no existe en el catálogo: la cita conserva su nombre y duración y puede moverse con el mismo profesional, pero no reasignarse.</p>
                <p v-else-if="retiredService && keepsOriginalService" class="hint" data-test="service-retired">Este servicio ya no se ofrece para citas nuevas; esta cita existente puede moverse o reasignarse a quien lo ofrezca.</p>
              </div>
              <div class="form-field">
                <label for="appt-pro">Profesional</label>
                <div class="select-wrapper">
                  <select id="appt-pro" v-model="professionalId">
                    <option value="">Cualquiera disponible</option>
                    <option v-for="p in professionalOptions" :key="p.id" :value="p.id">{{ fullName(p) }}{{ p.id === keptProfessionalId ? ' (ya no ofrece este servicio)' : '' }}</option>
                  </select>
                </div>
                <p v-if="originalProfessionalInactive" class="hint" data-test="professional-inactive">El profesional de esta cita está desactivado: para moverla, reasígnala a otro profesional o cancélala.</p>
              </div>
            </div>

            <div class="form-row">
              <div class="form-field">
                <label for="appt-date">Fecha</label>
                <input id="appt-date" v-model="date" type="date" :min="editing ? undefined : minDate" :max="maxDate" />
              </div>
              <div class="form-field">
                <label for="appt-duration">Duración (min)</label>
                <input
                  id="appt-duration"
                  v-model.number="duration"
                  type="number"
                  min="5"
                  max="480"
                  step="5"
                  :placeholder="service ? String(service.duration_minutes) : 'Según el servicio'"
                />
              </div>
            </div>

            <div class="form-field">
              <label>Hora disponible <span class="required">*</span></label>
              <p v-if="!serviceId" class="hint">Selecciona un servicio para ver los huecos.</p>
              <p v-else-if="loadingSlots" class="hint"><Loader2 :size="14" class="spin" /> Buscando huecos…</p>
              <p v-else-if="slotsError" class="field-error"><AlertCircle :size="13" /> {{ slotsError }}</p>
              <p v-else-if="!timeButtons.length" class="hint">
                No hay huecos libres ese día (horario, ausencias, descansos o citas existentes). Prueba otro día o profesional.
              </p>
              <div v-else class="slot-grid" role="listbox" aria-label="Horas disponibles">
                <button
                  v-for="s in timeButtons"
                  :key="s.slot_start"
                  type="button"
                  role="option"
                  :aria-selected="selectedSlot === s.slot_start"
                  :class="['slot-button', { selected: selectedSlot === s.slot_start }]"
                  @click="selectedSlot = s.slot_start"
                >
                  {{ formatTime(s.slot_start, timezone) }}
                </button>
              </div>
              <p v-if="selectedSlot" class="hint">Seleccionada: <strong>{{ selectedLabel }}</strong> · {{ effectiveDuration }} min</p>
            </div>

            <div v-if="!editing" class="form-field">
              <label for="appt-status">Estado inicial</label>
              <div class="select-wrapper">
                <select id="appt-status" v-model="status">
                  <option value="confirmed">Confirmada</option>
                  <option value="pending">Pendiente de confirmación</option>
                </select>
              </div>
            </div>

            <div class="form-field">
              <label for="appt-notes">Notas administrativas <span class="optional">(opcional)</span></label>
              <textarea id="appt-notes" v-model="notes" rows="2" maxlength="500" placeholder="Solo información administrativa. No escribas datos clínicos."></textarea>
            </div>
          </div>

          <footer class="modal-footer">
            <button type="button" class="secondary-button" @click="emit('close')">Cancelar</button>
            <button type="submit" class="primary-button" :disabled="saving">
              <Loader2 v-if="saving" :size="15" class="spin" />
              {{ editing ? 'Guardar cambios' : 'Crear cita' }}
            </button>
          </footer>
        </form>
      </div>
    </div>
  </Teleport>
</template>
