<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue'
import { AlertCircle, Copy, Download, ImagePlus, Loader2 } from 'lucide-vue-next'
import WorkingHoursEditor from '../components/WorkingHoursEditor.vue'
import TimeOffManager from '../components/TimeOffManager.vue'
import ConfirmModal from '../components/ConfirmModal.vue'
import { useClinic } from '../composables/useClinic'
import { useCatalog } from '../composables/useCatalog'
import { useToast } from '../composables/useToast'
import { supabase } from '../lib/supabase'
import { describeDbError, logDbError } from '../lib/errors'
import type { WorkingHour } from '../types/clinic'
import { isValidEmail } from '../lib/email'

const { clinic, settings, clinicId, updateClinic, updateSettings } = useClinic()
const catalog = useCatalog()
const { showToast } = useToast()

type Tab = 'general' | 'hours' | 'booking' | 'public' | 'closures' | 'data'
const TABS: { id: Tab; label: string }[] = [
  { id: 'general', label: 'General' },
  { id: 'hours', label: 'Horario general' },
  { id: 'booking', label: 'Citas y avisos' },
  { id: 'public', label: 'Reserva online' },
  { id: 'closures', label: 'Festivos y cierres' },
  { id: 'data', label: 'Datos' }
]
const tab = ref<Tab>('general')
const saving = ref(false)
const error = ref('')

const timezones = computed(() => {
  const intl = Intl as unknown as { supportedValuesOf?: (key: string) => string[] }
  const all = intl.supportedValuesOf?.('timeZone') ?? ['Europe/Madrid', 'Atlantic/Canary', 'Europe/Lisbon', 'UTC']
  return all.includes(clinic.value?.timezone ?? '') ? all : [clinic.value?.timezone ?? 'Europe/Madrid', ...all]
})

const general = reactive({ name: '', slug: '', timezone: 'Europe/Madrid', contact_email: '', contact_phone: '', address: '', description: '' })
const booking = reactive({
  notification_email: '', slot_buffer_minutes: 0, min_notice_hours: 2, max_advance_days: 60,
  cancellation_deadline_hours: 24, cancellation_policy: '', send_client_emails: true
})
const pub = reactive({ public_verify_minutes: 30, public_booking_enabled: false, welcome_message: '', primary_color: '#527df0', accent_color: '#20a58a', logo_url: '', cover_url: '' })

watch(
  [clinic, settings],
  () => {
    const c = clinic.value
    const s = settings.value
    if (c) Object.assign(general, { name: c.name, slug: c.slug, timezone: c.timezone, contact_email: c.contact_email ?? '', contact_phone: c.contact_phone ?? '', address: c.address ?? '', description: c.description ?? '' })
    if (s) {
      Object.assign(booking, {
        notification_email: s.notification_email ?? '', slot_buffer_minutes: s.slot_buffer_minutes, min_notice_hours: s.min_notice_hours,
        max_advance_days: s.max_advance_days, cancellation_deadline_hours: s.cancellation_deadline_hours,
        cancellation_policy: s.cancellation_policy ?? '', send_client_emails: s.send_client_emails
      })
      Object.assign(pub, {
        public_verify_minutes: s.public_verify_minutes ?? 30, public_booking_enabled: s.public_booking_enabled, welcome_message: s.welcome_message ?? '', primary_color: s.primary_color,
        accent_color: s.accent_color, logo_url: s.logo_url ?? '', cover_url: s.cover_url ?? ''
      })
    }
  },
  { immediate: true }
)

const COLOR = /^#[0-9a-fA-F]{6}$/

async function saveGeneral() {
  error.value = ''
  if (general.name.trim().length < 2) return void (error.value = 'Indica el nombre de la clínica.')
  if (!/^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$/.test(general.slug)) return void (error.value = 'La dirección de reservas solo admite minúsculas, números y guiones (mínimo 3 caracteres).')
  if (general.contact_email.trim() && !isValidEmail(general.contact_email.trim())) return void (error.value = 'El correo de contacto no es válido.')
  saving.value = true
  const err = await updateClinic({
    name: general.name.trim(), slug: general.slug, timezone: general.timezone,
    contact_email: general.contact_email.trim() || null, contact_phone: general.contact_phone.trim() || null,
    address: general.address.trim() || null, description: general.description.trim() || null
  })
  saving.value = false
  if (err) error.value = err.includes('Ya existe') ? 'Esa dirección de reservas ya está en uso. Elige otra.' : err
  else showToast('Datos guardados')
}

