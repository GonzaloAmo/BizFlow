<script setup lang="ts">
import { onBeforeUnmount, onMounted } from 'vue'
import { AlertCircle, CheckCircle2, X } from 'lucide-vue-next'

const props = withDefaults(
  defineProps<{
    title: string
    message?: string
    duration?: number
    variant?: 'success' | 'error'
  }>(),
  { duration: 4000, variant: 'success' }
)

const emit = defineEmits<{ close: [] }>()

let timer: ReturnType<typeof setTimeout> | undefined

onMounted(() => {
  timer = setTimeout(() => emit('close'), props.duration)
})

onBeforeUnmount(() => clearTimeout(timer))
</script>

<template>
  <div :class="['toast', { error: variant === 'error' }]" :role="variant === 'error' ? 'alert' : 'status'" aria-live="polite">
    <div class="toast-icon">
      <component :is="variant === 'error' ? AlertCircle : CheckCircle2" :size="20" />
    </div>
    <div class="toast-text">
      <strong>{{ title }}</strong>
      <span v-if="message">{{ message }}</span>
    </div>
    <button type="button" class="toast-close" aria-label="Cerrar notificación" @click="emit('close')">
      <X :size="16" />
    </button>
  </div>
</template>
