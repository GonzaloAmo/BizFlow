<script setup lang="ts">
import { nextTick, onBeforeUnmount, onMounted, reactive, ref } from 'vue'
import { X, ChevronDown, AlertCircle } from 'lucide-vue-next'
import { SERVICES, type NewRequestInput } from '../types/request'

const props = defineProps<{
  /** true mientras se guarda en Supabase */
  saving?: boolean
  /** Error devuelto al intentar guardar */
  submitError?: string
}>()

const emit = defineEmits<{
  close: []
  submit: [payload: NewRequestInput]
}>()

/** No se puede cerrar mientras se está guardando */
function requestClose() {
  if (!props.saving) emit('close')
}

type FieldName = 'name' | 'email' | 'phone'
type FormErrors = Partial<Record<FieldName, string>>

const MESSAGE_MAX = 500
const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/

const form = reactive<NewRequestInput>({
  name: '',
  email: '',
  phone: '',
  service: 'Fisioterapia',
  message: ''
})

const errors = reactive<FormErrors>({})
const submitted = ref(false)

const dialog = ref<HTMLElement | null>(null)
const nameInput = ref<HTMLInputElement | null>(null)
let previouslyFocused: HTMLElement | null = null

function validateField(field: FieldName): string | undefined {
  const value = form[field].trim()

  if (field === 'name') {
    if (!value) return 'Introduce el nombre y apellidos.'
    if (value.split(/\s+/).length < 2) return 'Indica nombre y apellidos.'
  }

  if (field === 'email') {
    if (!value) return 'Introduce un correo electrónico.'
    if (!EMAIL_PATTERN.test(value)) return 'El correo no es válido (ejemplo: nombre@dominio.com).'
  }

  if (field === 'phone' && value) {
    const digits = value.replace(/\D/g, '')
    if (!/^\+?[\d\s().-]+$/.test(value) || digits.length < 9 || digits.length > 15) {
      return 'El teléfono debe tener entre 9 y 15 dígitos.'
    }
  }

  return undefined
}

function checkField(field: FieldName) {
  const error = validateField(field)
  if (error) errors[field] = error
  else delete errors[field]
}

/** Una vez enviado el formulario, los errores se corrigen en vivo mientras se escribe. */
function onInput(field: FieldName) {
  if (submitted.value || errors[field]) checkField(field)
}

function handleSubmit() {
  if (props.saving) return
  submitted.value = true
  const fields: FieldName[] = ['name', 'email', 'phone']
  fields.forEach(checkField)

  const firstInvalid = fields.find((field) => errors[field])
  if (firstInvalid) {
    document.getElementById(`request-${firstInvalid}`)?.focus()
    return
  }

  emit('submit', { ...form })
}

function onKeydown(event: KeyboardEvent) {
  if (event.key === 'Escape') {
    requestClose()
    return
  }

  // Mantiene el foco dentro del modal
  if (event.key === 'Tab' && dialog.value) {
    const focusable = dialog.value.querySelectorAll<HTMLElement>(
      'button:not([disabled]), input, select, textarea, [href]'
    )
    const first = focusable[0]
    const last = focusable[focusable.length - 1]
    if (!first || !last) return

    if (event.shiftKey && document.activeElement === first) {
      event.preventDefault()
      last.focus()
    } else if (!event.shiftKey && document.activeElement === last) {
      event.preventDefault()
      first.focus()
    }
  }
}

onMounted(() => {
  previouslyFocused = document.activeElement as HTMLElement | null
  document.body.style.overflow = 'hidden'
  document.addEventListener('keydown', onKeydown)
  nextTick(() => nameInput.value?.focus())
})

onBeforeUnmount(() => {
  document.body.style.overflow = ''
  document.removeEventListener('keydown', onKeydown)
  previouslyFocused?.focus()
})
</script>

