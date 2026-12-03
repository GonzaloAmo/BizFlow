
<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import {
  Inbox,
  Users,
  CheckCircle2,
  TrendingUp,
  ArrowUpRight,
  ArrowDownRight,
  AlertTriangle
} from 'lucide-vue-next'

import StatCard from '../components/StatCard.vue'
import RequestsTable from '../components/RequestsTable.vue'
import NewRequestModal from '../components/NewRequestModal.vue'
import ToastNotification from '../components/ToastNotification.vue'

import { useClinic } from '../composables/useClinic'
import { useRoute } from '../composables/useRoute'
import { useRequests } from '../composables/useRequests'
import { useRequestStats, formatPercent } from '../composables/useRequestStats'

import type { NewRequestInput, RequestStatus, ClientRequest } from '../types/request'
import { analyzeRequest, type RequestAnalysis } from '../services/ai'
import { supabase } from '../lib/supabase'

const props = withDefaults(defineProps<{ mode?: 'overview' | 'requests' }>(), { mode: 'overview' })

const { clinicId, canManageAppointments, settings } = useClinic()
const { navigate } = useRoute()

function handleSchedule(request: ClientRequest) {
  navigate('appointments', { request: request.id })
}

const {
  requests,
  loading,
  loaded,
  loadError,
  load,
  addRequest,
  updateStatus
} = useRequests()

// Análisis de IA recuperados de Supabase (los usan la tabla y el indicador de prioridad alta)
const analyses = ref<Record<string, RequestAnalysis>>({})

// Estado de la carga inicial de análisis: evita mostrar un 0 engañoso mientras se recuperan
const analysesStatus = ref<'loading' | 'ready' | 'error'>('loading')

const {
  total,
  pending,
  contacted,
  closed,
  conversionRate,
  createdToday,
  weekly,
  share,
  openCount,
  openAnalyzed,
  highPriorityOpen
} = useRequestStats(requests, analyses)

// --- Estadísticas ---
const ready = loaded
const dash = '—'

const num = (value: number) =>
  ready.value ? String(value) : dash

const pct = (value: number) =>
  ready.value ? `${formatPercent(value)}%` : ''

// El indicador de prioridad alta necesita solicitudes y análisis cargados
const highReady = computed(() => ready.value && analysesStatus.value === 'ready')

const stats = computed(() => [
  {
    title: 'Solicitudes totales',
    value: num(total.value),
    change: !ready.value
      ? ''
      : createdToday.value > 0
        ? `+${createdToday.value} hoy`
        : 'Sin nuevas hoy',
    description: ready.value
      ? 'recibidas en total'
      : loading.value
        ? 'cargando…'
        : 'sin datos',
    icon: Inbox,
    positive: createdToday.value > 0
  },
  {
    title: 'Pendientes',
    value: num(pending.value),
    change: pct(share(pending.value)),
    description: ready.value
      ? 'del total · requieren atención'
      : '',
    icon: Users,
    positive: false
  },
  {
    title: 'Contactadas',
    value: num(contacted.value),
    change: pct(share(contacted.value)),
    description: ready.value ? 'del total' : '',
    icon: TrendingUp,
    positive: true
  },
  {
    title: 'Solicitudes cerradas',
    value: num(closed.value),
    change: pct(share(closed.value)),
    description: ready.value ? 'del total' : '',
    icon: CheckCircle2,
    positive: true
  },
  {
    // Solicitudes abiertas (Pendiente/Contactado) con prioridad Alta según los análisis guardados.
    // Las cerradas no cuentan. Hasta que no se cargan solicitudes Y análisis se muestra "—", no 0.
    title: 'Prioridad alta',
    value: highReady.value ? String(highPriorityOpen.value) : dash,
    change: !highReady.value
      ? ''
      : highPriorityOpen.value > 0
        ? 'Atención urgente'
        : 'Sin urgencias',
    description: !ready.value
      ? ''
      : analysesStatus.value === 'error'
        ? 'análisis no disponibles'
        : analysesStatus.value === 'loading'
          ? 'cargando análisis…'
          : openCount.value === 0
            ? 'sin solicitudes abiertas'
            : `${openAnalyzed.value} de ${openCount.value} abiertas analizadas`,
    icon: AlertTriangle,
    positive: highReady.value && highPriorityOpen.value === 0,
    tone: highReady.value && highPriorityOpen.value > 0 ? ('danger' as const) : undefined
  }
])

// --- Gráfico semanal ---
const chartMax = computed(() =>
  Math.max(4, Math.ceil(Math.max(...weekly.value.counts) / 4) * 4)
)

