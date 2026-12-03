<script setup lang="ts">
import { isValidEmail } from '../lib/email'
import { computed, reactive, ref } from 'vue'
import { AlertCircle, CalendarDays, Loader2, Pencil, Plus, X } from 'lucide-vue-next'
import WorkingHoursEditor from '../components/WorkingHoursEditor.vue'
import TimeOffManager from '../components/TimeOffManager.vue'
import { useCatalog } from '../composables/useCatalog'
import { useRoute } from '../composables/useRoute'
import { useToast } from '../composables/useToast'
import type { Professional, WorkingHour } from '../types/clinic'
import { fullName } from '../types/clinic'

const catalog = useCatalog()
const { navigate } = useRoute()
const { showToast } = useToast()

const COLORS = ['#527df0', '#20a58a', '#d58a32', '#c05fb0', '#d9534f', '#6a5acd', '#2e9bb5', '#8a9a2b']

type Tab = 'data' | 'services' | 'hours' | 'timeoff'
const open = ref(false)
const tab = ref<Tab>('data')
const currentId = ref<string | undefined>()
const form = reactive({ first_name: '', last_name: '', email: '', phone: '', specialty: '', color: COLORS[0], active: true })
const selectedServices = ref<string[]>([])
const error = ref('')
const saving = ref(false)
const hoursError = ref('')

const current = computed(() => catalog.professionalById(currentId.value))

function openForm(p?: Professional, initialTab: Tab = 'data') {
  currentId.value = p?.id
  Object.assign(form, {
    first_name: p?.first_name ?? '',
    last_name: p?.last_name ?? '',
    email: p?.email ?? '',
    phone: p?.phone ?? '',
    specialty: p?.specialty ?? '',
    color: p?.color ?? COLORS[catalog.professionals.value.length % COLORS.length],
    active: p?.active ?? true
  })
  selectedServices.value = p ? [...(catalog.serviceLinks.value[p.id] ?? [])] : []
  error.value = ''
  hoursError.value = ''
  tab.value = initialTab
  open.value = true
}

async function saveData() {
  error.value = ''
  if (!form.first_name.trim()) return void (error.value = 'Indica el nombre del profesional.')
  if (form.email.trim() && !isValidEmail(form.email.trim())) return void (error.value = 'El correo no es válido.')
  saving.value = true
  const res = await catalog.saveProfessional(
    {
      first_name: form.first_name.trim(),
      last_name: form.last_name.trim(),
      email: form.email.trim() || null,
      phone: form.phone.trim() || null,
      specialty: form.specialty.trim() || null,
      color: form.color,
      active: form.active
    },
    currentId.value
  )
  if (res.error || !res.professional) {
    saving.value = false
    return void (error.value = res.error ?? 'No se ha podido guardar.')
  }
  const wasNew = !currentId.value
  currentId.value = res.professional.id
  const svcErr = await catalog.setProfessionalServices(res.professional.id, selectedServices.value)
  saving.value = false
  if (svcErr) return void (error.value = svcErr)
  showToast(wasNew ? 'Profesional creado' : 'Profesional actualizado', 'success', wasNew ? 'Ahora define su horario semanal.' : undefined)
  if (wasNew) tab.value = 'hours'
}

async function saveHours(hours: WorkingHour[]) {
  if (!currentId.value) return
  hoursError.value = ''
  saving.value = true
  const err = await catalog.saveHours(currentId.value, hours)
  saving.value = false
  if (err) hoursError.value = err
  else showToast('Horario guardado')
}

const hoursOf = computed(() => (currentId.value ? catalog.professionalHours.value[currentId.value] ?? [] : []))

const TABS: { id: Tab; label: string }[] = [
  { id: 'data', label: 'Datos y servicios' },
  { id: 'hours', label: 'Horario' },
  { id: 'timeoff', label: 'Ausencias' }
]
</script>

