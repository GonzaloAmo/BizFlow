
<script setup lang="ts">
import { computed, ref } from 'vue'
import StatusSelect from './StatusSelect.vue'
import type { ClientRequest, RequestStatus } from '../types/request'

const VISIBLE_ROWS = 6

const props = defineProps<{
  requests: ClientRequest[]
  /** Solicitud recién creada, se resalta unos segundos */
  highlightId?: string | null
  /** Cargando la lista desde Supabase */
  loading?: boolean
  /** Mensaje de error si falló la carga */
  error?: string | null
}>()

const emit = defineEmits<{
  'change-status': [id: string, status: RequestStatus]
  retry: []
}>()

const showAll = ref(false)

const visibleRequests = computed(() =>
  showAll.value ? props.requests : props.requests.slice(0, VISIBLE_ROWS)
)

function formatDate(iso: string): string {
  const date = new Date(iso)
  const day = date.toLocaleDateString('es-ES', { day: 'numeric', month: 'short' })
  const time = date.toLocaleTimeString('es-ES', { hour: '2-digit', minute: '2-digit' })
  return `${day}, ${time}`
}
</script>

<template>
  <section class="table-card">
    <div class="section-heading">
      <div>
        <h2>Últimas solicitudes</h2>
        <p>Consulta las solicitudes recibidas recientemente</p>
      </div>
      <button
        v-if="requests.length > VISIBLE_ROWS"
        type="button"
        class="text-button"
        @click="showAll = !showAll"
      >
        {{ showAll ? 'Ver menos' : 'Ver todas' }}
      </button>
    </div>

    <div class="table-scroll">
      <table>
        <thead>
          <tr>
            <th>CLIENTE</th>
            <th>SERVICIO</th>
            <th>FECHA</th>
            <th>ESTADO</th>
          </tr>
        </thead>

        <tbody>
          <tr
            v-for="request in visibleRequests"
            :key="request.id"
            :class="{ 'row-new': request.id === highlightId }"
          >
            <td>
              <div class="client-cell">
                <strong>{{ request.name }}</strong>
                <small>{{ request.email }}</small>
              </div>
            </td>
            <td>{{ request.service }}</td>
            <td>{{ formatDate(request.createdAt) }}</td>
            <td>
              <StatusSelect
                :model-value="request.status"
                :label="request.name"
                @update:model-value="emit('change-status', request.id, $event)"
              />
            </td>
          </tr>

          <tr v-if="loading">
            <td colspan="4" class="empty-state" role="status">Cargando solicitudes…</td>
          </tr>

          <tr v-else-if="error">
            <td colspan="4" class="empty-state error-state" role="alert">
              {{ error }}
              <button type="button" class="text-button" @click="emit('retry')">Reintentar</button>
            </td>
          </tr>

          <tr v-else-if="requests.length === 0">
            <td colspan="4" class="empty-state">
              Todavía no hay solicitudes. Pulsa «Nueva solicitud» para crear la primera.
            </td>
          </tr>
        </tbody>
      </table>
    </div>
  </section>
</template>