const chartLabels = computed(() =>
  [1, 0.75, 0.5, 0.25, 0].map((f) =>
    Math.round(chartMax.value * f)
  )
)

const chartPoints = computed(() =>
  weekly.value.counts.map(
    (count, i) => `${i * 100} ${190 - (count / chartMax.value) * 190}`
  )
)

const linePath = computed(() =>
  'M' + chartPoints.value.join(' L')
)

const areaPath = computed(() =>
  `${linePath.value} L600 190 L0 190 Z`
)

const trendPositive = computed(() =>
  (weekly.value.trend ?? 0) >= 0
)

const trendText = computed(() =>
  weekly.value.trend === null
    ? ''
    : `${formatPercent(Math.abs(weekly.value.trend))}%`
)

// --- Modal y confirmación ---
const showModal = ref(false)
const saving = ref(false)
const submitError = ref('')

const toast = ref<{
  id: number
  title: string
  message: string
  variant: 'success' | 'error'
} | null>(null)

const highlightId = ref<string | null>(null)

let highlightTimer: ReturnType<typeof setTimeout> | undefined

function openModal() {
  submitError.value = ''
  showModal.value = true
}

// --- Análisis de solicitudes con IA ---
const analyzingId = ref<string | null>(null)

const analysisErrors = ref<Record<string, string>>({})


async function loadAnalyses() {
  if (!supabase) {
    analysesStatus.value = 'error'
    return
  }

  try {
    if (!clinicId.value) {
      throw new Error('No hay clínica activa.')
    }

    // Recuperar los análisis (RLS limita el acceso a las solicitudes de la clínica del usuario)
    const { data, error } = await supabase
      .from('request_analyses')
      .select(`
        request_id,
        summary,
        priority,
        category,
        reason,
        suggested_reply
      `)

    if (error) {
      throw error
    }

    // Relacionar cada análisis con su solicitud
    analyses.value = Object.fromEntries(
      (data ?? []).map((item) => [
        item.request_id,
        {
          summary: item.summary,
          priority: item.priority as RequestAnalysis['priority'],
          category: item.category,
          reason: item.reason,
          suggested_reply: item.suggested_reply
        }
      ])
    )

    analysesStatus.value = 'ready'

  } catch (error) {
    analysesStatus.value = 'error'
    console.error('Error al recuperar los análisis:', error)
  }
}


async function handleAnalyze(request: ClientRequest) {
  // Evitar análisis simultáneos
  if (analyzingId.value) return

  // Comprobar que existe un mensaje
  if (!request.message?.trim()) {
    analysisErrors.value[request.id] =
      'Esta solicitud no contiene un mensaje para analizar.'
    return
  }

  analyzingId.value = request.id

  // Limpiar errores anteriores
  delete analysisErrors.value[request.id]

  try {
    // Solo se envía el id: el servidor lee la solicitud, la analiza y guarda el resultado
    const result = await analyzeRequest(request.id)

    analyses.value[request.id] = result
  } catch (error) {
    console.error('Error al analizar la solicitud:', error)

    analysisErrors.value[request.id] =
      error instanceof Error
        ? error.message
        : 'No se pudo analizar la solicitud.'
  } finally {
    analyzingId.value = null
  }
}

// --- Crear solicitud ---
async function handleSubmit(input: NewRequestInput) {
  if (saving.value) return

  saving.value = true
  submitError.value = ''

  try {
    const created = await addRequest(input)

    showModal.value = false

    toast.value = {
      id: Date.now(),
      title: 'Solicitud guardada correctamente',
      message: `${created.name} · ${created.service}`,
      variant: 'success'
    }

    highlightId.value = created.id

    clearTimeout(highlightTimer)

    highlightTimer = setTimeout(() => {
      highlightId.value = null
    }, 3500)
  } catch (error) {
    submitError.value =
      error instanceof Error
        ? error.message
        : 'No se pudo guardar la solicitud.'
  } finally {
    saving.value = false
  }
}

// --- Cambiar estado ---
async function handleStatusChange(
  id: string,
  status: RequestStatus
) {
  const result = await updateStatus(id, status)

  if (!result.ok) {
    toast.value = {
      id: Date.now(),
      title: 'No se pudo cambiar el estado',
      message: result.message,
      variant: 'error'
    }
  }
}

onMounted(() => {
  void loadAnalyses()
})

onBeforeUnmount(() => {
  clearTimeout(highlightTimer)
})
</script>

