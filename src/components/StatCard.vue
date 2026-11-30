
<script setup lang="ts">
import type { Component } from 'vue'

defineProps<{
  title: string
  value: string
  change: string
  description: string
  icon: Component
  positive?: boolean
}>()
</script>

<template>
  <article class="stat-card">
    <div class="stat-top">
      <span>{{ title }}</span>
      <div class="stat-icon">
        <component :is="icon" :size="20" />
      </div>
    </div>

    <div class="stat-value">{{ value }}</div>

    <div class="stat-footer">
      <span :class="positive ? 'positive' : 'neutral'">
        {{ change }}
      </span>
      <span>{{ description }}</span>
    </div>
  </article>
</template>
