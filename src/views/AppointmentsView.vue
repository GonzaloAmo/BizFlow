<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { AlertCircle, ChevronLeft, ChevronRight, Loader2, Plus } from 'lucide-vue-next'
import AppointmentFormModal from '../components/AppointmentFormModal.vue'
import AppointmentDetailModal from '../components/AppointmentDetailModal.vue'
import { useClinic } from '../composables/useClinic'
import { useCatalog } from '../composables/useCatalog'
import { useRequests } from '../composables/useRequests'
import { useRoute } from '../composables/useRoute'
import { useToast } from '../composables/useToast'
import { clientFromRequest } from '../composables/useClients'
import {
  fetchAppointment,
  fetchAppointments,
  fetchOutsideSchedule,
  type AffectedAppointment
} from '../composables/useAppointments'
import {
  WEEKDAY_SHORT,
  addDays,
  addMonths,
  formatDayLong,
  formatDayShort,
  formatMonthYear,
  formatTime,
  isoWeekdayOf,
  minutesOfDay,
  minutesToHHMM,
  monthGrid,
  startOfMonth,
  startOfWeek,
  todayYmd,
  ymdInZone,
  zonedToUtc
} from '../lib/dates'
import { complementIntervals, intersectIntervals, layoutLanes, mergeIntervals, type Interval } from '../lib/intervals'
import type { Appointment, AppointmentStatus } from '../types/clinic'
import { STATUS_LABELS, TIME_OFF_LABELS, fullName } from '../types/clinic'

type Mode = 'week' | 'day' | 'month'

const { clinicId, timezone } = useClinic()
const catalog = useCatalog()
const { requests } = useRequests()
const { params, navigate } = useRoute()
const { showToast } = useToast()

const mode = ref<Mode>('week')
const anchor = ref(todayYmd(timezone.value))
const professionalFilter = ref('')
const showCancelled = ref(false)
const appointments = ref<Appointment[]>([])
const loading = ref(false)
const loadError = ref('')
/** M-05: true si no se han podido cargar todas las citas del periodo (nunca se oculta en silencio) */
const truncated = ref(false)
let token = 0

const PX_PER_MIN = 0.9 // 54 px por hora
const SNAP = 15

// --- Rango visible ---
const days = computed<string[]>(() => {
  if (mode.value === 'day') return [anchor.value]
  if (mode.value === 'week') {
    const s = startOfWeek(anchor.value)
    return Array.from({ length: 7 }, (_, i) => addDays(s, i))
  }
  return monthGrid(anchor.value)
})

const title = computed(() => {
  if (mode.value === 'day') return formatDayLong(anchor.value)
  if (mode.value === 'month') return formatMonthYear(anchor.value)
  const d = days.value
  return `${formatDayShort(d[0])} – ${formatDayShort(d[6])}`
})

async function load() {
  if (!clinicId.value) return
  const current = ++token
  loading.value = true
  loadError.value = ''
  const first = days.value[0]
  const last = days.value[days.value.length - 1]
  const res = await fetchAppointments(
    clinicId.value,
    zonedToUtc(first, 0, timezone.value).toISOString(),
    zonedToUtc(addDays(last, 1), 0, timezone.value).toISOString(),
    professionalFilter.value || null
  )
  if (current !== token) return
  loading.value = false
  if (res.error) loadError.value = res.error
  else {
    appointments.value = res.data ?? []
    truncated.value = !!res.truncated
  }
}

watch([mode, anchor, professionalFilter, clinicId], load)

const visible = computed(() =>
  appointments.value.filter((a) => showCancelled.value || a.status !== 'cancelled')
)

// --- Profesionales en pantalla ---
const shownProfessionals = computed(() => {
  const list = catalog.activeProfessionals.value
  return professionalFilter.value ? list.filter((p) => p.id === professionalFilter.value) : list
})

// --- Horario y ausencias (sombreado) ---
function workingIntervals(ymd: string, professionalId: string | null): Interval[] {
  const wd = isoWeekdayOf(ymd)
  const hoursOf = (pid: string) =>
    (catalog.professionalHours.value[pid] ?? [])
      .filter((h) => h.weekday === wd)
      .map((h): Interval => [h.start_minute, h.end_minute])
  let working: Interval[]
  if (professionalId) working = mergeIntervals(hoursOf(professionalId))
  else working = mergeIntervals(shownProfessionals.value.flatMap((p) => hoursOf(p.id)))
  const clinicHours = catalog.clinicHours.value
  if (clinicHours.length) {
    working = intersectIntervals(
      working,
      mergeIntervals(clinicHours.filter((h) => h.weekday === wd).map((h): Interval => [h.start_minute, h.end_minute]))
    )
  }
  return working
}

