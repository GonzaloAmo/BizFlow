<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { Zap, AlertCircle, Loader2 } from 'lucide-vue-next'
import { useClinic } from '../composables/useClinic'
import { useAuth } from '../composables/useAuth'

const { createClinic } = useClinic()
const { signOut } = useAuth()

const name = ref('')
const slug = ref('')
const slugTouched = ref(false)
const saving = ref(false)
const error = ref('')

function slugify(value: string): string {
  return value
    .normalize('NFD')
    .replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 60)
}

watch(name, (value) => {
  if (!slugTouched.value) slug.value = slugify(value)
})

const slugValid = computed(() => /^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$/.test(slug.value))

async function submit() {
  error.value = ''
  if (name.value.trim().length < 2) {
    error.value = 'Introduce el nombre de tu clínica.'
    return
  }
  if (!slugValid.value) {
    error.value = 'La dirección pública solo puede tener letras minúsculas, números y guiones (mínimo 3 caracteres).'
    return
  }
  saving.value = true
  const result = await createClinic(name.value.trim(), slug.value)
  saving.value = false
  if (result) error.value = result
}
</script>

<template>
  <main class="auth-page">
    <section class="auth-card">
      <div class="auth-brand">
        <div class="brand-icon"><Zap :size="23" /></div>
        <span>BizFlow</span>
      </div>
      <h1 class="auth-title">Crea tu clínica</h1>
      <p class="auth-subtitle">
        Un último paso: dale un nombre a tu clínica. Podrás cambiar todos los datos después en Configuración.
      </p>

      <div v-if="error" class="auth-alert error" role="alert">
        <AlertCircle :size="16" />
        <span>{{ error }}</span>
      </div>

      <form class="auth-form" novalidate @submit.prevent="submit">
        <div class="form-field">
          <label for="ob-name">Nombre de la clínica</label>
          <input id="ob-name" v-model="name" type="text" maxlength="80" placeholder="Fisioterapia Centro" autocomplete="organization" />
        </div>
        <div class="form-field">
          <label for="ob-slug">Dirección de reservas</label>
          <input id="ob-slug" v-model="slug" type="text" maxlength="60" @input="slugTouched = true" />
          <small class="hint">Tus clientes reservarán en <code>/reservas/{{ slug || 'tu-clinica' }}</code> (cuando actives las reservas online).</small>
        </div>
        <button type="submit" class="primary-button auth-submit" :disabled="saving">
          <Loader2 v-if="saving" :size="16" class="spin" />
          <span>{{ saving ? 'Creando…' : 'Crear clínica' }}</span>
        </button>
      </form>
      <p class="auth-switch"><button type="button" class="text-button" @click="signOut">Cerrar sesión</button></p>
    </section>
  </main>
</template>
