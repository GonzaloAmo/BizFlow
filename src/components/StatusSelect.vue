<script setup lang="ts">
import { onBeforeUnmount, ref, watch, type Component } from 'vue'
import { Clock3, CheckCircle2, XCircle, ChevronDown, Check } from 'lucide-vue-next'
import { REQUEST_STATUSES, type RequestStatus } from '../types/request'

const props = defineProps<{
  modelValue: RequestStatus
  /** Nombre del cliente, solo para el texto accesible */
  label?: string
}>()

const emit = defineEmits<{
  'update:modelValue': [status: RequestStatus]
}>()

const icons: Record<RequestStatus, Component> = {
  Pendiente: Clock3,
  Contactado: CheckCircle2,
  Cerrado: XCircle
}

const MENU_HEIGHT = 140

const open = ref(false)
const trigger = ref<HTMLButtonElement | null>(null)
const menu = ref<HTMLElement | null>(null)
const position = ref({ top: 0, left: 0 })

function place() {
  const rect = trigger.value?.getBoundingClientRect()
  if (!rect) return
  const fitsBelow = window.innerHeight - rect.bottom > MENU_HEIGHT + 8
  position.value = {
    top: fitsBelow ? rect.bottom + 6 : rect.top - MENU_HEIGHT - 6,
    left: Math.min(rect.left, window.innerWidth - 176)
  }
}

function close() {
  open.value = false
}

function toggle() {
  if (!open.value) place()
  open.value = !open.value
}

function select(status: RequestStatus) {
  if (status !== props.modelValue) emit('update:modelValue', status)
  close()
  trigger.value?.focus()
}

function onPointerDown(event: PointerEvent) {
  const target = event.target as Node
  if (!menu.value?.contains(target) && !trigger.value?.contains(target)) close()
}

function onKeydown(event: KeyboardEvent) {
  if (event.key === 'Escape') {
    close()
    trigger.value?.focus()
  }
}

function addListeners() {
  document.addEventListener('pointerdown', onPointerDown)
  document.addEventListener('keydown', onKeydown)
  window.addEventListener('resize', place)
  window.addEventListener('scroll', place, true)
}

function removeListeners() {
  document.removeEventListener('pointerdown', onPointerDown)
  document.removeEventListener('keydown', onKeydown)
  window.removeEventListener('resize', place)
  window.removeEventListener('scroll', place, true)
}

watch(open, (isOpen) => (isOpen ? addListeners() : removeListeners()))

onBeforeUnmount(removeListeners)
</script>

<template>
  <button
    ref="trigger"
    type="button"
    :class="['status', 'status-trigger', modelValue.toLowerCase()]"
    aria-haspopup="listbox"
    :aria-expanded="open"
    :aria-label="`Estado ${modelValue}${label ? ' de ' + label : ''}. Cambiar estado`"
    @click="toggle"
  >
    <component :is="icons[modelValue]" :size="14" />
    {{ modelValue }}
    <ChevronDown :size="13" :class="['status-chevron', { open }]" />
  </button>

  <Teleport to="body">
    <ul
      v-if="open"
      ref="menu"
      class="status-menu"
      role="listbox"
      :style="{ top: position.top + 'px', left: position.left + 'px' }"
    >
      <li v-for="status in REQUEST_STATUSES" :key="status" role="none">
        <button
          type="button"
          role="option"
          :aria-selected="status === modelValue"
          :class="['status-option', status.toLowerCase(), { selected: status === modelValue }]"
          @click="select(status)"
        >
          <span class="status-option-icon">
            <component :is="icons[status]" :size="14" />
          </span>
          {{ status }}
          <Check v-if="status === modelValue" :size="14" class="status-check" />
        </button>
      </li>
    </ul>
  </Teleport>
</template>
