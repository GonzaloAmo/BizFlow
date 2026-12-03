<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { Loader2 } from 'lucide-vue-next'
import { useClinic } from '../composables/useClinic'
import { useCatalog } from '../composables/useCatalog'
import { supabase } from '../lib/supabase'
import { describeDbError, logDbError } from '../lib/errors'
import { WEEKDAY_NAMES, addDays, formatDayShort, startOfMonth, todayYmd } from '../lib/dates'
import { fullName } from '../types/clinic'

interface Stats {
  totals: { all: number; pending: number; confirmed: number; completed: number; cancelled: number; no_show: number; cancelled_by_client: number; cancelled_by_clinic: number }
  by_day: { day: string; total: number; active: number }[]
  by_week: { week: string; total: number; active: number }[]
  by_month: { month: string; total: number; active: number }[]
  bookings_created_by_day: { day: string; count: number }[]
  top_services: { name: string; count: number }[]
  by_hour: { hour: number; count: number }[]
  by_weekday: { weekday: number; count: number }[]
  occupancy: { professional_id: string; name: string; color: string; booked_minutes: number; available_minutes: number; percent: number | null }[]
}

const { clinicId, timezone } = useClinic()
const { activeProfessionals } = useCatalog()

const today = todayYmd(timezone.value)
const preset = ref<'30' | '90' | 'month' | 'custom'>('30')
const from = ref(addDays(today, -29))
const to = ref(today)
const professional = ref('')
const granularity = ref<'day' | 'week' | 'month'>('day')
const stats = ref<Stats | null>(null)
const loading = ref(false)
const error = ref('')
let token = 0

watch(preset, (p) => {
  if (p === '30') { from.value = addDays(today, -29); to.value = today }
  else if (p === '90') { from.value = addDays(today, -89); to.value = today }
  else if (p === 'month') { from.value = startOfMonth(today); to.value = today }
})

async function load() {
  if (!supabase || !clinicId.value) return
  if (to.value < from.value) return void (error.value = 'La fecha final no puede ser anterior a la inicial.')
  const current = ++token
  loading.value = true
  error.value = ''
  const { data, error: err } = await supabase.rpc('appointment_stats', {
    p_clinic: clinicId.value,
    p_from: from.value,
    p_to: to.value,
    p_professional: professional.value || null
  })
  if (current !== token) return
  loading.value = false
  if (err) {
    logDbError('Error al cargar estadísticas:', err)
    error.value = describeDbError(err, 'No se han podido cargar las estadísticas.')
  } else stats.value = data as Stats
}
watch([from, to, professional], load)
onMounted(load)

const series = computed(() => {
  const s = stats.value
  if (!s) return []
  if (granularity.value === 'day') return s.by_day.map((r) => ({ label: formatDayShort(r.day), total: r.total, active: r.active }))
  if (granularity.value === 'week') return s.by_week.map((r) => ({ label: `Sem. ${formatDayShort(r.week)}`, total: r.total, active: r.active }))
  return s.by_month.map((r) => ({ label: r.month, total: r.total, active: r.active }))
})
const seriesMax = computed(() => Math.max(1, ...series.value.map((r) => r.total)))

const hours = computed(() => {
  const s = stats.value?.by_hour ?? []
  return s.map((h) => ({ label: `${String(h.hour).padStart(2, '0')}:00`, count: h.count }))
})
const hoursMax = computed(() => Math.max(1, ...hours.value.map((h) => h.count)))
const weekdays = computed(() =>
  WEEKDAY_NAMES.map((name, i) => ({ label: name.slice(0, 3), count: stats.value?.by_weekday.find((w) => w.weekday === i + 1)?.count ?? 0 }))
)
const weekdaysMax = computed(() => Math.max(1, ...weekdays.value.map((w) => w.count)))
const servicesMax = computed(() => Math.max(1, ...(stats.value?.top_services ?? []).map((s) => s.count)))
const created = computed(() => stats.value?.bookings_created_by_day ?? [])
const createdMax = computed(() => Math.max(1, ...created.value.map((c) => c.count)))

const cards = computed(() => {
  const t = stats.value?.totals
  if (!t) return []
  const decided = t.completed + t.no_show
  return [
    { label: 'Citas en el periodo', value: t.all, cls: '' },
    { label: 'Pendientes de confirmación', value: t.pending, cls: 'appt-pending' },
    { label: 'Confirmadas', value: t.confirmed, cls: 'appt-confirmed' },
    { label: 'Realizadas', value: t.completed, cls: 'appt-completed' },
    { label: 'Canceladas', value: t.cancelled, cls: 'appt-cancelled', note: `${t.cancelled_by_client} por clientes · ${t.cancelled_by_clinic} por la clínica` },
    { label: 'No presentado', value: t.no_show, cls: 'appt-no_show', note: decided ? `${Math.round((t.no_show * 100) / decided)}% de las citas ya pasadas` : '' }
  ]
})
</script>

