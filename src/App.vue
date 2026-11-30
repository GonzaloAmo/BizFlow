<script setup lang="ts">
import { Loader2 } from 'lucide-vue-next'
import Dashboard from './views/Dashboard.vue'
import AuthView from './views/AuthView.vue'
import { useAuth } from './composables/useAuth'

const { user, initialized, init } = useAuth()

// Recupera la sesión guardada al cargar la página
init()
</script>

<template>
  <div v-if="!initialized" class="auth-loading" role="status" aria-label="Cargando">
    <Loader2 :size="28" class="spin" />
  </div>
  <Dashboard v-else-if="user" />
  <AuthView v-else />
</template>
