<script setup lang="ts">
import { computed, reactive, ref } from 'vue'
import { Zap, Eye, EyeOff, AlertCircle, CheckCircle2, Loader2 } from 'lucide-vue-next'
import { useAuth } from '../composables/useAuth'

type Mode = 'login' | 'register'
type FieldName = 'email' | 'password' | 'confirm'

const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/
const PASSWORD_MIN = 8

const { signIn, signUp, isConfigured, configError } = useAuth()

const mode = ref<Mode>('login')
const form = reactive({ email: '', password: '', confirm: '' })
const errors = reactive<Partial<Record<FieldName, string>>>({})
const submitted = ref(false)
const loading = ref(false)
const showPassword = ref(false)
const formError = ref('')
const info = ref('')

const isRegister = computed(() => mode.value === 'register')

function validate(field: FieldName): string | undefined {
  if (field === 'email') {
    if (!form.email.trim()) return 'Introduce tu correo electrónico.'
    if (!EMAIL_PATTERN.test(form.email.trim())) return 'El correo no es válido (ejemplo: nombre@dominio.com).'
  }
  if (field === 'password') {
    if (!form.password) return 'Introduce tu contraseña.'
    if (isRegister.value && form.password.length < PASSWORD_MIN) {
      return `La contraseña debe tener al menos ${PASSWORD_MIN} caracteres.`
    }
  }
  if (field === 'confirm' && isRegister.value && form.confirm !== form.password) {
    return 'Las contraseñas no coinciden.'
  }
  return undefined
}

function check(field: FieldName) {
  const error = validate(field)
  if (error) errors[field] = error
  else delete errors[field]
}

function onInput(field: FieldName) {
  formError.value = ''
  if (submitted.value || errors[field]) check(field)
  if (field === 'password' && isRegister.value && (submitted.value || errors.confirm)) check('confirm')
}

function setMode(next: Mode) {
  if (mode.value === next) return
  mode.value = next
  submitted.value = false
  formError.value = ''
  info.value = ''
  form.password = ''
  form.confirm = ''
  for (const key of Object.keys(errors) as FieldName[]) delete errors[key]
}

async function handleSubmit() {
  if (loading.value || !isConfigured) return
  submitted.value = true
  formError.value = ''
  info.value = ''

  const fields: FieldName[] = isRegister.value ? ['email', 'password', 'confirm'] : ['email', 'password']
  fields.forEach(check)
  const firstInvalid = fields.find((field) => errors[field])
  if (firstInvalid) {
    document.getElementById(`auth-${firstInvalid}`)?.focus()
    return
  }

  loading.value = true
  try {
    const result = isRegister.value
      ? await signUp(form.email, form.password)
      : await signIn(form.email, form.password)

    if (!result.ok) {
      formError.value = result.message
    } else if (result.needsEmailConfirmation) {
      info.value = `Te hemos enviado un correo de confirmación a ${form.email.trim()}. Confírmalo para poder iniciar sesión.`
      setModeKeepInfo('login')
    }
    // Si hay sesión, App.vue muestra el dashboard automáticamente
  } finally {
    loading.value = false
  }
}

function setModeKeepInfo(next: Mode) {
  const message = info.value
  setMode(next)
  info.value = message
}
</script>

<template>
  <main class="auth-page">
    <section class="auth-card">
      <div class="auth-brand">
        <div class="brand-icon"><Zap :size="23" /></div>
        <span>BizFlow</span>
      </div>

      <h1 class="auth-title">{{ isRegister ? 'Crea tu cuenta' : 'Bienvenido de nuevo' }}</h1>
      <p class="auth-subtitle">
        {{ isRegister ? 'Regístrate con tu correo y una contraseña.' : 'Inicia sesión para acceder a tu panel.' }}
      </p>

      <div v-if="!isConfigured" class="auth-alert error" role="alert">
        <AlertCircle :size="16" />
        <span>
          <strong>Supabase no está configurado.</strong> {{ configError }}
        </span>
      </div>

      <div v-if="info" class="auth-alert success" role="status">
        <CheckCircle2 :size="16" />
        <span>{{ info }}</span>
      </div>

      <div v-if="formError" class="auth-alert error" role="alert">
        <AlertCircle :size="16" />
        <span>{{ formError }}</span>
      </div>

      <form class="auth-form" novalidate @submit.prevent="handleSubmit">
        <div :class="['form-field', { invalid: errors.email }]">
          <label for="auth-email">Correo electrónico</label>
          <input
            id="auth-email"
            v-model="form.email"
            type="email"
            autocomplete="email"
            placeholder="nombre@correo.com"
            :aria-invalid="!!errors.email"
            @input="onInput('email')"
            @blur="check('email')"
          />
          <p v-if="errors.email" class="field-error"><AlertCircle :size="13" /> {{ errors.email }}</p>
        </div>

        <div :class="['form-field', { invalid: errors.password }]">
          <label for="auth-password">Contraseña</label>
          <div class="password-wrapper">
            <input
              id="auth-password"
              v-model="form.password"
              :type="showPassword ? 'text' : 'password'"
              :autocomplete="isRegister ? 'new-password' : 'current-password'"
              :placeholder="isRegister ? `Mínimo ${PASSWORD_MIN} caracteres` : 'Tu contraseña'"
              :aria-invalid="!!errors.password"
              @input="onInput('password')"
              @blur="check('password')"
            />
            <button
              type="button"
              class="password-toggle"
              :aria-label="showPassword ? 'Ocultar contraseña' : 'Mostrar contraseña'"
              @click="showPassword = !showPassword"
            >
              <component :is="showPassword ? EyeOff : Eye" :size="17" />
            </button>
          </div>
          <p v-if="errors.password" class="field-error"><AlertCircle :size="13" /> {{ errors.password }}</p>
        </div>

        <div v-if="isRegister" :class="['form-field', { invalid: errors.confirm }]">
          <label for="auth-confirm">Repite la contraseña</label>
          <input
            id="auth-confirm"
            v-model="form.confirm"
            :type="showPassword ? 'text' : 'password'"
            autocomplete="new-password"
            placeholder="Repite la contraseña"
            :aria-invalid="!!errors.confirm"
            @input="onInput('confirm')"
            @blur="check('confirm')"
          />
          <p v-if="errors.confirm" class="field-error"><AlertCircle :size="13" /> {{ errors.confirm }}</p>
        </div>

        <button type="submit" class="primary-button auth-submit" :disabled="loading || !isConfigured">
          <Loader2 v-if="loading" :size="16" class="spin" />
          <span>{{ loading ? 'Procesando…' : isRegister ? 'Crear cuenta' : 'Iniciar sesión' }}</span>
        </button>
      </form>

      <p class="auth-switch">
        <template v-if="isRegister">
          ¿Ya tienes cuenta?
          <button type="button" class="text-button" @click="setMode('login')">Inicia sesión</button>
        </template>
        <template v-else>
          ¿No tienes cuenta?
          <button type="button" class="text-button" @click="setMode('register')">Regístrate</button>
        </template>
      </p>
    </section>
  </main>
</template>