interface Block { start: number; end: number; label: string; kind: 'off' | 'timeoff' }

function blocksFor(ymd: string, professionalId: string | null): Block[] {
  const blocks: Block[] = []
  const working = workingIntervals(ymd, professionalId)
  for (const [s, e] of complementIntervals(working)) blocks.push({ start: s, end: e, label: '', kind: 'off' })

  const dayStart = zonedToUtc(ymd, 0, timezone.value).getTime()
  const dayEnd = zonedToUtc(addDays(ymd, 1), 0, timezone.value).getTime()
  for (const t of catalog.timeOff.value) {
    if (t.professional_id && professionalId && t.professional_id !== professionalId) continue
    if (t.professional_id && !professionalId) continue // en la vista combinada solo cierres de clínica
    const s = new Date(t.starts_at).getTime()
    const e = new Date(t.ends_at).getTime()
    if (e <= dayStart || s >= dayEnd) continue
    const start = s <= dayStart ? 0 : minutesOfDay(new Date(s), timezone.value)
    const end = e >= dayEnd ? 1440 : minutesOfDay(new Date(e), timezone.value)
    blocks.push({ start, end, label: TIME_OFF_LABELS[t.kind], kind: 'timeoff' })
  }
  return blocks
}

// --- Rango horario de la cuadrícula ---
const gridRange = computed(() => {
  let min = 8 * 60
  let max = 20 * 60
  const consider = (s: number, e: number) => {
    min = Math.min(min, Math.floor(s / 60) * 60)
    max = Math.max(max, Math.ceil(e / 60) * 60)
  }
  for (const list of Object.values(catalog.professionalHours.value)) for (const h of list) consider(h.start_minute, h.end_minute)
  for (const a of visible.value) {
    const s = minutesOfDay(new Date(a.starts_at), timezone.value)
    const e = Math.min(1440, s + a.duration_minutes)
    consider(s, e)
  }
  return { min: Math.max(0, min), max: Math.min(1440, max) }
})
const hours = computed(() => {
  const out: number[] = []
  for (let m = gridRange.value.min; m < gridRange.value.max; m += 60) out.push(m)
  return out
})
const gridHeight = computed(() => (gridRange.value.max - gridRange.value.min) * PX_PER_MIN)

// --- Columnas ---
interface Column { key: string; ymd: string; professionalId: string | null; label: string; sub: string; color?: string }

const columns = computed<Column[]>(() => {
  if (mode.value === 'day') {
    return shownProfessionals.value.map((p) => ({
      key: p.id,
      ymd: anchor.value,
      professionalId: p.id,
      label: fullName(p),
      sub: p.specialty ?? '',
      color: p.color
    }))
  }
  return days.value.map((ymd) => ({
    key: ymd,
    ymd,
    professionalId: professionalFilter.value || null,
    label: `${WEEKDAY_SHORT[isoWeekdayOf(ymd) - 1]} ${Number(ymd.slice(8))}`,
    sub: ''
  }))
})

interface Positioned { a: Appointment; start: number; end: number; lane: number; lanes: number }

function eventsFor(col: Column): Positioned[] {
  const list = visible.value
    .filter((a) => ymdInZone(new Date(a.starts_at), timezone.value) === col.ymd)
    .filter((a) => (mode.value === 'day' ? a.professional_id === col.professionalId : true))
    .map((a) => {
      const start = minutesOfDay(new Date(a.starts_at), timezone.value)
      return { a, start, end: Math.min(1440, start + a.duration_minutes) }
    })
  return layoutLanes(list).map((e) => ({ ...e }))
}

function eventStyle(e: Positioned, color?: string) {
  const top = (e.start - gridRange.value.min) * PX_PER_MIN
  const height = Math.max(18, (e.end - e.start) * PX_PER_MIN - 2)
  const width = 100 / e.lanes
  return {
    top: `${top}px`,
    height: `${height}px`,
    left: `calc(${e.lane * width}% + 2px)`,
    width: `calc(${width}% - 4px)`,
    '--pro-color': color ?? e.a.professional?.color ?? '#527df0'
  }
}

