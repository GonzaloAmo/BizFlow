<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, reactive, ref, watch } from 'vue'
import { AlertCircle, CheckCircle2, Clock, Loader2, MapPin, Phone, Zap } from 'lucide-vue-next'
import { publicBooking, type PublicClinic, type PublicBookingResult } from '../services/publicBooking'
import { addDays, formatDayLong, formatTime, todayYmd, ymdInZone } from '../lib/dates'
import { isValidEmail } from '../lib/email'
import { safeBrandingUrl } from '../lib/branding'
import { removeTurnstile, renderTurnstile, resetTurnstile, turnstileSiteKey } from '../lib/turnstile'

const props = defineProps<{ slug: string }>()

const loading = ref(true)
const loadError = ref('')
const data = ref<PublicClinic | null>(null)

type Step = 1 | 2 | 3 | 4
const step = ref<Step>(1)
const serviceId = ref('')
const professionalId = ref('') // '' = cualquiera disponible
const day = ref('')
const slots = ref<string[]>([])
const slotsLoading = ref(false)
const slotsError = ref('')
const startsAt = ref('')
const form = reactive({ first_name: '', last_name: '', phone: '', email: '', website: '', accept: false })
const submitting = ref(false)
const submitError = ref('')
const result = ref<PublicBookingResult | null>(null)
let openedAt = Date.now()

// Verificación anti-bots (Cloudflare Turnstile). El token se comprueba en el servidor.
const captchaEl = ref<HTMLElement | null>(null)
const captchaToken = ref('')
const captchaError = ref('')
let widgetId: string | null = null

async function mountCaptcha() {
  captchaToken.value = ''
  captchaError.value = ''
  if (!turnstileSiteKey) {
    captchaError.value = 'La reserva online no está disponible en este momento (falta la verificación de seguridad).'
    return
  }
  await nextTick()
  if (!captchaEl.value || widgetId) return
  try {
    widgetId = await renderTurnstile(captchaEl.value, {
      onToken: (t) => { captchaToken.value = t; captchaError.value = '' },
      onExpire: () => { captchaToken.value = '' },
      onError: () => { captchaToken.value = ''; captchaError.value = 'No se ha podido cargar la verificación de seguridad. Recarga la página.' }
    })
  } catch {
    captchaError.value = 'No se ha podido cargar la verificación de seguridad. Comprueba tu conexión y recarga la página.'
  }
}
function unmountCaptcha() {
  removeTurnstile(widgetId)
  widgetId = null
  captchaToken.value = ''
}
function refreshCaptcha() {
  // Cada token solo vale una vez: tras un intento se pide otro
  captchaToken.value = ''
  resetTurnstile(widgetId)
}
watch(step, (value) => (value === 4 ? mountCaptcha() : unmountCaptcha()))
onBeforeUnmount(unmountCaptcha)

const tz = computed(() => data.value?.clinic?.timezone ?? 'Europe/Madrid')
const brand = computed(() => {
  const b = data.value?.branding
  if (!b) return b
  // B-08: solo imágenes del almacenamiento propio
  const sb = import.meta.env.VITE_SUPABASE_URL as string | undefined
  return { ...b, logo_url: safeBrandingUrl(b.logo_url, sb), cover_url: safeBrandingUrl(b.cover_url, sb) }
})
const themeStyle = computed(() => ({
  '--brand': brand.value?.primary_color ?? '#527df0',
  '--brand-accent': brand.value?.accent_color ?? '#20a58a'
}))
const service = computed(() => data.value?.services?.find((s) => s.id === serviceId.value))
const professionalsForService = computed(() => (data.value?.professionals ?? []).filter((p) => p.service_ids.includes(serviceId.value)))
const professional = computed(() => data.value?.professionals?.find((p) => p.id === professionalId.value))

onMounted(async () => {
  document.title = 'Reservar cita'
  try {
    const res = await publicBooking.clinic(props.slug)
    if (!res.found) loadError.value = 'Esta página de reservas no está disponible.'
    else {
      data.value = res
      document.title = `Reservar cita · ${res.clinic?.name ?? ''}`
      day.value = todayYmd(res.clinic?.timezone ?? 'Europe/Madrid')
    }
  } catch (e) {
    loadError.value = e instanceof Error ? e.message : 'No se ha podido cargar la página.'
  } finally {
    loading.value = false
    openedAt = Date.now()
  }
})

