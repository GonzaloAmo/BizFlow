<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { AlertCircle, CheckCircle2, Loader2, Zap } from 'lucide-vue-next'
import { publicBooking, type PublicVerifyInfo } from '../services/publicBooking'

// Confirmación de una reserva online por el cliente (doble opt-in). La página NO confirma al cargarse:
// hace falta pulsar el botón, para que los programas que abren enlaces de correo automáticamente
// (antivirus, vistas previas) no confirmen reservas por su cuenta.
const props = defineProps<{ token: string }>()

const loading = ref(true)
const info = ref<PublicVerifyInfo | null>(null)
const error = ref('')
const busy = ref(false)
const done = ref(false)

onMounted(async () => {
  document.title = 'Confirmar reserva'
  try {
    info.value = await publicBooking.verifyInfo(props.token)
  } catch (e) {
    error.value = e instanceof Error ? e.message : 'No se ha podido cargar la reserva.'
  } finally {
    loading.value = false
  }
})

async function confirm() {
  busy.value = true
  error.value = ''
  try {
    const res = await publicBooking.verify(props.token)
    if (res.ok) done.value = true
    else {
      error.value = res.error ?? 'No se ha podido confirmar la reserva.'
      if (res.code === 'expired' && info.value) info.value = { ...info.value, state: 'expired' }
    }
  } catch (e) {
    error.value = e instanceof Error ? e.message : 'No se ha podido confirmar la reserva.'
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <main class="public-page">
    <section class="public-card narrow">
      <div class="auth-brand"><div class="brand-icon"><Zap :size="23" /></div><span>BizFlow</span></div>
      <div v-if="loading" class="auth-loading" role="status"><Loader2 :size="28" class="spin" /></div>

      <div v-else-if="done || info?.state === 'verified'" class="public-done" role="status">
        <CheckCircle2 :size="40" />
        <h2>Reserva confirmada</h2>
        <p>Gracias. La clínica revisará tu cita y te avisará por correo. Si necesitas cancelarla, usa el enlace del correo que recibirás.</p>
      </div>

      <template v-else-if="info?.found">
        <h2>Confirmar tu reserva</h2>
        <p>
          <strong>{{ info.service_name }}</strong><br />
          {{ info.date_text }} a las {{ info.time_text }}<template v-if="info.professional_name"> · {{ info.professional_name }}</template><br />
          <small>{{ info.clinic_name }}</small>
        </p>
        <div v-if="error" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error }}</span></div>
        <p v-if="info.state === 'expired'" class="hint">El plazo para confirmar esta reserva ha terminado y el hueco se ha liberado. Puedes hacer una reserva nueva.</p>
        <p v-else-if="info.state === 'cancelled'" class="hint">Esta reserva está cancelada.</p>
        <template v-else>
          <p class="hint">Pulsa el botón para confirmar que has hecho tú esta reserva<template v-if="info.deadline_text"> (antes de las {{ info.deadline_text }})</template>. Si no la has hecho tú, ignora este mensaje: caducará sola.</p>
          <div class="inline-actions">
            <button type="button" class="primary-button" :disabled="busy" @click="confirm"><Loader2 v-if="busy" :size="15" class="spin" /> Confirmar mi reserva</button>
          </div>
        </template>
      </template>

      <div v-else class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error || 'Este enlace no es válido o ha caducado.' }}</span></div>
    </section>
  </main>
</template>
