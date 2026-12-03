<script setup lang="ts">
import { isValidEmail } from '../lib/email'
import { computed, onBeforeUnmount, onMounted, reactive, ref, watch } from 'vue'
import { AlertCircle, CalendarPlus, Loader2, Plus, Search, X } from 'lucide-vue-next'
import { useClinic } from '../composables/useClinic'
import { useRoute } from '../composables/useRoute'
import { useToast } from '../composables/useToast'
import { anonymizeClient, deleteClient, fetchClient, findSimilarClients, saveClient, searchClients, setClientRetentionHold } from '../composables/useClients'
import ConfirmModal from '../components/ConfirmModal.vue'
import { fetchClientAppointments } from '../composables/useAppointments'
import { supabase } from '../lib/supabase'
import { formatDateTime } from '../lib/dates'
import type { Appointment, Client } from '../types/clinic'
import { PRICE_FORMAT, STATUS_LABELS, fullName } from '../types/clinic'

const { clinicId, timezone, isAdmin } = useClinic()
const { params, navigate } = useRoute()
const { showToast } = useToast()

const query = ref('')
const clients = ref<Client[]>([])
const loading = ref(false)
const error = ref('')
let timer: ReturnType<typeof setTimeout> | undefined
let token = 0

async function load() {
  if (!clinicId.value) return
  const current = ++token
  loading.value = true
  error.value = ''
  const res = await searchClients(clinicId.value, query.value, 100)
  if (current !== token) return
  loading.value = false
  if (res.error) error.value = res.error
  else clients.value = res.data ?? []
}
watch(query, () => {
  clearTimeout(timer)
  timer = setTimeout(load, 250)
})
onBeforeUnmount(() => clearTimeout(timer))

// --- Alta / edición ---
const editing = ref<Client | null>(null)
const creating = ref(false)
const form = reactive({ first_name: '', last_name: '', phone: '', email: '', notes: '' })
const formError = ref('')
const saving = ref(false)
const similar = ref<Client[]>([])

function openForm(client?: Client) {
  creating.value = !client
  editing.value = client ?? null
  Object.assign(form, {
    first_name: client?.first_name ?? '',
    last_name: client?.last_name ?? '',
    phone: client?.phone ?? '',
    email: client?.email ?? '',
    notes: client?.notes ?? ''
  })
  formError.value = ''
  similar.value = []
}

let simTimer: ReturnType<typeof setTimeout> | undefined
watch(form, () => {
  if (!creating.value || !clinicId.value) return
  clearTimeout(simTimer)
  simTimer = setTimeout(async () => {
    similar.value = await findSimilarClients(clinicId.value!, {
      first: form.first_name, last: form.last_name, phone: form.phone, email: form.email
    })
  }, 350)
})

async function submit() {
  formError.value = ''
  if (!clinicId.value) return
  if (!form.first_name.trim()) return void (formError.value = 'Indica el nombre del cliente.')
  if (!form.phone.trim() && !form.email.trim()) return void (formError.value = 'Indica al menos un teléfono o un correo electrónico.')
  if (form.email.trim() && !isValidEmail(form.email.trim().toLowerCase())) return void (formError.value = 'El correo no es válido (una sola dirección, sin espacios, comas ni punto y coma).')
  saving.value = true
  const res = await saveClient(
    clinicId.value,
    {
      first_name: form.first_name.trim(),
      last_name: form.last_name.trim(),
      phone: form.phone.trim() || null,
      email: form.email.trim().toLowerCase() || null,
      notes: form.notes.trim() || null
    },
    editing.value?.id
  )
  saving.value = false
  if (res.error || !res.data) return void (formError.value = res.error ?? 'No se ha podido guardar.')
  const wasCreating = creating.value
  creating.value = false
  editing.value = null
  showToast(wasCreating ? 'Cliente creado' : 'Cliente actualizado')
  await load()
  if (selected.value?.id === res.data.id) selected.value = res.data
}

// --- Ficha ---
const selected = ref<Client | null>(null)
const appts = ref<Appointment[]>([])
const linkedRequests = ref<{ id: string; service: string | null; created_at: string; status: string | null }[]>([])
const detailLoading = ref(false)
const detailError = ref('')

async function openDetail(client: Client) {
  selected.value = client
  detailLoading.value = true
  detailError.value = ''
  appts.value = []
  linkedRequests.value = []
  const [a, r] = await Promise.all([
    fetchClientAppointments(clinicId.value!, client.id),
    supabase
      ? supabase.from('requests').select('id, service, created_at, status').eq('client_id', client.id).order('created_at', { ascending: false })
      : Promise.resolve({ data: [], error: null })
  ])
  detailLoading.value = false
  if (a.error) detailError.value = a.error
  else appts.value = a.data ?? []
  linkedRequests.value = (r.data ?? []) as typeof linkedRequests.value
}

