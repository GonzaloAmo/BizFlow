<script setup lang="ts">
import { computed, type Component } from 'vue'
import {
  LayoutDashboard,
  Inbox,
  Users,
  CalendarDays,
  Stethoscope,
  ClipboardList,
  BarChart3,
  Settings,
  LogOut,
  Zap
} from 'lucide-vue-next'
import type { ViewName } from '../composables/useRoute'

const props = defineProps<{
  /** Número de solicitudes pendientes */
  pendingCount?: number
  /** Correo del usuario con sesión iniciada */
  userEmail?: string
  clinicName?: string
  active: ViewName
  isAdmin: boolean
}>()

defineEmits<{ logout: []; navigate: [view: ViewName] }>()

interface NavItem {
  view: ViewName
  label: string
  icon: Component
  adminOnly?: boolean
}

const main: NavItem[] = [
  { view: 'dashboard', label: 'Dashboard', icon: LayoutDashboard },
  { view: 'requests', label: 'Solicitudes', icon: Inbox },
  { view: 'appointments', label: 'Citas', icon: CalendarDays },
  { view: 'clients', label: 'Clientes', icon: Users },
  { view: 'professionals', label: 'Profesionales', icon: Stethoscope, adminOnly: true },
  { view: 'services', label: 'Servicios', icon: ClipboardList, adminOnly: true },
  { view: 'stats', label: 'Estadísticas', icon: BarChart3, adminOnly: true }
]

const items = computed(() => main.filter((i) => !i.adminOnly || props.isAdmin))
const initial = computed(() => (props.clinicName ?? 'B').charAt(0).toUpperCase())
</script>

<template>
  <aside class="sidebar">
    <div class="brand">
      <div class="brand-icon">
        <Zap :size="23" />
      </div>
      <span>BizFlow</span>
    </div>

    <div class="workspace">
      <div class="workspace-avatar">{{ initial }}</div>
      <div>
        <strong :title="clinicName">{{ clinicName || 'Mi clínica' }}</strong>
        <small>Espacio de trabajo</small>
      </div>
    </div>

    <span class="menu-label">MENÚ PRINCIPAL</span>

    <nav class="navigation" aria-label="Navegación principal">
      <a
        v-for="item in items"
        :key="item.view"
        :href="`#/${item.view}`"
        :class="['nav-link', { active: active === item.view }]"
        :aria-current="active === item.view ? 'page' : undefined"
      >
        <component :is="item.icon" :size="19" />
        <span>{{ item.label }}</span>
        <span v-if="item.view === 'requests' && pendingCount" class="nav-count">{{ pendingCount }}</span>
      </a>
    </nav>

    <div class="sidebar-bottom">
      <a
        v-if="isAdmin"
        href="#/settings"
        :class="['nav-link', { active: active === 'settings' }]"
        :aria-current="active === 'settings' ? 'page' : undefined"
      >
        <Settings :size="19" />
        <span>Configuración</span>
      </a>

      <button type="button" class="nav-link logout-link" @click="$emit('logout')">
        <LogOut :size="19" />
        <span>Cerrar sesión</span>
      </button>

      <div class="user-profile">
        <div class="user-avatar">{{ (userEmail ?? '?').charAt(0).toUpperCase() }}</div>
        <div class="user-info">
          <strong>Mi cuenta</strong>
          <small :title="userEmail">{{ userEmail }}</small>
        </div>
      </div>
    </div>
  </aside>
</template>
