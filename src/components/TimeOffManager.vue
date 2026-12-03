<script setup lang="ts">
import { computed, ref } from 'vue'
import { AlertCircle, Loader2, Trash2 } from 'lucide-vue-next'
import ConfirmModal from './ConfirmModal.vue'
import { useCatalog } from '../composables/useCatalog'
import { useClinic } from '../composables/useClinic'
import { useToast } from '../composables/useToast'
import { fetchAffectedAppointments, type AffectedAppointment } from '../composables/useAppointments'
import { addDays, formatDateTime, ymdInZone, zonedToUtc, todayYmd } from '../lib/dates'
import type { TimeOff, TimeOffKind } from '../types/clinic'
import { CLINIC_TIME_OFF_KINDS, PROFESSIONAL_TIME_OFF_KINDS, TIME_OFF_LABELS } from '../types/clinic'

const props = defineProps<{ professionalId: string | null }>()

const { clinicId, timezone } = useClinic()
const { timeOff, addTimeOff, removeTimeOff } = useCatalog()
const { showToast } = useToast()

const kinds = computed<TimeOffKind[]>(() => (props.professionalId ? PROFESSIONAL_TIME_OFF_KINDS : CLINIC_TIME_OFF_KINDS))
const kind = ref<TimeOffKind>(kinds.value[0])
const from = ref(todayYmd(timezone.value))
const to = ref(todayYmd(timezone.value))
const allDay = ref(true)
const fromTime = ref('09:00')
const toTime = ref('13:00')
const note = ref('')
const error = ref('')
const saving = ref(false)
const affected = ref<AffectedAppointment[] | null>(null)
const acknowledged = ref(false)
const toDelete = ref<TimeOff | null>(null)

const list = computed(() =>
  timeOff.value
    .filter((t) => (props.professionalId ? t.professional_id === props.professionalId : t.professional_id === null))
    .sort((a, b) => b.starts_at.localeCompare(a.starts_at))
)

function range(): { start: Date; end: Date } | string {
  if (!from.value || !to.value) return 'Indica las fechas.'
  if (to.value < from.value) return 'La fecha final no puede ser anterior a la inicial.'
  const toMin = (v: string) => Number(v.slice(0, 2)) * 60 + Number(v.slice(3, 5))
  const start = allDay.value ? zonedToUtc(from.value, 0, timezone.value) : zonedToUtc(from.value, toMin(fromTime.value), timezone.value)
  const end = allDay.value ? zonedToUtc(addDays(to.value, 1), 0, timezone.value) : zonedToUtc(to.value, toMin(toTime.value), timezone.value)
  if (end <= start) return 'La hora final debe ser posterior a la inicial.'
  return { start, end }
}

async function check() {
  error.value = ''
  affected.value = null
  acknowledged.value = false
  const r = range()
  if (typeof r === 'string') return void (error.value = r)
  if (!clinicId.value) return
  saving.value = true
  const res = await fetchAffectedAppointments(clinicId.value, props.professionalId, r.start.toISOString(), r.end.toISOString())
  saving.value = false
  if (res.error) return void (error.value = res.error)
  affected.value = res.data ?? []
  if (!affected.value.length) await save()
}

async function save() {
  const r = range()
  if (typeof r === 'string') return void (error.value = r)
  saving.value = true
  const err = await addTimeOff({
    professional_id: props.professionalId,
    kind: kind.value,
    starts_at: r.start.toISOString(),
    ends_at: r.end.toISOString(),
    note: note.value.trim() || null
  })
  saving.value = false
  if (err) return void (error.value = err)
  const count = affected.value?.length ?? 0
  showToast(
    `${TIME_OFF_LABELS[kind.value]} registrada`,
    'success',
    count ? `${count} cita(s) afectadas: revísalas en Citas para reasignarlas o cancelarlas.` : undefined
  )
  affected.value = null
  note.value = ''
}

