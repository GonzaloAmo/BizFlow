<script setup lang="ts">
import { reactive, ref } from 'vue'
import { AlertCircle, Loader2, Pencil, Plus, X } from 'lucide-vue-next'
import { useCatalog } from '../composables/useCatalog'
import { useToast } from '../composables/useToast'
import type { Service } from '../types/clinic'
import { PRICE_FORMAT } from '../types/clinic'

const { services, loading, loadError, load, saveService } = useCatalog()
const { showToast } = useToast()

const open = ref(false)
const editingId = ref<string | undefined>()
const form = reactive({ name: '', description: '', duration_minutes: 45, price: 0, active: true })
const error = ref('')
const saving = ref(false)

function openForm(s?: Service) {
  editingId.value = s?.id
  Object.assign(form, { name: s?.name ?? '', description: s?.description ?? '', duration_minutes: s?.duration_minutes ?? 45, price: s?.price ?? 0, active: s?.active ?? true })
  error.value = ''
  open.value = true
}

async function submit() {
  error.value = ''
  if (form.name.trim().length < 2) return void (error.value = 'Indica el nombre del servicio.')
  if (!Number.isInteger(form.duration_minutes) || form.duration_minutes < 5 || form.duration_minutes > 480 || form.duration_minutes % 5)
    return void (error.value = 'La duración debe ser un múltiplo de 5 minutos (entre 5 y 480).')
  if (!(form.price >= 0)) return void (error.value = 'El precio no puede ser negativo.')
  saving.value = true
  const res = await saveService(
    { name: form.name.trim(), description: form.description.trim() || null, duration_minutes: form.duration_minutes, price: Number(form.price), active: form.active },
    editingId.value
  )
  saving.value = false
  if (res.error) return void (error.value = res.error)
  open.value = false
  showToast(editingId.value ? 'Servicio actualizado' : 'Servicio creado')
}

async function toggle(s: Service) {
  const res = await saveService({ name: s.name, description: s.description, duration_minutes: s.duration_minutes, price: s.price, active: !s.active }, s.id)
  if (res.error) showToast('No se pudo cambiar el estado', 'error', res.error)
}
</script>

<template>
  <div>
    <header class="topbar">
      <div>
        <span class="breadcrumb">Principal / Servicios</span>
        <h1>Servicios</h1>
        <p>Duración y precio de cada servicio. Las citas guardan una copia de estos valores, así que cambiarlos no altera citas pasadas.</p>
      </div>
      <button type="button" class="primary-button" @click="openForm()"><Plus :size="16" /> <span>Nuevo servicio</span></button>
    </header>

    <section class="table-card">
      <div class="table-scroll">
        <table>
          <thead><tr><th>SERVICIO</th><th>DURACIÓN</th><th>PRECIO</th><th>ESTADO</th><th></th></tr></thead>
          <tbody>
            <tr v-for="s in services" :key="s.id">
              <td><div class="client-cell"><strong>{{ s.name }}</strong><small v-if="s.description">{{ s.description }}</small></div></td>
              <td>{{ s.duration_minutes }} min</td>
              <td>{{ PRICE_FORMAT.format(s.price) }}</td>
              <td><span :class="['appt-status', s.active ? 'appt-confirmed' : 'appt-cancelled']">{{ s.active ? 'Activo' : 'Inactivo' }}</span></td>
              <td class="row-actions">
                <button type="button" class="icon-button" :aria-label="`Editar ${s.name}`" @click="openForm(s)"><Pencil :size="15" /></button>
                <button type="button" class="text-button" @click="toggle(s)">{{ s.active ? 'Desactivar' : 'Activar' }}</button>
              </td>
            </tr>
            <tr v-if="loadError"><td colspan="5" class="empty-state error-state" role="alert">{{ loadError }} <button type="button" class="text-button" @click="load">Reintentar</button></td></tr>
            <tr v-else-if="loading"><td colspan="5" class="empty-state"><Loader2 :size="16" class="spin" /></td></tr>
            <tr v-else-if="!services.length"><td colspan="5" class="empty-state">Aún no hay servicios.</td></tr>
          </tbody>
        </table>
      </div>
    </section>

    <Teleport to="body">
      <div v-if="open" class="modal-backdrop" @mousedown.self="open = false">
        <div class="modal" role="dialog" aria-modal="true" aria-labelledby="svc-title">
          <header class="modal-header">
            <div><h2 id="svc-title">{{ editingId ? 'Editar servicio' : 'Nuevo servicio' }}</h2></div>
            <button type="button" class="icon-button" aria-label="Cerrar" @click="open = false"><X :size="18" /></button>
          </header>
          <form class="modal-form" novalidate @submit.prevent="submit">
            <div class="modal-body">
              <div v-if="error" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error }}</span></div>
              <div class="form-field"><label for="svc-name">Nombre *</label><input id="svc-name" v-model="form.name" maxlength="80" /></div>
              <div class="form-field"><label for="svc-desc">Descripción</label><textarea id="svc-desc" v-model="form.description" rows="2" maxlength="300"></textarea></div>
              <div class="form-row">
                <div class="form-field"><label for="svc-dur">Duración (min)</label><input id="svc-dur" v-model.number="form.duration_minutes" type="number" min="5" max="480" step="5" /></div>
                <div class="form-field"><label for="svc-price">Precio (€)</label><input id="svc-price" v-model.number="form.price" type="number" min="0" step="0.5" /></div>
              </div>
              <label class="check-inline"><input v-model="form.active" type="checkbox" /> Activo (disponible para citas y reservas)</label>
            </div>
            <footer class="modal-footer">
              <button type="button" class="secondary-button" @click="open = false">Cancelar</button>
              <button type="submit" class="primary-button" :disabled="saving"><Loader2 v-if="saving" :size="15" class="spin" /> Guardar</button>
            </footer>
          </form>
        </div>
      </div>
    </Teleport>
  </div>
</template>
