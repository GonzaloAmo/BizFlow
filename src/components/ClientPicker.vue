<script setup lang="ts">
import { isValidEmail } from '../lib/email'
import { onBeforeUnmount, reactive, ref, watch } from 'vue'
import { AlertCircle, Search, UserPlus, X } from 'lucide-vue-next'
import { findSimilarClients, saveClient, searchClients } from '../composables/useClients'
import type { Client } from '../types/clinic'
import { fullName } from '../types/clinic'

const props = defineProps<{ clinicId: string; selected: Client | null; prefill?: { name: string; email: string; phone: string } | null }>()
const emit = defineEmits<{ select: [client: Client | null] }>()

const query = ref('')
const results = ref<Client[]>([])
const searching = ref(false)
const creating = ref(false)
const form = reactive({ first_name: '', last_name: '', phone: '', email: '' })
const similar = ref<Client[]>([])
const error = ref('')
const saving = ref(false)
let timer: ReturnType<typeof setTimeout> | undefined
let token = 0

watch(query, (value) => {
  clearTimeout(timer)
  if (value.trim().length < 2) {
    results.value = []
    return
  }
  timer = setTimeout(async () => {
    const current = ++token
    searching.value = true
    const { data } = await searchClients(props.clinicId, value, 8)
    if (current !== token) return
    searching.value = false
    results.value = data ?? []
  }, 250)
})

function startCreate() {
  creating.value = true
  error.value = ''
  const parts = (query.value || props.prefill?.name || '').trim().split(/\s+/)
  form.first_name = parts[0] ?? ''
  form.last_name = parts.slice(1).join(' ')
  form.phone = props.prefill?.phone ?? ''
  form.email = props.prefill?.email ?? ''
  void refreshSimilar()
}

if (props.prefill && !props.selected) startCreate()

async function refreshSimilar() {
  similar.value = await findSimilarClients(props.clinicId, {
    first: form.first_name,
    last: form.last_name,
    phone: form.phone,
    email: form.email
  })
}

let simTimer: ReturnType<typeof setTimeout> | undefined
watch(form, () => {
  clearTimeout(simTimer)
  simTimer = setTimeout(refreshSimilar, 350)
})

function pick(client: Client) {
  emit('select', client)
  query.value = ''
  results.value = []
  creating.value = false
}

async function create() {
  error.value = ''
  if (!form.first_name.trim()) return void (error.value = 'Indica el nombre del cliente.')
  if (!form.phone.trim() && !form.email.trim()) return void (error.value = 'Indica al menos un teléfono o un correo electrónico.')
  if (form.email.trim() && !isValidEmail(form.email.trim().toLowerCase())) return void (error.value = 'El correo no es válido (una sola dirección, sin espacios, comas ni punto y coma).')
  saving.value = true
  const res = await saveClient(props.clinicId, {
    first_name: form.first_name.trim(),
    last_name: form.last_name.trim(),
    phone: form.phone.trim() || null,
    email: form.email.trim().toLowerCase() || null,
    notes: null
  })
  saving.value = false
  if (res.error || !res.data) {
    error.value = res.error ?? 'No se ha podido crear el cliente.'
    return
  }
  pick(res.data)
}

onBeforeUnmount(() => {
  clearTimeout(timer)
  clearTimeout(simTimer)
})
</script>

<template>
  <div class="client-picker">
    <div v-if="selected" class="client-chip">
      <div>
        <strong>{{ fullName(selected) }}</strong>
        <small>{{ [selected.phone, selected.email].filter(Boolean).join(' · ') }}</small>
      </div>
      <button type="button" class="icon-button" aria-label="Cambiar cliente" @click="emit('select', null)"><X :size="16" /></button>
    </div>

    <template v-else-if="!creating">
      <div class="search-input">
        <Search :size="16" />
        <input v-model="query" type="search" placeholder="Buscar cliente por nombre, teléfono o correo" aria-label="Buscar cliente" />
      </div>
      <ul v-if="results.length" class="picker-results">
        <li v-for="c in results" :key="c.id">
          <button type="button" @click="pick(c)">
            <strong>{{ fullName(c) }}</strong>
            <small>{{ [c.phone, c.email].filter(Boolean).join(' · ') }}</small>
          </button>
        </li>
      </ul>
      <p v-else-if="query.trim().length >= 2 && !searching" class="hint">No hay clientes con esa búsqueda.</p>
      <button type="button" class="text-button" @click="startCreate"><UserPlus :size="14" /> Crear cliente nuevo</button>
    </template>

    <div v-else class="client-create">
      <div v-if="error" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error }}</span></div>
      <div class="form-row">
        <div class="form-field"><label>Nombre *</label><input v-model="form.first_name" maxlength="80" autocomplete="off" /></div>
        <div class="form-field"><label>Apellidos</label><input v-model="form.last_name" maxlength="120" autocomplete="off" /></div>
      </div>
      <div class="form-row">
        <div class="form-field"><label>Teléfono</label><input v-model="form.phone" type="tel" maxlength="30" autocomplete="off" /></div>
        <div class="form-field"><label>Correo electrónico</label><input v-model="form.email" type="email" maxlength="160" autocomplete="off" /></div>
      </div>
      <div v-if="similar.length" class="auth-alert error" role="status">
        <AlertCircle :size="16" />
        <span>
          Puede que ya exista:
          <button v-for="c in similar" :key="c.id" type="button" class="text-button" @click="pick(c)">{{ fullName(c) }}</button>
        </span>
      </div>
      <div class="inline-actions">
        <button type="button" class="secondary-button" @click="creating = false">Cancelar</button>
        <button type="button" class="primary-button" :disabled="saving" @click="create">{{ saving ? 'Guardando…' : 'Guardar cliente' }}</button>
      </div>
    </div>
  </div>
</template>