function blockStyle(b: Block) {
  const s = Math.max(b.start, gridRange.value.min)
  const e = Math.min(b.end, gridRange.value.max)
  return { top: `${(s - gridRange.value.min) * PX_PER_MIN}px`, height: `${Math.max(0, (e - s) * PX_PER_MIN)}px` }
}

// --- Mes ---
const monthCells = computed(() =>
  days.value.map((ymd) => {
    const list = visible.value.filter((a) => ymdInZone(new Date(a.starts_at), timezone.value) === ymd)
    return { ymd, list, inMonth: ymd.slice(0, 7) === anchor.value.slice(0, 7) }
  })
)

// --- Navegación ---
function shift(dir: -1 | 1) {
  if (mode.value === 'day') anchor.value = addDays(anchor.value, dir)
  else if (mode.value === 'week') anchor.value = addDays(anchor.value, 7 * dir)
  else anchor.value = addMonths(startOfMonth(anchor.value), dir)
}
const today = () => (anchor.value = todayYmd(timezone.value))
function openDay(ymd: string) {
  anchor.value = ymd
  mode.value = 'day'
}

// --- Modales ---
const formState = ref<{ appointment?: Appointment | null; initial?: InstanceType<typeof AppointmentFormModal>['$props']['initial'] } | null>(null)
const detail = ref<Appointment | null>(null)

function openNew(initial?: NonNullable<typeof formState.value>['initial']) {
  formState.value = { initial: initial ?? null }
}

function onGridClick(ev: MouseEvent, col: Column) {
  if ((ev.target as HTMLElement).closest('.cal-event')) return
  const rect = (ev.currentTarget as HTMLElement).getBoundingClientRect()
  const minutes = gridRange.value.min + Math.floor((ev.clientY - rect.top) / PX_PER_MIN / SNAP) * SNAP
  openNew({
    startsAt: zonedToUtc(col.ymd, minutes, timezone.value).toISOString(),
    professionalId: col.professionalId ?? undefined
  })
}

async function afterSaved(message: string) {
  formState.value = null
  detail.value = null
  showToast(message)
  await Promise.all([load(), loadOutside()])
}

async function onDetailChanged() {
  const id = detail.value?.id
  await Promise.all([load(), loadOutside()])
  if (id) {
    const res = await fetchAppointment(id)
    if (res.data) detail.value = res.data
  }
}

function openClient(id: string) {
  detail.value = null
  navigate('clients', { client: id })
}

// --- Citas fuera de horario / en ausencias ---
const outside = ref<(AffectedAppointment & { reason: string })[]>([])
const showOutside = ref(false)
async function loadOutside() {
  if (!clinicId.value) return
  const res = await fetchOutsideSchedule(clinicId.value, null)
  outside.value = res.data ?? []
}

async function openById(id: string) {
  const res = await fetchAppointment(id)
  if (res.data) {
    anchor.value = ymdInZone(new Date(res.data.starts_at), timezone.value)
    detail.value = res.data
  } else if (res.error) showToast('No se pudo abrir la cita', 'error', res.error)
}

// --- Parámetros de la URL (desde solicitudes, clientes, notificaciones) ---
async function handleParams() {
  const p = params.value
  const apptId = p.get('appointment')
  const requestId = p.get('request')
  const clientId = p.get('client')
  const proId = p.get('professional')
  if (!apptId && !requestId && !clientId && !proId) return
  history.replaceState(null, '', '#/appointments')

  if (proId) {
    professionalFilter.value = proId
    mode.value = 'week'
    return
  }

  if (apptId) return void (await openById(apptId))
  if (requestId) {
    const req = requests.value.find((r) => r.id === requestId)
    const res = await clientFromRequest(requestId)
    if (res.error || !res.data) return showToast('No se pudo preparar la cita', 'error', res.error ?? undefined)
    // Las solicitudes usan nombres genéricos («Fisioterapia»): se busca el servicio cuyo nombre coincide o empieza igual
    const wantedName = (req?.service ?? '').toLowerCase()
    const wanted = wantedName
      ? catalog.activeServices.value.find((s) => s.name.toLowerCase() === wantedName) ??
        catalog.activeServices.value.find((s) => s.name.toLowerCase().startsWith(wantedName))
      : undefined
    openNew({ clientId: res.data, requestId, serviceId: wanted?.id, prefill: undefined })
    return
  }
  if (clientId) openNew({ clientId })
}