<template>
  <div class="view-fragment">
    <div>
      <header class="topbar">
        <div>
          <span class="breadcrumb">Principal / {{ props.mode === 'overview' ? 'Dashboard' : 'Solicitudes' }}</span>
          <h1>{{ props.mode === 'overview' ? 'Dashboard' : 'Solicitudes' }}</h1>
          <p>
            {{ props.mode === 'overview'
              ? 'Bienvenido de nuevo. Aquí tienes el resumen de tu negocio.'
              : 'Gestiona las solicitudes de tus clientes y conviértelas en citas.' }}
          </p>
        </div>

        <button
          type="button"
          class="primary-button"
          @click="openModal"
        >
          <span>+ Nueva solicitud</span>
        </button>
      </header>

      <section v-if="props.mode === 'overview'" class="stats-grid">
        <StatCard
          v-for="stat in stats"
          :key="stat.title"
          v-bind="stat"
        />
      </section>

      <section v-if="props.mode === 'overview'" class="middle-grid">
        <article class="chart-card">
          <div class="section-heading">
            <div>
              <h2>Actividad de solicitudes</h2>
              <p>Solicitudes recibidas durante la semana</p>
            </div>

            <button class="filter-button">
              Esta semana⌄
            </button>
          </div>

          <div class="chart-summary">
            <strong>{{ weekly.total }}</strong>

            <span
              v-if="weekly.trend !== null"
              :class="trendPositive ? 'positive' : 'negative'"
            >
              <component
                :is="trendPositive ? ArrowUpRight : ArrowDownRight"
                :size="15"
              />
              {{ trendText }}
            </span>

            <span v-else class="neutral">
              esta semana
            </span>
          </div>

          <div class="chart">
            <div class="chart-labels">
              <span
                v-for="label in chartLabels"
                :key="label"
              >
                {{ label }}
              </span>
            </div>

            <svg
              viewBox="0 0 600 190"
              preserveAspectRatio="none"
            >
              <defs>
                <linearGradient
                  id="chartFill"
                  x1="0"
                  x2="0"
                  y1="0"
                  y2="1"
                >
                  <stop
                    offset="0%"
                    stop-color="#5685f5"
                    stop-opacity=".25"
                  />
                  <stop
                    offset="100%"
                    stop-color="#5685f5"
                    stop-opacity="0"
                  />
                </linearGradient>
              </defs>

              <path
                :d="areaPath"
                fill="url(#chartFill)"
              />

              <path
                :d="linePath"
                fill="none"
                stroke="#5685f5"
                stroke-width="3"
                stroke-linecap="round"
                stroke-linejoin="round"
              />
            </svg>
          </div>

          <div class="chart-days">
            <span>Lun</span>
            <span>Mar</span>
            <span>Mié</span>
            <span>Jue</span>
            <span>Vie</span>
            <span>Sáb</span>
            <span>Dom</span>
          </div>
        </article>

        <article class="conversion-card">
          <h2>Resumen de conversión</h2>
          <p>Estado de las solicitudes</p>

          <div class="conversion-number">
            {{ ready ? formatPercent(conversionRate) + '%' : dash }}
          </div>

          <div class="progress-track">
            <div
              class="progress-fill"
              :style="{ width: (ready ? conversionRate : 0) + '%' }"
            ></div>
          </div>

          <small>
            {{ ready
              ? `${closed} de ${total} solicitudes cerradas`
              : 'Sin datos todavía'
            }}
          </small>

          <div class="conversion-detail">
            <span><i class="dot blue"></i> Cerradas</span>
            <strong>{{ ready ? closed : dash }}</strong>
          </div>

          <div class="conversion-detail">
            <span><i class="dot orange"></i> Pendientes</span>
            <strong>{{ ready ? pending : dash }}</strong>
          </div>

          <div class="conversion-detail">
            <span><i class="dot gray"></i> Contactadas</span>
            <strong>{{ ready ? contacted : dash }}</strong>
          </div>
        </article>
      </section>

      <RequestsTable
        :requests="requests"
        :highlight-id="highlightId"
        :loading="loading"
        :error="loadError"
        :analyzing-id="analyzingId"
        :analyses="analyses"
        :analysis-errors="analysisErrors"
        :can-schedule="canManageAppointments"
        :ai-disabled="settings?.ai_enabled === false"
        @schedule="handleSchedule"
        @change-status="handleStatusChange"
        @analyze="handleAnalyze"
        @retry="load"
      />
    </div>

    <NewRequestModal
      v-if="showModal"
      :saving="saving"
      :submit-error="submitError"
      @close="showModal = false"
      @submit="handleSubmit"
    />

    <Transition name="toast">
      <ToastNotification
        v-if="toast"
        :key="toast.id"
        :title="toast.title"
        :variant="toast.variant"
        :message="toast.message"
        @close="toast = null"
      />
    </Transition>
  </div>
</template>
