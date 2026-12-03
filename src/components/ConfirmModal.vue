<script setup lang="ts">
import { Loader2, X } from 'lucide-vue-next'

withDefaults(
  defineProps<{
    title: string
    message: string
    confirmLabel?: string
    danger?: boolean
    busy?: boolean
    /** Si se indica, se muestra un campo de texto (por ejemplo, el motivo de una cancelación) */
    reasonLabel?: string
  }>(),
  { confirmLabel: 'Confirmar' }
)

const reason = defineModel<string>('reason', { default: '' })
const emit = defineEmits<{ confirm: []; close: [] }>()
</script>

<template>
  <Teleport to="body">
    <div class="modal-backdrop confirm-backdrop" @mousedown.self="emit('close')">
      <div class="modal modal-small" role="alertdialog" aria-modal="true" aria-labelledby="confirm-title">
        <header class="modal-header">
          <div>
            <h2 id="confirm-title">{{ title }}</h2>
            <p>{{ message }}</p>
          </div>
          <button type="button" class="icon-button" aria-label="Cerrar" @click="emit('close')"><X :size="18" /></button>
        </header>
        <div v-if="reasonLabel" class="modal-body">
          <div class="form-field">
            <label for="confirm-reason">{{ reasonLabel }}</label>
            <textarea id="confirm-reason" v-model="reason" rows="2" maxlength="300"></textarea>
          </div>
        </div>
        <footer class="modal-footer">
          <button type="button" class="secondary-button" :disabled="busy" @click="emit('close')">Volver</button>
          <button type="button" :class="['primary-button', { danger }]" :disabled="busy" @click="emit('confirm')">
            <Loader2 v-if="busy" :size="15" class="spin" />
            {{ confirmLabel }}
          </button>
        </footer>
      </div>
    </div>
  </Teleport>
</template>