// Actualización suave al volver a la pestaña
function onVisible() {
  if (document.visibilityState === 'visible') void load()
}

onMounted(async () => {
  document.addEventListener('visibilitychange', onVisible)
  await Promise.all([load(), loadOutside()])
  await handleParams()
})
onBeforeUnmount(() => document.removeEventListener('visibilitychange', onVisible))
watch(params, () => void handleParams())

const STATUSES: AppointmentStatus[] = ['pending', 'confirmed', 'completed', 'cancelled', 'no_show']
const nowLine = computed(() => {
  const minutes = minutesOfDay(new Date(), timezone.value)
  return minutes >= gridRange.value.min && minutes <= gridRange.value.max
    ? { top: `${(minutes - gridRange.value.min) * PX_PER_MIN}px` }
    : null
})
const todayKey = computed(() => todayYmd(timezone.value))
</script>

<template>
  <div>
    <header class="topbar">
      <div>
        <span class="breadcrumb">Principal / Citas</span>
        <h1>Citas</h1>
        <p>Agenda de la clínica por semana, día o mes.</p>
      </div>
      <button type="button" class="primary-button" @click="openNew()"><Plus :size="16" /> <span>Nueva cita</span></button>
    </header>

    <div v-if="outside.length" class="auth-alert error cal-notice" role="status">
      <AlertCircle :size="16" />
      <span>
        <strong>{{ outside.length }}</strong> {{ outside.length === 1 ? 'cita queda' : 'citas quedan' }} fuera de horario o en una ausencia.
        <button type="button" class="text-button" @click="showOutside = !showOutside">{{ showOutside ? 'Ocultar' : 'Ver cuáles' }}</button>
        <ul v-if="showOutside" class="outside-list">
          <li v-for="o in outside" :key="o.id">
            <button type="button" class="text-button" @click="openById(o.id)">
              {{ formatDayShort(ymdInZone(new Date(o.starts_at), timezone)) }} {{ formatTime(o.starts_at, timezone) }} · {{ o.client_name }} · {{ o.service_name }}
            </button>
            <small>{{ o.reason }}</small>
          </li>
        </ul>
      </span>
    </div>

    <section class="cal-card">
      <div class="cal-toolbar">
        <div class="cal-nav">
          <button type="button" class="icon-button" aria-label="Anterior" @click="shift(-1)"><ChevronLeft :size="18" /></button>
          <button type="button" class="secondary-button" @click="today">Hoy</button>
          <button type="button" class="icon-button" aria-label="Siguiente" @click="shift(1)"><ChevronRight :size="18" /></button>
          <h2 class="cal-title">{{ title }}</h2>
          <Loader2 v-if="loading" :size="16" class="spin" />
        </div>
        <div class="cal-controls">
          <div class="segmented" role="tablist" aria-label="Vista">
            <button v-for="m in (['week', 'day', 'month'] as Mode[])" :key="m" type="button" role="tab" :aria-selected="mode === m" :class="{ active: mode === m }" @click="mode = m">
              {{ m === 'week' ? 'Semana' : m === 'day' ? 'Día' : 'Mes' }}
            </button>
          </div>
          <div class="select-wrapper cal-filter">
            <select v-model="professionalFilter" aria-label="Filtrar por profesional">
              <option value="">Todos los profesionales</option>
              <option v-for="p in catalog.activeProfessionals.value" :key="p.id" :value="p.id">{{ fullName(p) }}</option>
            </select>
          </div>
          <label class="check-inline"><input v-model="showCancelled" type="checkbox" /> Mostrar canceladas</label>
        </div>
      </div>

      <ul class="cal-legend" aria-label="Leyenda de estados">
        <li v-for="s in STATUSES" :key="s"><i :class="['legend-dot', `appt-${s}`]"></i>{{ STATUS_LABELS[s] }}</li>
      </ul>

      <div v-if="truncated && !loadError" class="auth-alert error" role="alert" data-test="calendar-truncated">
        No se han podido cargar todas las citas de este periodo. Usa una vista más corta o filtra por profesional.
      </div>
      <div v-if="loadError" class="empty-state error-state" role="alert">
        {{ loadError }} <button type="button" class="text-button" @click="load">Reintentar</button>
      </div>

      <!-- Mes -->
      <div v-if="mode === 'month'" class="month-grid">
        <div v-for="d in WEEKDAY_SHORT" :key="d" class="month-head">{{ d }}</div>
        <button
          v-for="cell in monthCells"
          :key="cell.ymd"
          type="button"
          :class="['month-cell', { muted: !cell.inMonth, today: cell.ymd === todayKey }]"
          @click="openDay(cell.ymd)"
        >
          <span class="month-day">{{ Number(cell.ymd.slice(8)) }}</span>
          <span v-for="a in cell.list.slice(0, 3)" :key="a.id" :class="['month-chip', `appt-${a.status}`]" :style="{ '--pro-color': a.professional?.color }">
            {{ formatTime(a.starts_at, timezone) }} {{ a.client?.first_name }}
          </span>
          <span v-if="cell.list.length > 3" class="month-more">+{{ cell.list.length - 3 }} más</span>
        </button>
      </div>

      <!-- Semana / día -->
      <div v-else class="cal-scroll">
        <div class="cal-grid" :style="{ '--cols': columns.length }">
          <div class="cal-corner"></div>
          <div v-for="col in columns" :key="col.key" :class="['cal-col-head', { today: col.ymd === todayKey && mode === 'week' }]">
            <span v-if="col.color" class="pro-dot" :style="{ background: col.color }"></span>
            <button v-if="mode === 'week'" type="button" class="text-button" @click="openDay(col.ymd)">{{ col.label }}</button>
            <strong v-else>{{ col.label }}</strong>
            <small v-if="col.sub">{{ col.sub }}</small>
          </div>

          <div class="cal-hours" :style="{ height: gridHeight + 'px' }">
            <span v-for="h in hours" :key="h" :style="{ top: (h - gridRange.min) * PX_PER_MIN + 'px' }">{{ minutesToHHMM(h) }}</span>
          </div>

          <div
            v-for="col in columns"
            :key="col.key + '-body'"
            class="cal-col"
            :style="{ height: gridHeight + 'px' }"
            @click="onGridClick($event, col)"
          >
            <i v-for="h in hours" :key="h" class="cal-line" :style="{ top: (h - gridRange.min) * PX_PER_MIN + 'px' }"></i>
            <div
              v-for="(b, i) in blocksFor(col.ymd, col.professionalId)"
              :key="'b' + i"
              :class="['cal-block', b.kind]"
              :style="blockStyle(b)"
              :title="b.label || 'Fuera de horario'"
            >
              <span v-if="b.label">{{ b.label }}</span>
            </div>
            <i v-if="nowLine && col.ymd === todayKey" class="cal-now" :style="nowLine"></i>
            <button
              v-for="e in eventsFor(col)"
              :key="e.a.id"
              type="button"
              :class="['cal-event', `appt-${e.a.status}`]"
              :style="eventStyle(e, col.color)"
              :title="`${fullName(e.a.client)} · ${e.a.service_name} · ${STATUS_LABELS[e.a.status]}`"
              @click.stop="detail = e.a"
            >
              <strong>{{ formatTime(e.a.starts_at, timezone) }} {{ fullName(e.a.client) }}</strong>
              <span>{{ e.a.service_name }}<template v-if="mode !== 'day'"> · {{ e.a.professional?.first_name }}</template></span>
            </button>
          </div>
        </div>
        <p v-if="mode === 'day' && !columns.length" class="empty-state">No hay profesionales activos. Crea uno en «Profesionales».</p>
      </div>
    </section>

    <AppointmentFormModal
      v-if="formState"
      :appointment="formState.appointment ?? null"
      :initial="formState.initial ?? null"
      @close="formState = null"
      @saved="afterSaved(formState?.appointment ? 'Cita modificada' : 'Cita creada')"
    />
    <AppointmentDetailModal
      v-if="detail && !formState"
      :appointment="detail"
      @close="detail = null"
      @changed="onDetailChanged"
      @edit="(a) => (formState = { appointment: a })"
      @open-client="openClient"
    />
  </div>
</template>
