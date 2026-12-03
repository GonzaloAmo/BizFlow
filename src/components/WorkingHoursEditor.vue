<script setup lang="ts">
import { ref, watch } from 'vue'
import { Loader2, Plus, Trash2 } from 'lucide-vue-next'
import { WEEKDAY_NAMES, hhmmToMinutes, minutesToHHMM } from '../lib/dates'
import type { WorkingHour } from '../types/clinic'

const props = defineProps<{ modelValue: WorkingHour[]; saving?: boolean; error?: string; hint?: string }>()
const emit = defineEmits<{ save: [hours: WorkingHour[]] }>()

interface Row { start: string; end: string }
const rows = ref<Record<number, Row[]>>({})
const localError = ref('')

function fromProps() {
  const map: Record<number, Row[]> = {}
  for (let d = 1; d <= 7; d++) map[d] = []
  for (const h of props.modelValue) map[h.weekday].push({ start: minutesToHHMM(h.start_minute), end: minutesToHHMM(h.end_minute) })
  rows.value = map
}
watch(() => props.modelValue, fromProps, { immediate: true })

function add(day: number) {
  const last = rows.value[day].at(-1)
  rows.value[day].push(last ? { start: last.end, end: '' } : { start: '09:00', end: '14:00' })
}

function submit() {
  localError.value = ''
  const out: WorkingHour[] = []
  for (let d = 1; d <= 7; d++) {
    const parsed: [number, number][] = []
    for (const r of rows.value[d]) {
      const s = hhmmToMinutes(r.start)
      const e = hhmmToMinutes(r.end)
      if (s === null || e === null) return void (localError.value = `${WEEKDAY_NAMES[d - 1]}: indica horas válidas.`)
      if (e <= s) return void (localError.value = `${WEEKDAY_NAMES[d - 1]}: la hora de fin debe ser posterior a la de inicio.`)
      if (s % 15 || e % 15) return void (localError.value = `${WEEKDAY_NAMES[d - 1]}: usa horas en múltiplos de 15 minutos.`)
      parsed.push([s, e])
    }
    parsed.sort((a, b) => a[0] - b[0])
    for (let i = 1; i < parsed.length; i++) {
      if (parsed[i][0] < parsed[i - 1][1]) return void (localError.value = `${WEEKDAY_NAMES[d - 1]}: los tramos se solapan.`)
    }
    for (const [s, e] of parsed) out.push({ weekday: d, start_minute: s, end_minute: e })
  }
  emit('save', out)
}
</script>

<template>
  <div class="hours-editor">
    <p v-if="hint" class="hint">{{ hint }}</p>
    <div v-for="d in 7" :key="d" class="hours-day">
      <strong>{{ WEEKDAY_NAMES[d - 1] }}</strong>
      <div class="hours-rows">
        <p v-if="!rows[d]?.length" class="hint">No trabaja</p>
        <div v-for="(r, i) in rows[d]" :key="i" class="hours-row">
          <input v-model="r.start" type="time" step="900" :aria-label="`${WEEKDAY_NAMES[d - 1]} inicio`" />
          <span>a</span>
          <input v-model="r.end" type="time" step="900" :aria-label="`${WEEKDAY_NAMES[d - 1]} fin`" />
          <button type="button" class="icon-button" :aria-label="`Quitar tramo del ${WEEKDAY_NAMES[d - 1]}`" @click="rows[d].splice(i, 1)"><Trash2 :size="15" /></button>
        </div>
        <button type="button" class="text-button" @click="add(d)"><Plus :size="13" /> Añadir tramo</button>
      </div>
    </div>
    <p v-if="localError || error" class="field-error" role="alert">{{ localError || error }}</p>
    <button type="button" class="primary-button" :disabled="saving" @click="submit">
      <Loader2 v-if="saving" :size="15" class="spin" /> Guardar horario
    </button>
  </div>
</template>