<template>
  <div>
    <header class="topbar">
      <div>
        <span class="breadcrumb">Principal / Estadísticas</span>
        <h1>Estadísticas</h1>
        <p>Datos reales de tus citas. Las fechas se interpretan en la zona horaria de la clínica.</p>
      </div>
    </header>

    <section class="cal-card">
      <div class="cal-toolbar">
        <div class="cal-controls">
          <div class="select-wrapper cal-filter">
            <select v-model="preset" aria-label="Periodo">
              <option value="30">Últimos 30 días</option>
              <option value="90">Últimos 90 días</option>
              <option value="month">Este mes</option>
              <option value="custom">Personalizado</option>
            </select>
          </div>
          <template v-if="preset === 'custom'">
            <input v-model="from" type="date" aria-label="Desde" />
            <input v-model="to" type="date" aria-label="Hasta" />
          </template>
          <div class="select-wrapper cal-filter">
            <select v-model="professional" aria-label="Profesional">
              <option value="">Todos los profesionales</option>
              <option v-for="p in activeProfessionals" :key="p.id" :value="p.id">{{ fullName(p) }}</option>
            </select>
          </div>
          <Loader2 v-if="loading" :size="16" class="spin" />
        </div>
      </div>
    </section>

    <div v-if="error" class="empty-state error-state" role="alert">{{ error }} <button type="button" class="text-button" @click="load">Reintentar</button></div>

    <template v-if="stats">
      <section class="stats-grid stats-grid-6">
        <article v-for="c in cards" :key="c.label" class="stat-card">
          <span class="stat-title">{{ c.label }}</span>
          <strong class="stat-value">{{ c.value }}</strong>
          <small v-if="c.note">{{ c.note }}</small>
        </article>
      </section>

      <section class="chart-card stat-block">
        <div class="section-heading">
          <div><h2>Citas por {{ granularity === 'day' ? 'día' : granularity === 'week' ? 'semana' : 'mes' }}</h2><p>Barra completa: todas las citas · parte oscura: sin contar las canceladas</p></div>
          <div class="segmented">
            <button v-for="g in (['day', 'week', 'month'] as const)" :key="g" type="button" :class="{ active: granularity === g }" @click="granularity = g">{{ g === 'day' ? 'Día' : g === 'week' ? 'Semana' : 'Mes' }}</button>
          </div>
        </div>
        <p v-if="!series.length" class="hint">Sin citas en este periodo.</p>
        <div v-else class="bar-chart" role="img" :aria-label="`Citas por ${granularity}`">
          <div v-for="(r, i) in series" :key="i" class="bar-col" :title="`${r.label}: ${r.active} activas de ${r.total}`">
            <div class="bar-track">
              <div class="bar bar-total" :style="{ height: (r.total / seriesMax) * 100 + '%' }">
                <div class="bar bar-active" :style="{ height: r.total ? (r.active / r.total) * 100 + '%' : 0 }"></div>
              </div>
            </div>
            <small>{{ r.label }}</small>
          </div>
        </div>
      </section>

      <div class="stats-two">
        <section class="chart-card stat-block">
          <h2>Ocupación por profesional</h2>
          <p class="hint">Minutos de cita (sin canceladas) sobre las horas de trabajo, descontando ausencias.</p>
          <p v-if="!stats.occupancy.length" class="hint">Sin profesionales.</p>
          <div v-for="o in stats.occupancy" :key="o.professional_id" class="hbar-row">
            <span class="hbar-label"><i class="pro-dot" :style="{ background: o.color }"></i>{{ o.name }}</span>
            <div class="hbar-track"><div class="hbar-fill" :style="{ width: Math.min(100, o.percent ?? 0) + '%', background: o.color }"></div></div>
            <strong>{{ o.percent === null ? 'Sin horario' : o.percent + '%' }}</strong>
          </div>
        </section>

        <section class="chart-card stat-block">
          <h2>Servicios más solicitados</h2>
          <p v-if="!stats.top_services.length" class="hint">Sin datos.</p>
          <div v-for="s in stats.top_services" :key="s.name" class="hbar-row">
            <span class="hbar-label">{{ s.name }}</span>
            <div class="hbar-track"><div class="hbar-fill" :style="{ width: (s.count / servicesMax) * 100 + '%' }"></div></div>
            <strong>{{ s.count }}</strong>
          </div>
        </section>

        <section class="chart-card stat-block">
          <h2>Horas con más citas</h2>
          <p v-if="!hours.length" class="hint">Sin datos.</p>
          <div v-for="h in hours" :key="h.label" class="hbar-row">
            <span class="hbar-label">{{ h.label }}</span>
            <div class="hbar-track"><div class="hbar-fill" :style="{ width: (h.count / hoursMax) * 100 + '%' }"></div></div>
            <strong>{{ h.count }}</strong>
          </div>
        </section>

        <section class="chart-card stat-block">
          <h2>Días de la semana</h2>
          <div v-for="w in weekdays" :key="w.label" class="hbar-row">
            <span class="hbar-label">{{ w.label }}</span>
            <div class="hbar-track"><div class="hbar-fill" :style="{ width: (w.count / weekdaysMax) * 100 + '%' }"></div></div>
            <strong>{{ w.count }}</strong>
          </div>
        </section>
      </div>

      <section class="chart-card stat-block">
        <h2>Evolución de las reservas</h2>
        <p class="hint">Citas creadas cada día (en el momento de reservar, no el día de la cita).</p>
        <p v-if="!created.length" class="hint">Sin reservas en este periodo.</p>
        <div v-else class="bar-chart">
          <div v-for="c in created" :key="c.day" class="bar-col" :title="`${c.day}: ${c.count}`">
            <div class="bar-track"><div class="bar bar-active" :style="{ height: (c.count / createdMax) * 100 + '%' }"></div></div>
            <small>{{ formatDayShort(c.day) }}</small>
          </div>
        </div>
      </section>
    </template>
  </div>
</template>
