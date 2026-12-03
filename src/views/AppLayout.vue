<script setup lang="ts">
import { computed, defineAsyncComponent } from 'vue'
import { Loader2, AlertCircle } from 'lucide-vue-next'
import Sidebar from '../components/Sidebar.vue'
import NotificationsPanel from '../components/NotificationsPanel.vue'
import ToastNotification from '../components/ToastNotification.vue'
import Dashboard from './Dashboard.vue'
import { useAuth } from '../composables/useAuth'
import { useClinic } from '../composables/useClinic'
import { useRequests } from '../composables/useRequests'
import { useRoute, type ViewName } from '../composables/useRoute'
import { useToast } from '../composables/useToast'

const AppointmentsView = defineAsyncComponent(() => import('./AppointmentsView.vue'))
const ClientsView = defineAsyncComponent(() => import('./ClientsView.vue'))
const ProfessionalsView = defineAsyncComponent(() => import('./ProfessionalsView.vue'))
const ServicesView = defineAsyncComponent(() => import('./ServicesView.vue'))
const StatsView = defineAsyncComponent(() => import('./StatsView.vue'))
const SettingsView = defineAsyncComponent(() => import('./SettingsView.vue'))

const { user, signOut } = useAuth()
const { clinic, isAdmin, loading, loadError, load } = useClinic()
const { requests } = useRequests()
const { view, navigate } = useRoute()
const { toast, clearToast } = useToast()

const pending = computed(() => requests.value.filter((r) => r.status === 'Pendiente').length)

const ADMIN_ONLY: ViewName[] = ['professionals', 'services', 'stats', 'settings']
const current = computed<ViewName>(() => (!isAdmin.value && ADMIN_ONLY.includes(view.value) ? 'dashboard' : view.value))
</script>

<template>
  <div class="app-layout">
    <Sidebar
      :pending-count="pending"
      :user-email="user?.email"
      :clinic-name="clinic?.name"
      :active="current"
      :is-admin="isAdmin"
      @logout="signOut"
      @navigate="navigate"
    />

    <main class="main-content">
      <div class="app-toolbar"><NotificationsPanel /></div>

      <div v-if="loadError" class="empty-state error-state" role="alert">
        <AlertCircle :size="18" /> {{ loadError }}
        <button type="button" class="text-button" @click="load">Reintentar</button>
      </div>
      <div v-else-if="loading && !clinic" class="auth-loading" role="status"><Loader2 :size="28" class="spin" /></div>
      <template v-else>
        <Dashboard v-if="current === 'dashboard'" mode="overview" />
        <Dashboard v-else-if="current === 'requests'" mode="requests" />
        <AppointmentsView v-else-if="current === 'appointments'" />
        <ClientsView v-else-if="current === 'clients'" />
        <ProfessionalsView v-else-if="current === 'professionals'" />
        <ServicesView v-else-if="current === 'services'" />
        <StatsView v-else-if="current === 'stats'" />
        <SettingsView v-else-if="current === 'settings'" />
      </template>
    </main>

    <Transition name="toast">
      <ToastNotification
        v-if="toast"
        :key="toast.id"
        :title="toast.title"
        :variant="toast.variant"
        :message="toast.message"
        @close="clearToast"
      />
    </Transition>
  </div>
</template>
