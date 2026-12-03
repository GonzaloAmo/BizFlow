<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { AlertCircle, CheckCircle2, Loader2, Zap } from 'lucide-vue-next'
import { publicBooking, type PublicCancelInfo } from '../services/publicBooking'

const props = defineProps<{ token: string }>()

const loading = ref(true)
const info = ref<PublicCancelInfo | null>(null)
const error = ref('')
const reason = ref('')
const busy = ref(false)
const done = ref(false)
const confirming = ref(false)

onMounted(async () => {
  document.title = 'Cancelar cita'
  try {
    info.value = await publicBooking.cancelInfo(props.token)
  } catch (e) {
    error.value = e instanceof Error ? e.message : 'No se ha podido cargar la cita.'
  } finally {
    loading.value = false
  }
})

async function cancel() {
  busy.value = true
  error.value = ''
  try {
    const res = await publicBooking.cancel(props.token, reason.value.trim())
    if (res.ok) done.value = true
    else error.value = res.error ?? 'No se ha podido cancelar la cita.'
  } catch (e) {
    error.value = e instanceof Error ? e.message : 'No se ha podido cancelar la cita.'
  } finally {
    busy.value = false
    confirming.value = false
  }
}
</script>

<template>
  <main class="public-page">
    <section class="public-card narrow">
      <div class="auth-brand"><div class="brand-icon"><Zap :size="23" /></div><span>BizFlow</span></div>
      <div v-if="loading" class="auth-loading" role="status"><Loader2 :size="28" class="spin" /></div>

      <div v-else-if="done" class="public-done" role="status">
        <CheckCircle2 :size="40" />
        <h2>Cita cancelada</h2>
        <p>Hemos avisado a la clínica. Si quieres, puedes reservar otra cita cuando lo necesites.</p>
      </div>

      <template v-else-if="info?.found">
        <h2>Cancelar cita</h2>
        <p>
          <strong>{{ info.service_name }}</strong><br />
          {{ info.date_text }} a las {{ info.time_text }}<template v-if="info.professional_name"> · {{ info.professional_name }}</template><br />
          <small>{{ info.clinic_name }}</small>
        </p>

        <div v-if="error" class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error }}</span></div>

        <p v-if="info.status === 'cancelled'" class="hint">Esta cita ya estaba cancelada.</p>
        <p v-else-if="info.status !== 'pending' && info.status !== 'confirmed'" class="hint">Esta cita ya no se puede cancelar online.</p>
        <template v-else-if="!info.can_cancel">
          <div class="auth-alert error" role="status"><AlertCircle :size="16" /><span>
            El plazo para cancelar online ({{ info.deadline_hours }} h antes) ha terminado.
            <template v-if="info.clinic_phone"> Llama a la clínica: {{ info.clinic_phone }}.</template>
            <template v-else> Contacta con la clínica.</template>
          </span></div>
        </template>
        <template v-else>
          <p v-if="info.cancellation_policy" class="hint">{{ info.cancellation_policy }}</p>
          <div v-if="confirming" class="form-field">
            <label for="pc-reason">Motivo (opcional)</label>
            <textarea id="pc-reason" v-model="reason" rows="2" maxlength="300"></textarea>
          </div>
          <div class="inline-actions">
            <button v-if="!confirming" type="button" class="primary-button danger" @click="confirming = true">Cancelar mi cita</button>
            <template v-else>
              <button type="button" class="secondary-button" :disabled="busy" @click="confirming = false">Volver</button>
              <button type="button" class="primary-button danger" :disabled="busy" @click="cancel"><Loader2 v-if="busy" :size="15" class="spin" /> Confirmar cancelación</button>
            </template>
          </div>
        </template>
      </template>

      <div v-else class="auth-alert error" role="alert"><AlertCircle :size="16" /><span>{{ error || 'Este enlace no es válido o ha caducado.' }}</span></div>
    </section>
  </main>
</template>