// --- Privacidad (M-06) ---
type PrivacyAction = 'anonymize' | 'delete' | 'hold_on' | 'hold_off'
const privacyAction = ref<PrivacyAction | null>(null)
const privacyReason = ref('')
const privacyBusy = ref(false)
const PRIVACY_TEXT: Record<PrivacyAction, { title: string; message: string; confirm: string; reason: string; danger: boolean }> = {
  anonymize: {
    title: 'Anonimizar cliente',
    message: 'Se borran de forma irreversible su nombre, teléfono, correo y notas, y los textos libres de sus citas y solicitudes. Las citas se conservan para la agenda y las estadísticas, sin datos que lo identifiquen.',
    confirm: 'Anonimizar',
    reason: 'Motivo (por ejemplo, solicitud del interesado)',
    danger: true
  },
  delete: {
    title: 'Eliminar cliente',
    message: 'El cliente no tiene citas: se elimina y se anonimizan sus solicitudes. Es irreversible.',
    confirm: 'Eliminar',
    reason: 'Motivo (opcional)',
    danger: true
  },
  hold_on: {
    title: 'Conservar los datos de este cliente',
    message: 'Mientras esté activa, no se podrá anonimizar ni eliminar (ni manual ni automáticamente). Úsalo cuando la clínica deba conservar sus datos por una obligación concreta.',
    confirm: 'Conservar',
    reason: 'Motivo (obligatorio)',
    danger: false
  },
  hold_off: {
    title: 'Quitar la conservación',
    message: 'El cliente volverá a poder anonimizarse o eliminarse.',
    confirm: 'Quitar conservación',
    reason: 'Motivo (opcional)',
    danger: false
  }
}
function askPrivacy(action: PrivacyAction) {
  privacyReason.value = ''
  privacyAction.value = action
}
async function runPrivacy() {
  const c = selected.value
  const action = privacyAction.value
  if (!c || !action) return
  privacyBusy.value = true
  const reason = privacyReason.value.trim() || null
  const res = action === 'anonymize'
    ? await anonymizeClient(c.id, reason)
    : action === 'delete'
      ? await deleteClient(c.id, reason)
      : await setClientRetentionHold(c.id, action === 'hold_on', reason)
  privacyBusy.value = false
  if (res.error) return void showToast('No se ha podido completar', 'error', res.error)
  privacyAction.value = null
  showToast(action === 'anonymize' ? 'Cliente anonimizado' : action === 'delete' ? 'Cliente eliminado' : 'Conservación actualizada')
  await load()
  if (action === 'delete') selected.value = null
  else {
    const fresh = await fetchClient(c.id)
    if (fresh.data) await openDetail(fresh.data)
  }
}

const now = () => Date.now()
const upcoming = computed(() =>
  appts.value
    .filter((a) => (a.status === 'pending' || a.status === 'confirmed') && new Date(a.starts_at).getTime() >= now())
    .sort((x, y) => x.starts_at.localeCompare(y.starts_at))
)
const past = computed(() => appts.value.filter((a) => !upcoming.value.includes(a)))
const summary = computed(() => ({
  done: appts.value.filter((a) => a.status === 'completed').length,
  cancelled: appts.value.filter((a) => a.status === 'cancelled').length,
  noShow: appts.value.filter((a) => a.status === 'no_show').length,
  services: [...new Set(appts.value.filter((a) => a.status !== 'cancelled').map((a) => a.service_name))],
  spent: appts.value.filter((a) => a.status === 'completed').reduce((s, a) => s + Number(a.service_price), 0)
}))

onMounted(async () => {
  await load()
  const id = params.value.get('client')
  if (id) {
    history.replaceState(null, '', '#/clients')
    const res = await fetchClient(id)
    if (res.data) void openDetail(res.data)
  }
})
</script>