async function saveBooking() {
  error.value = ''
  if (booking.notification_email.trim() && !isValidEmail(booking.notification_email.trim())) return void (error.value = 'El correo de avisos no es válido (una sola dirección, sin espacios, comas ni punto y coma).')
  const n = (v: number, min: number, max: number) => Number.isInteger(v) && v >= min && v <= max
  if (![0, 5, 10, 15].includes(booking.slot_buffer_minutes)) return void (error.value = 'El margen entre citas debe ser 0, 5, 10 o 15 minutos.')
  if (!n(booking.min_notice_hours, 0, 720)) return void (error.value = 'La antelación mínima debe estar entre 0 y 720 horas.')
  if (!n(booking.max_advance_days, 1, 365)) return void (error.value = 'La antelación máxima debe estar entre 1 y 365 días.')
  if (!n(booking.cancellation_deadline_hours, 0, 720)) return void (error.value = 'El plazo de cancelación debe estar entre 0 y 720 horas.')
  saving.value = true
  const err = await updateSettings({
    notification_email: booking.notification_email.trim() || null, slot_buffer_minutes: booking.slot_buffer_minutes,
    min_notice_hours: booking.min_notice_hours, max_advance_days: booking.max_advance_days,
    cancellation_deadline_hours: booking.cancellation_deadline_hours, cancellation_policy: booking.cancellation_policy.trim() || null,
    send_client_emails: booking.send_client_emails
  })
  saving.value = false
  if (err) error.value = err
  else showToast('Configuración guardada')
}

async function savePublic() {
  error.value = ''
  if (!COLOR.test(pub.primary_color) || !COLOR.test(pub.accent_color)) return void (error.value = 'Los colores deben tener el formato #RRGGBB.')
  if (!Number.isInteger(pub.public_verify_minutes) || pub.public_verify_minutes < 10 || pub.public_verify_minutes > 120)
    return void (error.value = 'El plazo para confirmar la reserva debe estar entre 10 y 120 minutos.')
  if (pub.public_booking_enabled && (!catalog.activeProfessionals.value.length || !catalog.activeServices.value.length))
    return void (error.value = 'Para activar las reservas online necesitas al menos un profesional y un servicio activos.')
  saving.value = true
  const err = await updateSettings({
    public_booking_enabled: pub.public_booking_enabled, public_verify_minutes: pub.public_verify_minutes,
    welcome_message: pub.welcome_message.trim() || null,
    primary_color: pub.primary_color, accent_color: pub.accent_color,
    logo_url: pub.logo_url || null, cover_url: pub.cover_url || null
  })
  saving.value = false
  if (err) error.value = err
  else showToast(pub.public_booking_enabled ? 'Reservas online activadas' : 'Configuración guardada')
}

const uploading = ref<'logo' | 'cover' | null>(null)
async function upload(kind: 'logo' | 'cover', ev: Event) {
  const input = ev.target as HTMLInputElement
  const file = input.files?.[0]
  input.value = ''
  if (!file || !supabase || !clinicId.value) return
  error.value = ''
  const ext = { 'image/png': 'png', 'image/jpeg': 'jpg', 'image/webp': 'webp' }[file.type]
  if (!ext) return void (error.value = 'Usa una imagen PNG, JPG o WebP.')
  if (file.size > 2 * 1024 * 1024) return void (error.value = 'La imagen no puede superar los 2 MB.')
  uploading.value = kind
  const path = `${clinicId.value}/${kind}-${Date.now()}.${ext}`
  const { error: upErr } = await supabase.storage.from('clinic-branding').upload(path, file, { contentType: file.type, upsert: false })
  uploading.value = null
  if (upErr) {
    logDbError('Error al subir la imagen:', upErr)
    return void (error.value = 'No se ha podido subir la imagen. Comprueba que has ejecutado el SQL 12 (bucket de almacenamiento).')
  }
  const { data } = supabase.storage.from('clinic-branding').getPublicUrl(path)
  if (kind === 'logo') pub.logo_url = data.publicUrl
  else pub.cover_url = data.publicUrl
  showToast('Imagen subida', 'success', 'Pulsa «Guardar» para aplicarla.')
}

const bookingUrl = computed(() => `${window.location.origin}/reservas/${clinic.value?.slug ?? ''}`)
async function copyUrl() {
  try {
    await navigator.clipboard.writeText(bookingUrl.value)
    showToast('Enlace copiado')
  } catch {
    showToast('No se pudo copiar', 'error', bookingUrl.value)
  }
}

