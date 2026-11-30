
<script setup lang="ts">
import {
  LayoutDashboard,
  Inbox,
  Users,
  CalendarDays,
  Settings,
  HelpCircle,
  LogOut,
  Zap
} from 'lucide-vue-next'

defineProps<{
  /** Número de solicitudes pendientes */
  pendingCount?: number
  /** Correo del usuario con sesión iniciada */
  userEmail?: string
}>()

defineEmits<{ logout: [] }>()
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
      <div class="workspace-avatar">F</div>
      <div>
        <strong>FisioSalud</strong>
        <small>Espacio de trabajo</small>
      </div>
    </div>

    <span class="menu-label">MENÚ PRINCIPAL</span>

    <nav class="navigation">
      <a href="#" class="nav-link active">
        <LayoutDashboard :size="19" />
        <span>Dashboard</span>
      </a>

      <a href="#" class="nav-link">
        <Inbox :size="19" />
        <span>Solicitudes</span>
        <span v-if="pendingCount" class="nav-count">{{ pendingCount }}</span>
      </a>

      <a href="#" class="nav-link">
        <Users :size="19" />
        <span>Clientes</span>
      </a>

      <a href="#" class="nav-link">
        <CalendarDays :size="19" />
        <span>Calendario</span>
      </a>
    </nav>

    <div class="sidebar-bottom">
      <a href="#" class="nav-link">
        <HelpCircle :size="19" />
        <span>Ayuda</span>
      </a>
      <a href="#" class="nav-link">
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