const maxDay = computed(() => addDays(todayYmd(tz.value), data.value?.booking?.max_advance_days ?? 60))

const slotsByDay = computed(() => {
  const map = new Map<string, string[]>()
  for (const s of slots.value) {
    const key = ymdInZone(new Date(s), tz.value)
    ;(map.get(key) ?? map.set(key, []).get(key)!).push(s)
  }
  return [...map.entries()].filter(([d]) => d <= maxDay.value)
})

let token = 0
async function loadSlots() {
  slots.value = []
  startsAt.value = ''
  slotsError.value = ''
  if (!serviceId.value || !day.value) return
  const current = ++token
  slotsLoading.value = true
  try {
    const from = day.value
    const to = addDays(from, 13)
    const res = await publicBooking.availability(props.slug, serviceId.value, professionalId.value || null, from, to)
    if (current !== token) return
    if (!res.ok) slotsError.value = res.error ?? 'No se pudo consultar la disponibilidad.'
    else slots.value = res.slots ?? []
  } catch (e) {
    if (current === token) slotsError.value = e instanceof Error ? e.message : 'No se pudo consultar la disponibilidad.'
  } finally {
    if (current === token) slotsLoading.value = false
  }
}
watch([serviceId, professionalId, day], loadSlots)

function chooseService(id: string) {
  serviceId.value = id
  professionalId.value = ''
  step.value = 2
}

const fieldErrors = computed(() => {
  const e: Record<string, string> = {}
  if (!form.first_name.trim()) e.first_name = 'Indica tu nombre.'
  const digits = form.phone.replace(/\D/g, '')
  if (digits.length < 7 || digits.length > 15) e.phone = 'Indica un teléfono válido.'
  if (!isValidEmail(form.email.trim().toLowerCase())) e.email = 'Indica un correo electrónico válido (una sola dirección).'
  if (!form.accept) e.accept = 'Debes aceptar el tratamiento de tus datos para reservar.'
  if (!captchaToken.value) e.captcha = 'Completa la verificación de seguridad.'
  return e
})
const showErrors = ref(false)

async function submit() {
  submitError.value = ''
  showErrors.value = true
  if (Object.keys(fieldErrors.value).length || submitting.value) return
  submitting.value = true
  try {
    const res = await publicBooking.book({
      slug: props.slug,
      serviceId: serviceId.value,
      professionalId: professionalId.value || null,
      startsAt: startsAt.value,
      firstName: form.first_name.trim(),
      lastName: form.last_name.trim(),
      phone: form.phone.trim(),
      email: form.email.trim(),
      website: form.website,
      elapsedMs: Date.now() - openedAt,
      captchaToken: captchaToken.value
    })
    if (res.ok) {
      result.value = res
      unmountCaptcha()
    } else {
      refreshCaptcha()
      submitError.value = res.error ?? 'No se ha podido completar la reserva.'
      if (res.code === 'slot_unavailable') {
        step.value = 3
        await loadSlots()
      }
    }
  } catch (e) {
    refreshCaptcha()
    submitError.value = e instanceof Error ? e.message : 'No se ha podido completar la reserva.'
  } finally {
    submitting.value = false
  }
}
</script>