async function saveHours(hours: WorkingHour[]) {
  error.value = ''
  saving.value = true
  const err = await catalog.saveHours(null, hours)
  saving.value = false
  if (err) error.value = err
  else showToast('Horario general guardado')
}

// --- Datos: exportación y solicitud de borrado ---
const exporting = ref(false)
async function exportData() {
  if (!supabase || !clinicId.value) return
  exporting.value = true
  const { data, error: err } = await supabase.rpc('export_clinic_data', { p_clinic: clinicId.value })
  exporting.value = false
  if (err) {
    logDbError('Error al exportar:', err)
    return void showToast('No se pudo exportar', 'error', describeDbError(err))
  }
  const blob = new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' })
  const a = document.createElement('a')
  a.href = URL.createObjectURL(blob)
  a.download = `bizflow-${clinic.value?.slug ?? 'clinica'}-${new Date().toISOString().slice(0, 10)}.json`
  a.click()
  URL.revokeObjectURL(a.href)
  showToast('Exportación descargada')
}

// --- Retención (M-06): plazos técnicos configurables; ninguno es un plazo legal ---
const retention = reactive<{ email: number | null; notifications: number | null; inactivity: number | null }>({ email: 30, notifications: 90, inactivity: null })
const retentionPreview = ref<Record<string, number | null> | null>(null)
async function loadRetention() {
  const s = settings.value
  if (s) {
    retention.email = s.email_log_retention_days ?? null
    retention.notifications = s.notification_retention_days ?? null
    retention.inactivity = s.client_inactivity_anonymize_days ?? null
  }
  if (!supabase || !clinicId.value) return
  const { data, error: err } = await supabase.rpc('retention_preview', { p_clinic: clinicId.value })
  if (err) logDbError('Error en la vista previa de retención:', err)
  else retentionPreview.value = data as Record<string, number | null>
}
const toNull = (v: number | string | null) => (v === '' || v === null || Number.isNaN(Number(v)) ? null : Number(v))
async function saveRetention() {
  error.value = ''
  const email = toNull(retention.email)
  const notifications = toNull(retention.notifications)
  const inactivity = toNull(retention.inactivity)
  if (email !== null && (!Number.isInteger(email) || email < 2 || email > 3650)) return void (error.value = 'Registro de correos: entre 2 y 3650 días, o vacío para no limpiarlo.')
  if (notifications !== null && (!Number.isInteger(notifications) || notifications < 7 || notifications > 3650)) return void (error.value = 'Notificaciones leídas: entre 7 y 3650 días, o vacío.')
  if (inactivity !== null && (!Number.isInteger(inactivity) || inactivity < 30 || inactivity > 36500)) return void (error.value = 'Anonimización por inactividad: entre 30 y 36500 días, o vacío para desactivarla.')
  saving.value = true
  const err = await updateSettings({ email_log_retention_days: email, notification_retention_days: notifications, client_inactivity_anonymize_days: inactivity })
  saving.value = false
  if (err) error.value = err
  else {
    showToast('Plazos de conservación guardados')
    void loadRetention()
  }
}
// --- IA (M-08): interruptor por clínica y consumo ---
const aiStatus = ref<{ enabled: boolean; clinic_used_today: number; clinic_max_per_day: number; user_used_today: number; user_max_per_day: number } | null>(null)
const aiSaving = ref(false)
async function loadAi() {
  if (!supabase || !clinicId.value) return
  const { data, error: err } = await supabase.rpc('ai_usage_status', { p_clinic: clinicId.value })
  if (err) logDbError('Error al leer el uso de IA:', err)
  else aiStatus.value = data as typeof aiStatus.value
}
async function toggleAi(enabled: boolean) {
  aiSaving.value = true
  const err = await updateSettings({ ai_enabled: enabled })
  aiSaving.value = false
  if (err) return void (error.value = err)
  showToast(enabled ? 'Análisis con IA activado' : 'Análisis con IA desactivado')
  void loadAi()
}
watch(tab, (t) => { if (t === 'data') { void loadRetention(); void loadAi() } })

