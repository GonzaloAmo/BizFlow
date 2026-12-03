
<script setup lang="ts">
import { computed, ref, onBeforeUnmount } from 'vue'
import {
  Sparkles,
  CalendarPlus,
  Copy,
  Check,
  ChevronDown,
  ChevronUp
} from 'lucide-vue-next'

import StatusSelect from './StatusSelect.vue'
import type { ClientRequest, RequestStatus } from '../types/request'
import type { RequestAnalysis } from '../services/ai'

const VISIBLE_ROWS = 6

const props = defineProps<{
  requests: ClientRequest[]
  highlightId?: string | null
  loading?: boolean
  error?: string | null
  analyzingId?: string | null
  analyses?: Record<string, RequestAnalysis>
  analysisErrors?: Record<string, string>
  /** Muestra el botón «Crear cita» (solo con clínica activa y rol con permiso) */
  canSchedule?: boolean
  /** M-08: la clínica ha desactivado el análisis con IA */
  aiDisabled?: boolean
}>()

const emit = defineEmits<{
  'change-status': [id: string, status: RequestStatus]
  analyze: [request: ClientRequest]
  schedule: [request: ClientRequest]
  retry: []
}>()

const showAll = ref(false)
const expandedId = ref<string | null>(null)
const priorityFilter = ref<'Todas' | 'Alta' | 'Media' | 'Baja'>('Todas')
const copiedId = ref<string | null>(null)

let copyTimer: ReturnType<typeof setTimeout> | undefined

/** Normaliza la prioridad ("Alta", "alta", " Alta ") para compararla sin distinguir mayúsculas ni espacios. */
function normalizePriority(priority: string | undefined): string {
  return priority?.trim().toLowerCase() ?? ''
}

const filteredRequests = computed(() => {
  if (priorityFilter.value === 'Todas') {
    return props.requests
  }

  return props.requests.filter(
    request =>
      normalizePriority(props.analyses?.[request.id]?.priority) ===
      normalizePriority(priorityFilter.value)
  )
})

const visibleRequests = computed(() =>
  showAll.value
    ? filteredRequests.value
    : filteredRequests.value.slice(0, VISIBLE_ROWS)
)

function formatDate(iso: string): string {
  const date = new Date(iso)
  const day = date.toLocaleDateString('es-ES', {
    day: 'numeric',
    month: 'short'
  })
  const time = date.toLocaleTimeString('es-ES', {
    hour: '2-digit',
    minute: '2-digit'
  })

  return `${day}, ${time}`
}

function toggleAnalysis(id: string) {
  expandedId.value = expandedId.value === id ? null : id
}

function priorityClass(priority: string): string {
  return `priority-${normalizePriority(priority)}`
}

async function copyReply(id: string, reply: string) {
  try {
    await navigator.clipboard.writeText(reply)

    copiedId.value = id
    clearTimeout(copyTimer)

    copyTimer = setTimeout(() => {
      copiedId.value = null
    }, 2000)
  } catch (error) {
    console.error('No se pudo copiar la respuesta:', error)
  }
}

onBeforeUnmount(() => {
  clearTimeout(copyTimer)
})
</script>