<template>
  <Teleport to="body">
    <div class="modal-backdrop" @mousedown.self="requestClose()">
      <div
        ref="dialog"
        class="modal"
        role="dialog"
        aria-modal="true"
        aria-labelledby="new-request-title"
      >
        <header class="modal-header">
          <div>
            <h2 id="new-request-title">Nueva solicitud</h2>
            <p>Registra la solicitud de un cliente. Se guardará como pendiente.</p>
          </div>
          <button type="button" class="icon-button" aria-label="Cerrar" @click="requestClose()">
            <X :size="18" />
          </button>
        </header>

        <form class="modal-form" novalidate @submit.prevent="handleSubmit">
          <div class="modal-body">
            <div v-if="submitError" class="auth-alert error" role="alert">
              <AlertCircle :size="16" />
              <span>{{ submitError }}</span>
            </div>

            <div :class="['form-field', { invalid: errors.name }]">
              <label for="request-name">Nombre y apellidos <span class="required">*</span></label>
              <input
                id="request-name"
                ref="nameInput"
                v-model="form.name"
                type="text"
                autocomplete="name"
                placeholder="Ej. Laura Martínez"
                :aria-invalid="!!errors.name"
                :aria-describedby="errors.name ? 'request-name-error' : undefined"
                @input="onInput('name')"
                @blur="checkField('name')"
              />
              <p v-if="errors.name" id="request-name-error" class="field-error">
                <AlertCircle :size="13" /> {{ errors.name }}
              </p>
            </div>

            <div class="form-row">
              <div :class="['form-field', { invalid: errors.email }]">
                <label for="request-email">Correo electrónico <span class="required">*</span></label>
                <input
                  id="request-email"
                  v-model="form.email"
                  type="email"
                  autocomplete="email"
                  placeholder="nombre@correo.com"
                  :aria-invalid="!!errors.email"
                  :aria-describedby="errors.email ? 'request-email-error' : undefined"
                  @input="onInput('email')"
                  @blur="checkField('email')"
                />
                <p v-if="errors.email" id="request-email-error" class="field-error">
                  <AlertCircle :size="13" /> {{ errors.email }}
                </p>
              </div>

              <div :class="['form-field', { invalid: errors.phone }]">
                <label for="request-phone">Teléfono <span class="optional">(opcional)</span></label>
                <input
                  id="request-phone"
                  v-model="form.phone"
                  type="tel"
                  autocomplete="tel"
                  placeholder="+34 600 000 000"
                  :aria-invalid="!!errors.phone"
                  :aria-describedby="errors.phone ? 'request-phone-error' : undefined"
                  @input="onInput('phone')"
                  @blur="checkField('phone')"
                />
                <p v-if="errors.phone" id="request-phone-error" class="field-error">
                  <AlertCircle :size="13" /> {{ errors.phone }}
                </p>
              </div>
            </div>

            <div class="form-field">
              <label for="request-service">Servicio solicitado</label>
              <div class="select-wrapper">
                <select id="request-service" v-model="form.service">
                  <option v-for="service in SERVICES" :key="service" :value="service">
                    {{ service }}
                  </option>
                </select>
                <ChevronDown :size="16" class="select-icon" />
              </div>
            </div>

            <div class="form-field">
              <label for="request-message">Mensaje o descripción <span class="optional">(opcional)</span></label>
              <textarea
                id="request-message"
                v-model="form.message"
                rows="4"
                :maxlength="MESSAGE_MAX"
                placeholder="Describe brevemente el motivo de la consulta…"
              ></textarea>
              <small class="char-count">{{ form.message.length }}/{{ MESSAGE_MAX }}</small>
            </div>
          </div>

          <footer class="modal-footer">
            <button type="button" class="secondary-button" :disabled="saving" @click="requestClose()">Cancelar</button>
            <button type="submit" class="primary-button" :disabled="saving">
              {{ saving ? 'Guardando…' : 'Guardar solicitud' }}
            </button>
          </footer>
        </form>
      </div>
    </div>
  </Teleport>
</template>