<template>
  <main class="public-page" :style="themeStyle">
    <div v-if="loading" class="auth-loading" role="status"><Loader2 :size="28" class="spin" /></div>

    <section v-else-if="loadError" class="public-card">
      <div class="auth-brand"><div class="brand-icon"><Zap :size="23" /></div><span>BizFlow</span></div>
      <div class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ loadError }}</span></div>
    </section>

    <template v-else-if="data">
      <header class="public-hero" :style="brand?.cover_url ? { backgroundImage: `url(${brand.cover_url})` } : undefined">
        <div class="public-hero-inner">
          <img v-if="brand?.logo_url" :src="brand.logo_url" :alt="`Logo de ${data.clinic?.name}`" class="public-logo" />
          <div>
            <h1>{{ data.clinic?.name }}</h1>
            <p v-if="brand?.welcome_message">{{ brand.welcome_message }}</p>
          </div>
        </div>
      </header>

      <section class="public-card">
        <ul class="public-contact">
          <li v-if="data.clinic?.address"><MapPin :size="14" /> {{ data.clinic.address }}</li>
          <li v-if="data.clinic?.phone"><Phone :size="14" /> {{ data.clinic.phone }}</li>
        </ul>
        <p v-if="data.clinic?.description" class="hint">{{ data.clinic.description }}</p>

        <!-- Confirmación -->
        <div v-if="result" class="public-done" role="status">
          <CheckCircle2 :size="40" />
          <h2>{{ result.needs_verification ? 'Revisa tu correo para confirmar' : '¡Solicitud enviada!' }}</h2>
          <p>
            Hemos recibido tu solicitud de cita para <strong>{{ result.service_name || service?.name }}</strong>
            <template v-if="result.date_text"> el <strong>{{ result.date_text }}</strong> a las <strong>{{ result.time_text }}</strong></template>
            <template v-if="result.professional_name"> con {{ result.professional_name }}</template>.
          </p>
          <template v-if="result.needs_verification">
            <p data-test="verify-notice">Te hemos enviado un correo a <strong>{{ form.email.trim().toLowerCase() }}</strong>. Pulsa el enlace del correo <strong>en los próximos {{ result.verify_minutes ?? 30 }} minutos</strong> para confirmar que la reserva es tuya; si no, caducará y el hueco quedará libre.</p>
            <p class="hint">Después la clínica revisará tu cita y te avisará. Si no ves el correo, mira en la carpeta de spam.</p>
          </template>
          <template v-else>
            <p>Tu cita está <strong>pendiente de confirmación</strong>: la clínica la revisará y te avisará.</p>
            <p v-if="result.will_email" class="hint">Te hemos enviado un correo con un enlace para cancelar la cita si lo necesitas.</p>
          </template>
        </div>

        <template v-else>
          <ol class="public-steps" aria-label="Pasos">
            <li v-for="(label, i) in ['Servicio', 'Profesional', 'Hora', 'Tus datos']" :key="label" :class="{ active: step === i + 1, done: step > i + 1 }">
              <span>{{ i + 1 }}</span> {{ label }}
            </li>
          </ol>

          <!-- 1. Servicio -->
          <div v-if="step === 1">
            <h2>¿Qué servicio necesitas?</h2>
            <p v-if="!data.services?.length" class="hint">Ahora mismo no hay servicios disponibles para reservar online.</p>
            <ul class="choice-list">
              <li v-for="s in data.services" :key="s.id">
                <button type="button" class="choice" @click="chooseService(s.id)">
                  <strong>{{ s.name }}</strong>
                  <span v-if="s.description">{{ s.description }}</span>
                  <small><Clock :size="12" /> {{ s.duration_minutes }} min · {{ Number(s.price).toLocaleString('es-ES', { style: 'currency', currency: 'EUR' }) }}</small>
                </button>
              </li>
            </ul>
          </div>

          <!-- 2. Profesional -->
          <div v-else-if="step === 2">
            <h2>¿Con quién?</h2>
            <ul class="choice-list">
              <li><button type="button" class="choice" @click="professionalId = ''; step = 3"><strong>Cualquiera disponible</strong><span>Te asignamos al primer profesional libre.</span></button></li>
              <li v-for="p in professionalsForService" :key="p.id">
                <button type="button" class="choice" @click="professionalId = p.id; step = 3"><strong>{{ p.name }}</strong><span v-if="p.specialty">{{ p.specialty }}</span></button>
              </li>
            </ul>
            <button type="button" class="text-button" @click="step = 1">← Cambiar servicio</button>
          </div>

          <!-- 3. Hora -->
          <div v-else-if="step === 3">
            <h2>Elige día y hora</h2>
            <p class="hint">{{ service?.name }} · {{ professional ? professional.name : 'Cualquiera disponible' }}</p>
            <div class="form-field">
              <label for="pb-day">Mostrar a partir del</label>
              <input id="pb-day" v-model="day" type="date" :min="todayYmd(tz)" :max="maxDay" />
            </div>
            <p v-if="slotsLoading" class="hint"><Loader2 :size="14" class="spin" /> Buscando huecos…</p>
            <p v-else-if="slotsError" class="field-error" role="alert"><AlertCircle :size="13" /> {{ slotsError }}</p>
            <p v-else-if="!slotsByDay.length" class="hint">No hay huecos libres en estos días. Prueba con otra fecha{{ professional ? ' o con «Cualquiera disponible»' : '' }}.</p>
            <div v-for="[d, list] in slotsByDay" :key="d" class="slot-day">
              <strong>{{ formatDayLong(d) }}</strong>
              <div class="slot-grid">
                <button v-for="s in list" :key="s" type="button" :class="['slot-button', { selected: startsAt === s }]" :aria-pressed="startsAt === s" @click="startsAt = s">{{ formatTime(s, tz) }}</button>
              </div>
            </div>
            <div class="inline-actions">
              <button type="button" class="secondary-button" @click="step = 2">Atrás</button>
              <button type="button" class="primary-button" :disabled="!startsAt" @click="step = 4; showErrors = false">Continuar</button>
            </div>
          </div>

          <!-- 4. Datos -->
          <form v-else novalidate @submit.prevent="submit">
            <h2>Tus datos</h2>
            <p class="hint">
              {{ service?.name }} · {{ formatDayLong(ymdInZone(new Date(startsAt), tz)) }} a las {{ formatTime(startsAt, tz) }}
            </p>
            <div v-if="submitError" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ submitError }}</span></div>
            <div class="form-row">
              <div :class="['form-field', { invalid: showErrors && fieldErrors.first_name }]">
                <label for="pb-first">Nombre *</label><input id="pb-first" v-model="form.first_name" maxlength="80" autocomplete="given-name" />
                <p v-if="showErrors && fieldErrors.first_name" class="field-error">{{ fieldErrors.first_name }}</p>
              </div>
              <div class="form-field"><label for="pb-last">Apellidos</label><input id="pb-last" v-model="form.last_name" maxlength="120" autocomplete="family-name" /></div>
            </div>
            <div class="form-row">
              <div :class="['form-field', { invalid: showErrors && fieldErrors.phone }]">
                <label for="pb-phone">Teléfono *</label><input id="pb-phone" v-model="form.phone" type="tel" maxlength="30" autocomplete="tel" />
                <p v-if="showErrors && fieldErrors.phone" class="field-error">{{ fieldErrors.phone }}</p>
              </div>
              <div :class="['form-field', { invalid: showErrors && fieldErrors.email }]">
                <label for="pb-email">Correo electrónico *</label><input id="pb-email" v-model="form.email" type="email" maxlength="254" autocomplete="email" />
                <p v-if="showErrors && fieldErrors.email" class="field-error">{{ fieldErrors.email }}</p>
              </div>
            </div>
            <!-- Campo trampa: las personas no lo ven; los bots suelen rellenarlo -->
            <div class="hp-field" aria-hidden="true"><label>Web <input v-model="form.website" type="text" tabindex="-1" autocomplete="off" /></label></div>
            <label class="check-inline">
              <input v-model="form.accept" type="checkbox" />
              <span>Acepto que {{ data.clinic?.name }} trate mis datos de contacto para gestionar esta cita.</span>
            </label>
            <p v-if="showErrors && fieldErrors.accept" class="field-error">{{ fieldErrors.accept }}</p>
            <div class="captcha-box">
              <div ref="captchaEl" class="captcha-widget" data-test="captcha"></div>
              <p v-if="captchaError" class="field-error" role="alert">{{ captchaError }}</p>
              <p v-else-if="showErrors && fieldErrors.captcha" class="field-error">{{ fieldErrors.captcha }}</p>
            </div>
            <p class="hint">Recibirás un correo con un enlace para confirmar la reserva; tendrás {{ data.booking?.verify_minutes ?? 30 }} minutos.</p>
            <p v-if="data.booking?.cancellation_policy" class="hint">{{ data.booking.cancellation_policy }}</p>
            <p v-else class="hint">Podrás cancelar online hasta {{ data.booking?.cancellation_deadline_hours }} h antes de la cita.</p>
            <div class="inline-actions">
              <button type="button" class="secondary-button" @click="step = 3">Atrás</button>
              <button type="submit" class="primary-button" :disabled="submitting || !turnstileSiteKey"><Loader2 v-if="submitting" :size="15" class="spin" /> Solicitar cita</button>
            </div>
          </form>
        </template>
      </section>
    </template>
  </main>
</template>