<template>
  <section class="table-card">
    <div class="section-heading">
      <div>
        <h2>Últimas solicitudes</h2>
        <p>Consulta y analiza las solicitudes recibidas recientemente</p>
      </div>

      <div class="table-actions">
        <select
          v-model="priorityFilter"
          class="priority-filter"
          aria-label="Filtrar solicitudes por prioridad"
        >
          <option value="Todas">Todas las prioridades</option>
          <option value="Alta">Prioridad alta</option>
          <option value="Media">Prioridad media</option>
          <option value="Baja">Prioridad baja</option>
        </select>

        <button
          v-if="filteredRequests.length > VISIBLE_ROWS"
          type="button"
          class="text-button"
          @click="showAll = !showAll"
        >
          {{ showAll ? 'Ver menos' : 'Ver todas' }}
        </button>
    </div>
    </div>

    <div class="table-scroll">
      <table>
        <thead>
          <tr>
            <th>CLIENTE</th>
            <th>SERVICIO</th>
            <th>FECHA</th>
            <th>PRIORIDAD</th>
            <th>ESTADO</th>
            <th>ANÁLISIS IA</th>
            <th v-if="canSchedule">CITA</th>
          </tr>
        </thead>

        <tbody>
          <template
            v-for="request in visibleRequests"
            :key="request.id"
          >
            <tr :class="{ 'row-new': request.id === highlightId }">
              <td>
                <div class="client-cell">
                  <strong>{{ request.name }}</strong>
                  <small>{{ request.email }}</small>
                </div>
              </td>

              <td>{{ request.service }}</td>

                <td>{{ formatDate(request.createdAt) }}</td>

                <td>
                  <span
                    v-if="analyses?.[request.id]"
                    :class="[
                      'priority-badge',
                      priorityClass(analyses[request.id].priority)
                    ]"
                  >
                    {{ analyses[request.id].priority }}
                  </span>

                  <span v-else class="priority-empty">—</span>
                </td>

                <td>
                  <StatusSelect
                  :model-value="request.status"
                  :label="request.name"
                  @update:model-value="emit('change-status', request.id, $event)"
                />
              </td>

              <td>
                <button
                  v-if="!analyses?.[request.id]"
                  type="button"
                  class="ai-button"
                  :disabled="aiDisabled || analyzingId === request.id || !request.message?.trim()"
                  :data-test="aiDisabled ? 'ai-disabled' : undefined"
                  :title="aiDisabled
                    ? 'El análisis con IA está desactivado en la configuración de la clínica'
                    : !request.message?.trim()
                      ? 'Esta solicitud no tiene mensaje'
                      : 'Analizar solicitud con IA'"
                  @click="emit('analyze', request)"
                >
                  <Sparkles :size="15" />
                  {{ analyzingId === request.id ? 'Analizando...' : 'Analizar con IA' }}
                </button>

                <button
                  v-else
                  type="button"
                  class="ai-button ai-button-done"
                  @click="toggleAnalysis(request.id)"
                >
                  <Sparkles :size="15" />
                  {{ expandedId === request.id ? 'Ocultar análisis' : 'Ver análisis' }}
                  <component
                    :is="expandedId === request.id ? ChevronUp : ChevronDown"
                    :size="14"
                  />
                </button>

                <p
                  v-if="analysisErrors?.[request.id]"
                  class="analysis-error"
                  role="alert"
                >
                  {{ analysisErrors[request.id] }}
                </p>
              </td>

              <td v-if="canSchedule">
                <button
                  type="button"
                  class="ai-button"
                  title="Crear una cita para este cliente"
                  @click="emit('schedule', request)"
                >
                  <CalendarPlus :size="15" />
                  Crear cita
                </button>
              </td>
            </tr>

            <tr
              v-if="analyses?.[request.id] && expandedId === request.id"
              class="analysis-row"
            >
              <td colspan="7">
                <div class="analysis-panel">
                  <div class="analysis-heading">
                    <Sparkles :size="18" />
                    <strong>Análisis inteligente de la solicitud</strong>
                  </div>

                  <div class="analysis-grid">
                    <div class="analysis-item">
                      <span class="analysis-label">RESUMEN</span>
                      <p>{{ analyses[request.id].summary }}</p>
                    </div>

                    <div class="analysis-item">
                      <span class="analysis-label">PRIORIDAD</span>
                      <span
                        :class="[
                          'priority-badge',
                          priorityClass(analyses[request.id].priority)
                        ]"
                      >
                        {{ analyses[request.id].priority }}
                      </span>
                    </div>

                    <div class="analysis-item">
                      <span class="analysis-label">CATEGORÍA</span>
                      <p>{{ analyses[request.id].category }}</p>
                    </div>

                    <div class="analysis-item">
                      <span class="analysis-label">MOTIVO DE LA PRIORIDAD</span>
                      <p>{{ analyses[request.id].reason }}</p>
                    </div>

                    <div class="analysis-item reply-item">
                      <div class="reply-heading">
                        <span class="analysis-label">RESPUESTA SUGERIDA</span>

                        <button
                          type="button"
                          class="copy-button"
                          @click="copyReply(
                            request.id,
                            analyses[request.id].suggested_reply
                          )"
                        >
                          <component
                            :is="copiedId === request.id ? Check : Copy"
                            :size="14"
                          />
                          {{ copiedId === request.id ? 'Copiado' : 'Copiar respuesta' }}
                        </button>
                      </div>

                      <p>{{ analyses[request.id].suggested_reply }}</p>
                    </div>
                  </div>

                  <small class="analysis-disclaimer">
                    Análisis generado por IA. Revisa la información antes de utilizarla.
                  </small>
                </div>
              </td>
            </tr>
          </template>

          <tr v-if="loading">
            <td colspan="7" class="empty-state" role="status">
              Cargando solicitudes…
            </td>
          </tr>

          <tr v-else-if="error">
            <td colspan="7" class="empty-state error-state" role="alert">
              {{ error }}
              <button
                type="button"
                class="text-button"
                @click="emit('retry')"
              >
                Reintentar
              </button>
            </td>
          </tr>
          <tr v-else-if="requests.length === 0">
            <td colspan="7" class="empty-state">
              Todavía no hay solicitudes. Pulsa «Nueva solicitud» para crear la primera.
            </td>
          </tr>
          <tr v-else-if="filteredRequests.length === 0">
            <td colspan="7" class="empty-state">
              No hay solicitudes con esta prioridad.
            </td>
          </tr>
        </tbody>
      </table>
    </div>
  </section>
</template>