const askErasure = ref(false)
const erasureNote = ref('')
const requesting = ref(false)
async function requestErasure() {
  if (!supabase || !clinicId.value) return
  requesting.value = true
  const { error: err } = await supabase.rpc('request_clinic_data_action', { p_clinic: clinicId.value, p_kind: 'erasure', p_note: erasureNote.value.trim() || null })
  requesting.value = false
  askErasure.value = false
  if (err) showToast('No se pudo registrar la solicitud', 'error', describeDbError(err))
  else showToast('Solicitud registrada', 'success', 'El borrado no es automático: se ejecuta manualmente (ver documentación).')
}
</script>

<template>
  <div>
    <header class="topbar">
      <div>
        <span class="breadcrumb">Principal / Configuración</span>
        <h1>Configuración</h1>
        <p>Datos de la clínica, horarios, avisos y reservas online.</p>
      </div>
    </header>

    <section class="cal-card settings-card">
      <div class="tabs" role="tablist">
        <button v-for="t in TABS" :key="t.id" type="button" role="tab" :aria-selected="tab === t.id" :class="{ active: tab === t.id }" @click="tab = t.id; error = ''">{{ t.label }}</button>
      </div>

      <div class="settings-body">
        <div v-if="error" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error }}</span></div>

        <form v-if="tab === 'general'" class="settings-form" novalidate @submit.prevent="saveGeneral">
          <div class="form-field"><label for="s-name">Nombre de la clínica</label><input id="s-name" v-model="general.name" maxlength="80" /></div>
          <div class="form-row">
            <div class="form-field"><label for="s-email">Correo de contacto</label><input id="s-email" v-model="general.contact_email" type="email" maxlength="160" /></div>
            <div class="form-field"><label for="s-phone">Teléfono</label><input id="s-phone" v-model="general.contact_phone" type="tel" maxlength="30" /></div>
          </div>
          <div class="form-field"><label for="s-address">Dirección</label><input id="s-address" v-model="general.address" maxlength="200" /></div>
          <div class="form-field"><label for="s-desc">Información para los clientes</label><textarea id="s-desc" v-model="general.description" rows="3" maxlength="600"></textarea></div>
          <div class="form-row">
            <div class="form-field">
              <label for="s-tz">Zona horaria</label>
              <div class="select-wrapper"><select id="s-tz" v-model="general.timezone"><option v-for="z in timezones" :key="z" :value="z">{{ z }}</option></select></div>
              <small class="hint">Los horarios y las citas se interpretan en esta zona.</small>
            </div>
            <div class="form-field"><label for="s-slug">Dirección de reservas</label><input id="s-slug" v-model="general.slug" maxlength="60" /><small class="hint">Cambiarla invalida el enlace anterior.</small></div>
          </div>
          <button type="submit" class="primary-button" :disabled="saving"><Loader2 v-if="saving" :size="15" class="spin" /> Guardar</button>
        </form>

        <WorkingHoursEditor
          v-else-if="tab === 'hours'"
          :model-value="catalog.clinicHours.value"
          :saving="saving"
          :error="error"
          hint="Horario general de la clínica. Si lo defines, limita el de todos los profesionales. Déjalo vacío para usar solo el horario de cada profesional."
          @save="saveHours"
        />

        <form v-else-if="tab === 'booking'" class="settings-form" novalidate @submit.prevent="saveBooking">
          <div class="form-row">
            <div class="form-field">
              <label for="b-buffer">Margen entre citas</label>
              <div class="select-wrapper"><select id="b-buffer" v-model.number="booking.slot_buffer_minutes"><option v-for="m in [0, 5, 10, 15]" :key="m" :value="m">{{ m === 0 ? 'Sin margen' : m + ' minutos' }}</option></select></div>
            </div>
            <div class="form-field"><label for="b-notice">Antelación mínima (horas)</label><input id="b-notice" v-model.number="booking.min_notice_hours" type="number" min="0" max="720" /></div>
          </div>
          <div class="form-row">
            <div class="form-field"><label for="b-adv">Reservar con hasta (días)</label><input id="b-adv" v-model.number="booking.max_advance_days" type="number" min="1" max="365" /></div>
            <div class="form-field"><label for="b-cancel">Cancelación gratuita hasta (horas antes)</label><input id="b-cancel" v-model.number="booking.cancellation_deadline_hours" type="number" min="0" max="720" /></div>
          </div>
          <div class="form-field"><label for="b-policy">Política de cancelación</label><textarea id="b-policy" v-model="booking.cancellation_policy" rows="3" maxlength="600"></textarea></div>
          <div class="form-field"><label for="b-notify">Correo para avisos de citas</label><input id="b-notify" v-model="booking.notification_email" type="email" maxlength="160" placeholder="Si lo dejas vacío, no se envían avisos por correo a la clínica" /></div>
          <label class="check-inline"><input v-model="booking.send_client_emails" type="checkbox" /> Enviar correos a los clientes (confirmación, cambios, cancelación y recordatorio 24 h antes)</label>
          <div :class="['auth-alert', settings?.email_sending_enabled ? 'success' : 'error']" role="status" data-test="email-status">
            <span v-if="settings?.email_sending_enabled">Envío de correos habilitado para esta clínica (máximo {{ settings.email_max_per_hour }} por hora y {{ settings.email_max_per_day }} por día).</span>
            <span v-else>El envío de correos de esta clínica está <strong>deshabilitado</strong>. Por seguridad solo lo habilita el administrador de la plataforma (ver docs/seguridad-correo-y-reservas.md). Las notificaciones dentro de BizFlow funcionan igualmente.</span>
          </div>
          <p class="hint">Además, los correos solo salen si el workflow de n8n «Correos de citas» está activo (ver docs/n8n-citas.md).</p>
          <button type="submit" class="primary-button" :disabled="saving"><Loader2 v-if="saving" :size="15" class="spin" /> Guardar</button>
        </form>

        <form v-else-if="tab === 'public'" class="settings-form" novalidate @submit.prevent="savePublic">
          <label class="check-inline"><input v-model="pub.public_booking_enabled" type="checkbox" /> Activar reservas online</label>
          <p v-if="!settings?.email_sending_enabled" class="field-error" role="status" data-test="public-email-warning">La página de reservas no estará visible hasta que se habilite el envío de correos de la clínica: cada reserva online debe confirmarla el cliente desde un enlace que recibe por correo.</p>
          <div class="form-field"><label for="p-verify">Minutos para que el cliente confirme la reserva desde su correo</label><input id="p-verify" v-model.number="pub.public_verify_minutes" type="number" min="10" max="120" /><p class="hint">Si no la confirma a tiempo, la reserva caduca y el hueco queda libre.</p></div>
          <div class="link-box">
            <code>{{ bookingUrl }}</code>
            <button type="button" class="secondary-button" @click="copyUrl"><Copy :size="14" /> Copiar</button>
          </div>
          <div class="form-field"><label for="p-welcome">Mensaje de bienvenida</label><textarea id="p-welcome" v-model="pub.welcome_message" rows="2" maxlength="400"></textarea></div>
          <div class="form-row">
            <div class="form-field"><label for="p-c1">Color principal</label><input id="p-c1" v-model="pub.primary_color" type="color" /></div>
            <div class="form-field"><label for="p-c2">Color de acento</label><input id="p-c2" v-model="pub.accent_color" type="color" /></div>
          </div>
          <div class="form-row">
            <div class="form-field">
              <label>Logo</label>
              <img v-if="pub.logo_url" :src="pub.logo_url" alt="Logo" class="brand-preview logo" />
              <label class="secondary-button file-button"><ImagePlus :size="14" /> {{ uploading === 'logo' ? 'Subiendo…' : 'Subir logo' }}<input type="file" accept="image/png,image/jpeg,image/webp" hidden @change="upload('logo', $event)" /></label>
              <button v-if="pub.logo_url" type="button" class="text-button" @click="pub.logo_url = ''">Quitar</button>
            </div>
            <div class="form-field">
              <label>Imagen de portada</label>
              <img v-if="pub.cover_url" :src="pub.cover_url" alt="Portada" class="brand-preview cover" />
              <label class="secondary-button file-button"><ImagePlus :size="14" /> {{ uploading === 'cover' ? 'Subiendo…' : 'Subir portada' }}<input type="file" accept="image/png,image/jpeg,image/webp" hidden @change="upload('cover', $event)" /></label>
              <button v-if="pub.cover_url" type="button" class="text-button" @click="pub.cover_url = ''">Quitar</button>
            </div>
          </div>
          <p class="hint">Las imágenes (máx. 2 MB) se guardan en un almacenamiento público: no subas nada confidencial.</p>
          <button type="submit" class="primary-button" :disabled="saving"><Loader2 v-if="saving" :size="15" class="spin" /> Guardar</button>
        </form>

        <div v-else-if="tab === 'closures'">
          <p class="hint">Los festivos y cierres bloquean la agenda de todos los profesionales.</p>
          <TimeOffManager :professional-id="null" />
        </div>

        <div v-else class="settings-form">
          <form class="settings-form" novalidate data-test="retention-form" @submit.prevent="saveRetention">
            <h3 class="sub-heading">Conservación y limpieza de datos</h3>
            <p class="hint">BizFlow no guarda historias clínicas. Estos plazos son técnicos y configurables: no son plazos legales. Ajústalos a las obligaciones de tu clínica (consulta a tu asesor). Deja un campo vacío para no aplicar ese plazo.</p>
            <div class="form-row">
              <div class="form-field"><label for="r-email">Registro de correos enviados (días)</label><input id="r-email" v-model.number="retention.email" type="number" min="2" max="3650" placeholder="Sin límite" /></div>
              <div class="form-field"><label for="r-notif">Notificaciones leídas (días)</label><input id="r-notif" v-model.number="retention.notifications" type="number" min="7" max="3650" placeholder="Sin límite" /></div>
            </div>
            <div class="form-field">
              <label for="r-inactive">Anonimizar automáticamente clientes sin actividad durante (días)</label>
              <input id="r-inactive" v-model.number="retention.inactivity" type="number" min="30" max="36500" placeholder="Desactivado" />
              <p class="hint">Desactivado por defecto. Si lo activas, una tarea programada anonimiza a los clientes sin citas ni solicitudes en ese plazo (salvo los marcados para conservar y los que tienen citas futuras). Las citas se conservan sin datos personales.</p>
            </div>
            <p v-if="retentionPreview" class="hint" data-test="retention-preview">
              Ahora mismo: {{ retentionPreview.email_rows }} correos y {{ retentionPreview.read_notifications }} notificaciones por limpiar;
              {{ retentionPreview.clients_to_anonymize }} clientes por anonimizar; {{ retentionPreview.clients_on_hold }} con conservación; {{ retentionPreview.clients_anonymized }} ya anonimizados.
            </p>
            <div class="inline-actions"><button type="submit" class="primary-button" :disabled="saving">Guardar plazos</button></div>
          </form>
          <section class="settings-form" data-test="ai-settings">
            <h3 class="sub-heading">Análisis de solicitudes con IA</h3>
            <p class="hint">Si está activado, al pulsar «Analizar» en una solicitud se envían a Google Gemini <strong>solo el servicio y el mensaje</strong>, con correos, teléfonos, documentos, cuentas y enlaces sustituidos por marcadores. No se envían nombres, citas, clientes ni notas. El mensaje puede contener datos de salud escritos por quien solicita: valora con tu asesor si debes informar de ello o desactivar la IA.</p>
            <label class="check-inline"><input id="ai-enabled" type="checkbox" :checked="settings?.ai_enabled !== false" :disabled="aiSaving" @change="toggleAi(($event.target as HTMLInputElement).checked)" /> Permitir el análisis con IA en esta clínica</label>
            <p v-if="aiStatus" class="hint" data-test="ai-usage">Hoy: {{ aiStatus.clinic_used_today }} de {{ aiStatus.clinic_max_per_day }} análisis de la clínica (tú: {{ aiStatus.user_used_today }} de {{ aiStatus.user_max_per_day }}). Los límites los fija la plataforma.</p>
          </section>
          <h3 class="sub-heading">Exportar datos de la clínica</h3>
          <p class="hint">Descarga un archivo JSON con clientes, citas, servicios y profesionales.</p>
          <button type="button" class="secondary-button" :disabled="exporting" @click="exportData"><Loader2 v-if="exporting" :size="15" class="spin" /><Download v-else :size="14" /> Descargar exportación</button>
          <h3 class="sub-heading">Solicitar el borrado de los datos</h3>
          <p class="hint">Deja constancia de la solicitud. El borrado real no es automático y se realiza manualmente siguiendo la documentación; no es una garantía de cumplimiento normativo por sí sola.</p>
          <button type="button" class="secondary-button danger-text" @click="askErasure = true">Registrar solicitud de borrado</button>
        </div>
      </div>
    </section>

    <ConfirmModal
      v-if="askErasure"
      v-model:reason="erasureNote"
      title="Registrar solicitud de borrado"
      message="Solo se registra la solicitud; no se borra nada automáticamente."
      confirm-label="Registrar"
      reason-label="Nota (opcional)"
      danger
      :busy="requesting"
      @confirm="requestErasure"
      @close="askErasure = false"
    />
  </div>
</template>
