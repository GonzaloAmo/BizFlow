<script setup lang="ts">
import { computed } from 'vue'
import { Loader2 } from 'lucide-vue-next'
import AppLayout from './views/AppLayout.vue'
import AuthView from './views/AuthView.vue'
import OnboardingView from './views/OnboardingView.vue'
import PublicBookingView from './views/PublicBookingView.vue'
import PublicCancelView from './views/PublicCancelView.vue'
import PublicVerifyView from './views/PublicVerifyView.vue'
import { useAuth } from './composables/useAuth'
import { useClinic } from './composables/useClinic'

// Rutas públicas (sin sesión): /reservas/<slug>, /cancelar/<token> y /verificar/<token> (también bajo /reservas/)
const path = window.location.pathname.replace(/\/+$/, '')
const cancelMatch = /^\/(?:reservas\/)?cancelar\/([A-Za-z0-9_-]{20,64})$/.exec(path)
const verifyMatch = /^\/(?:reservas\/)?verificar\/([A-Za-z0-9_-]{43})$/.exec(path)
const bookingMatch = /^\/reservas\/([a-z0-9][a-z0-9-]{1,58}[a-z0-9])$/.exec(path)
const isPublic = !!cancelMatch || !!bookingMatch || !!verifyMatch

const { user, initialized, init } = useAuth()
const { clinic, loaded, loading } = useClinic()

// Recupera la sesión guardada al cargar la página (no hace falta en las páginas públicas)
if (!isPublic) init()

const needsClinic = computed(() => loaded.value && !clinic.value)
const clinicLoading = computed(() => !loaded.value)
</script>

<template>
  <PublicCancelView v-if="cancelMatch" :token="cancelMatch[1]" />
  <PublicVerifyView v-else-if="verifyMatch" :token="verifyMatch[1]" />
  <PublicBookingView v-else-if="bookingMatch" :slug="bookingMatch[1]" />
  <div v-else-if="!initialized" class="auth-loading" role="status" aria-label="Cargando">
    <Loader2 :size="28" class="spin" />
  </div>
  <template v-else-if="user">
    <div v-if="clinicLoading && loading" class="auth-loading" role="status" aria-label="Cargando">
      <Loader2 :size="28" class="spin" />
    </div>
    <OnboardingView v-else-if="needsClinic" />
    <AppLayout v-else />
  </template>
  <AuthView v-else />
</template>