async function confirmDelete() {
  if (!toDelete.value) return
  const err = await removeTimeOff(toDelete.value.id)
  toDelete.value = null
  if (err) showToast('No se pudo eliminar', 'error', err)
  else showToast('Registro eliminado')
}

function fmt(t: TimeOff) {
  const s = new Date(t.starts_at)
  const e = new Date(t.ends_at)
  const allDayEntry = ymdInZone(s, timezone.value) !== '' && formatDateTime(s, timezone.value).endsWith('00:00') && formatDateTime(e, timezone.value).endsWith('00:00')
  if (allDayEntry) {
    const last = addDays(ymdInZone(new Date(e.getTime() - 1000), timezone.value), 0)
    const first = ymdInZone(s, timezone.value)
    return first === last ? first : `${first} → ${last}`
  }
  return `${formatDateTime(s, timezone.value)} → ${formatDateTime(e, timezone.value)}`
}
</script>

<template>
  <div class="timeoff">
    <div v-if="error" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error }}</span></div>

    <div class="form-row">
      <div class="form-field">
        <label for="to-kind">Tipo</label>
        <div class="select-wrapper">
          <select id="to-kind" v-model="kind"><option v-for="k in kinds" :key="k" :value="k">{{ TIME_OFF_LABELS[k] }}</option></select>
        </div>
      </div>
      <div class="form-field"><label for="to-note">Nota (opcional)</label><input id="to-note" v-model="note" maxlength="200" /></div>
    </div>
    <div class="form-row">
      <div class="form-field"><label for="to-from">Desde</label><input id="to-from" v-model="from" type="date" /></div>
      <div class="form-field"><label for="to-to">Hasta (incluido)</label><input id="to-to" v-model="to" type="date" /></div>
    </div>
    <label class="check-inline"><input v-model="allDay" type="checkbox" /> Día completo</label>
    <div v-if="!allDay" class="form-row">
      <div class="form-field"><label>Hora de inicio</label><input v-model="fromTime" type="time" step="900" /></div>
      <div class="form-field"><label>Hora de fin</label><input v-model="toTime" type="time" step="900" /></div>
    </div>

    <div v-if="affected && affected.length" class="auth-alert error" role="alert">
      <AlertCircle :size="16" />
      <span>
        <strong>{{ affected.length }} cita(s) activa(s) coinciden con este periodo:</strong>
        <ul class="outside-list">
          <li v-for="a in affected" :key="a.id">{{ formatDateTime(a.starts_at, timezone) }} · {{ a.client_name }} · {{ a.service_name }}</li>
        </ul>
        Seguirán existiendo; tendrás que reasignarlas o cancelarlas desde Citas.
        <label class="check-inline"><input v-model="acknowledged" type="checkbox" /> Lo entiendo, registrar igualmente</label>
      </span>
    </div>

    <button
      type="button"
      class="primary-button"
      :disabled="saving || (!!affected?.length && !acknowledged)"
      @click="affected?.length ? save() : check()"
    >
      <Loader2 v-if="saving" :size="15" class="spin" /> {{ affected?.length ? 'Registrar igualmente' : 'Registrar' }}
    </button>

    <h3 class="sub-heading">Registrados</h3>
    <p v-if="!list.length" class="hint">No hay registros.</p>
    <ul v-else class="plain-list">
      <li v-for="t in list" :key="t.id">
        <span><strong>{{ TIME_OFF_LABELS[t.kind] }}</strong> · {{ fmt(t) }}<small v-if="t.note"> — {{ t.note }}</small></span>
        <button type="button" class="icon-button" aria-label="Eliminar" @click="toDelete = t"><Trash2 :size="15" /></button>
      </li>
    </ul>

    <ConfirmModal
      v-if="toDelete"
      title="Eliminar registro"
      message="Las horas volverán a estar disponibles para reservar."
      confirm-label="Eliminar"
      danger
      @confirm="confirmDelete"
      @close="toDelete = null"
    />
  </div>
</template>