<template>
  <div>
    <header class="topbar">
      <div>
        <span class="breadcrumb">Principal / Clientes</span>
        <h1>Clientes</h1>
        <p>Datos de contacto e historial de citas. No se guardan datos clínicos.</p>
      </div>
      <button type="button" class="primary-button" @click="openForm()"><Plus :size="16" /> <span>Nuevo cliente</span></button>
    </header>

    <section class="table-card">
      <div class="section-heading">
        <div class="search-input wide">
          <Search :size="16" />
          <input v-model="query" type="search" placeholder="Buscar por nombre, teléfono o correo" aria-label="Buscar clientes" />
        </div>
        <Loader2 v-if="loading" :size="16" class="spin" />
      </div>
      <div class="table-scroll">
        <table>
          <thead><tr><th>CLIENTE</th><th>TELÉFONO</th><th>CORREO</th><th>ALTA</th></tr></thead>
          <tbody>
            <tr v-for="c in clients" :key="c.id" class="clickable" tabindex="0" @click="openDetail(c)" @keydown.enter="openDetail(c)">
              <td><strong>{{ fullName(c) }}</strong></td>
              <td>{{ c.phone ?? '—' }}</td>
              <td>{{ c.email ?? '—' }}</td>
              <td>{{ formatDateTime(c.created_at, timezone).slice(0, 10) }}</td>
            </tr>
            <tr v-if="error"><td colspan="4" class="empty-state error-state" role="alert">{{ error }} <button type="button" class="text-button" @click="load">Reintentar</button></td></tr>
            <tr v-else-if="!clients.length && !loading"><td colspan="4" class="empty-state">{{ query ? 'No hay clientes con esa búsqueda.' : 'Todavía no hay clientes. Se crean al registrar una cita o con «Nuevo cliente».' }}</td></tr>
          </tbody>
        </table>
      </div>
    </section>

    <!-- Alta / edición -->
    <Teleport to="body">
      <div v-if="creating || editing" class="modal-backdrop" @mousedown.self="creating = false; editing = null">
        <div class="modal" role="dialog" aria-modal="true" aria-labelledby="client-form-title">
          <header class="modal-header">
            <div><h2 id="client-form-title">{{ editing ? 'Editar cliente' : 'Nuevo cliente' }}</h2><p>Solo datos de contacto y notas administrativas.</p></div>
            <button type="button" class="icon-button" aria-label="Cerrar" @click="creating = false; editing = null"><X :size="18" /></button>
          </header>
          <form class="modal-form" novalidate @submit.prevent="submit">
            <div class="modal-body">
              <div v-if="formError" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ formError }}</span></div>
              <div class="form-row">
                <div class="form-field"><label for="cf-first">Nombre *</label><input id="cf-first" v-model="form.first_name" maxlength="80" /></div>
                <div class="form-field"><label for="cf-last">Apellidos</label><input id="cf-last" v-model="form.last_name" maxlength="120" /></div>
              </div>
              <div class="form-row">
                <div class="form-field"><label for="cf-phone">Teléfono</label><input id="cf-phone" v-model="form.phone" type="tel" maxlength="30" /></div>
                <div class="form-field"><label for="cf-email">Correo electrónico</label><input id="cf-email" v-model="form.email" type="email" maxlength="160" /></div>
              </div>
              <div class="form-field">
                <label for="cf-notes">Notas administrativas</label>
                <textarea id="cf-notes" v-model="form.notes" rows="3" maxlength="1000" placeholder="Preferencias de contacto, horarios… No escribas datos clínicos."></textarea>
              </div>
              <div v-if="similar.length" class="auth-alert error" role="status">
                <AlertCircle :size="16" />
                <span>Puede que ya exista: <button v-for="c in similar" :key="c.id" type="button" class="text-button" @click="creating = false; openDetail(c)">{{ fullName(c) }}</button></span>
              </div>
            </div>
            <footer class="modal-footer">
              <button type="button" class="secondary-button" @click="creating = false; editing = null">Cancelar</button>
              <button type="submit" class="primary-button" :disabled="saving"><Loader2 v-if="saving" :size="15" class="spin" /> Guardar</button>
            </footer>
          </form>
        </div>
      </div>

      <!-- Ficha -->
      <div v-if="selected && !editing" class="modal-backdrop" @mousedown.self="selected = null">
        <div class="modal modal-wide" role="dialog" aria-modal="true" aria-labelledby="client-detail-title">
          <header class="modal-header">
            <div>
              <h2 id="client-detail-title">{{ fullName(selected) }}
                <span v-if="selected.anonymized_at" class="badge-muted" data-test="client-anonymized">Anonimizado</span>
                <span v-else-if="selected.retention_hold" class="badge-muted" data-test="client-hold">Conservación activa</span>
              </h2>
              <p>{{ [selected.phone, selected.email].filter(Boolean).join(' · ') }}</p>
            </div>
            <button type="button" class="icon-button" aria-label="Cerrar" @click="selected = null"><X :size="18" /></button>
          </header>
          <div class="modal-body">
            <div v-if="detailError" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ detailError }}</span></div>
            <p v-if="selected.notes" class="detail-notes"><small>Notas administrativas</small>{{ selected.notes }}</p>
            <p v-if="selected.retention_hold && selected.retention_hold_reason" class="hint">Conservación: {{ selected.retention_hold_reason }}</p>
            <p v-if="detailLoading" class="hint"><Loader2 :size="14" class="spin" /> Cargando historial…</p>
            <template v-else>
              <div class="mini-stats">
                <div><strong>{{ upcoming.length }}</strong><small>Próximas</small></div>
                <div><strong>{{ summary.done }}</strong><small>Realizadas</small></div>
                <div><strong>{{ summary.cancelled }}</strong><small>Canceladas</small></div>
                <div><strong>{{ summary.noShow }}</strong><small>No presentado</small></div>
              </div>
              <p v-if="summary.services.length" class="hint">Servicios: {{ summary.services.join(', ') }}</p>

              <h3 class="sub-heading">Próximas citas</h3>
              <p v-if="!upcoming.length" class="hint">No tiene citas próximas.</p>
              <ul v-else class="plain-list">
                <li v-for="a in upcoming" :key="a.id">
                  <span>{{ formatDateTime(a.starts_at, timezone) }} · {{ a.service_name }} · {{ fullName(a.professional) }}</span>
                  <span :class="['appt-status', `appt-${a.status}`]">{{ STATUS_LABELS[a.status] }}</span>
                </li>
              </ul>

              <h3 class="sub-heading">Citas anteriores</h3>
              <p v-if="!past.length" class="hint">Sin citas anteriores.</p>
              <ul v-else class="plain-list">
                <li v-for="a in past" :key="a.id">
                  <span>
                    {{ formatDateTime(a.starts_at, timezone) }} · {{ a.service_name }} · {{ fullName(a.professional) }}
                    <small v-if="a.status === 'cancelled' && a.cancel_reason"> — {{ a.cancel_reason }}</small>
                  </span>
                  <span :class="['appt-status', `appt-${a.status}`]">{{ STATUS_LABELS[a.status] }}</span>
                </li>
              </ul>
              <p v-if="summary.spent" class="hint">Importe de servicios realizados: {{ PRICE_FORMAT.format(summary.spent) }}</p>

              <template v-if="linkedRequests.length">
                <h3 class="sub-heading">Solicitudes vinculadas</h3>
                <ul class="plain-list">
                  <li v-for="r in linkedRequests" :key="r.id"><span>{{ formatDateTime(r.created_at, timezone) }} · {{ r.service ?? 'Sin servicio' }}</span><span>{{ r.status }}</span></li>
                </ul>
              </template>
            </template>
          </div>
          <footer class="modal-footer wrap">
            <template v-if="isAdmin && !selected.anonymized_at">
              <button v-if="!selected.retention_hold" type="button" class="secondary-button" data-test="privacy-hold" @click="askPrivacy('hold_on')">Conservar datos</button>
              <button v-else type="button" class="secondary-button" @click="askPrivacy('hold_off')">Quitar conservación</button>
              <button v-if="!detailLoading && !appts.length" type="button" class="secondary-button danger-text" data-test="privacy-delete" :disabled="selected.retention_hold" @click="askPrivacy('delete')">Eliminar cliente</button>
              <button v-else type="button" class="secondary-button danger-text" data-test="privacy-anonymize" :disabled="selected.retention_hold" @click="askPrivacy('anonymize')">Anonimizar</button>
            </template>
            <button v-if="!selected.anonymized_at" type="button" class="secondary-button" @click="openForm(selected)">Editar datos</button>
            <button v-if="!selected.anonymized_at" type="button" class="primary-button" @click="navigate('appointments', { client: selected.id })"><CalendarPlus :size="14" /> Nueva cita</button>
          </footer>
        </div>
      </div>
    </Teleport>

    <ConfirmModal
      v-if="privacyAction"
      v-model:reason="privacyReason"
      :title="PRIVACY_TEXT[privacyAction].title"
      :message="PRIVACY_TEXT[privacyAction].message"
      :confirm-label="PRIVACY_TEXT[privacyAction].confirm"
      :reason-label="PRIVACY_TEXT[privacyAction].reason"
      :danger="PRIVACY_TEXT[privacyAction].danger"
      :busy="privacyBusy"
      @confirm="runPrivacy"
      @close="privacyAction = null"
    />
  </div>
</template>