<template>
  <div>
    <header class="topbar">
      <div>
        <span class="breadcrumb">Principal / Profesionales</span>
        <h1>Profesionales</h1>
        <p>Cada profesional tiene su agenda, servicios, horario y ausencias.</p>
      </div>
      <button type="button" class="primary-button" @click="openForm()"><Plus :size="16" /> <span>Nuevo profesional</span></button>
    </header>

    <section class="table-card">
      <div class="table-scroll">
        <table>
          <thead><tr><th>PROFESIONAL</th><th>ESPECIALIDAD</th><th>SERVICIOS</th><th>ESTADO</th><th></th></tr></thead>
          <tbody>
            <tr v-for="p in catalog.professionals.value" :key="p.id">
              <td><div class="pro-cell"><span class="pro-dot" :style="{ background: p.color }"></span><div class="client-cell"><strong>{{ fullName(p) }}</strong><small>{{ p.email ?? p.phone ?? '' }}</small></div></div></td>
              <td>{{ p.specialty ?? '—' }}</td>
              <td>{{ (catalog.serviceLinks.value[p.id] ?? []).length }}</td>
              <td><span :class="['appt-status', p.active ? 'appt-confirmed' : 'appt-cancelled']">{{ p.active ? 'Activo' : 'Inactivo' }}</span></td>
              <td class="row-actions">
                <button type="button" class="icon-button" :aria-label="`Ver agenda de ${fullName(p)}`" title="Ver agenda" @click="navigate('appointments', { professional: p.id })"><CalendarDays :size="15" /></button>
                <button type="button" class="icon-button" :aria-label="`Editar ${fullName(p)}`" @click="openForm(p)"><Pencil :size="15" /></button>
              </td>
            </tr>
            <tr v-if="catalog.loadError.value"><td colspan="5" class="empty-state error-state" role="alert">{{ catalog.loadError.value }} <button type="button" class="text-button" @click="catalog.load()">Reintentar</button></td></tr>
            <tr v-else-if="catalog.loading.value"><td colspan="5" class="empty-state"><Loader2 :size="16" class="spin" /></td></tr>
            <tr v-else-if="!catalog.professionals.value.length"><td colspan="5" class="empty-state">Crea tu primer profesional para empezar a dar citas.</td></tr>
          </tbody>
        </table>
      </div>
    </section>

    <Teleport to="body">
      <div v-if="open" class="modal-backdrop" @mousedown.self="open = false">
        <div class="modal modal-wide" role="dialog" aria-modal="true" aria-labelledby="pro-title">
          <header class="modal-header">
            <div><h2 id="pro-title">{{ currentId ? fullName(current) : 'Nuevo profesional' }}</h2></div>
            <button type="button" class="icon-button" aria-label="Cerrar" @click="open = false"><X :size="18" /></button>
          </header>

          <div class="tabs" role="tablist">
            <button v-for="t in TABS" :key="t.id" type="button" role="tab" :aria-selected="tab === t.id" :class="{ active: tab === t.id }" :disabled="t.id !== 'data' && !currentId" @click="tab = t.id">{{ t.label }}</button>
          </div>

          <div class="modal-body">
            <template v-if="tab === 'data'">
              <div v-if="error" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error }}</span></div>
              <div class="form-row">
                <div class="form-field"><label for="pf-first">Nombre *</label><input id="pf-first" v-model="form.first_name" maxlength="80" /></div>
                <div class="form-field"><label for="pf-last">Apellidos</label><input id="pf-last" v-model="form.last_name" maxlength="120" /></div>
              </div>
              <div class="form-row">
                <div class="form-field"><label for="pf-email">Correo</label><input id="pf-email" v-model="form.email" type="email" maxlength="160" /></div>
                <div class="form-field"><label for="pf-phone">Teléfono</label><input id="pf-phone" v-model="form.phone" type="tel" maxlength="30" /></div>
              </div>
              <div class="form-field"><label for="pf-spec">Especialidad</label><input id="pf-spec" v-model="form.specialty" maxlength="80" placeholder="Fisioterapia deportiva" /></div>
              <div class="form-field">
                <label>Color en el calendario</label>
                <div class="color-row">
                  <button v-for="c in COLORS" :key="c" type="button" :class="['color-swatch', { selected: form.color === c }]" :style="{ background: c }" :aria-label="`Color ${c}`" :aria-pressed="form.color === c" @click="form.color = c"></button>
                </div>
              </div>
              <div class="form-field">
                <label>Servicios que realiza</label>
                <p v-if="!catalog.services.value.length" class="hint">Crea servicios primero.</p>
                <label v-for="s in catalog.services.value" :key="s.id" class="check-inline">
                  <input v-model="selectedServices" type="checkbox" :value="s.id" /> {{ s.name }} <small>({{ s.duration_minutes }} min){{ s.active ? '' : ' · inactivo' }}</small>
                </label>
              </div>
              <label class="check-inline"><input v-model="form.active" type="checkbox" /> Activo (aparece en la agenda y en las reservas)</label>
            </template>

            <WorkingHoursEditor
              v-else-if="tab === 'hours'"
              :model-value="hoursOf"
              :saving="saving"
              :error="hoursError"
              hint="Los descansos son los huecos entre tramos (por ejemplo 09:00–14:00 y 16:00–20:00). En esos huecos no se pueden dar citas."
              @save="saveHours"
            />

            <TimeOffManager v-else-if="tab === 'timeoff'" :professional-id="currentId ?? null" />
          </div>

          <footer v-if="tab === 'data'" class="modal-footer">
            <button type="button" class="secondary-button" @click="open = false">Cerrar</button>
            <button type="button" class="primary-button" :disabled="saving" @click="saveData"><Loader2 v-if="saving" :size="15" class="spin" /> Guardar</button>
          </footer>
        </div>
      </div>
    </Teleport>
  </div>
</template>
