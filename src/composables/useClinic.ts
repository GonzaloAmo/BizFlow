import { computed, effectScope, ref, watch } from 'vue'
import { supabase } from '../lib/supabase'
import { describeDbError, logDbError } from '../lib/errors'
import { useAuth } from './useAuth'
import type { Clinic, ClinicSettings, MemberRole } from '../types/clinic'

const { user } = useAuth()

const clinic = ref<Clinic | null>(null)
const settings = ref<ClinicSettings | null>(null)
const role = ref<MemberRole | null>(null)
const loading = ref(false)
const loaded = ref(false)
const loadError = ref('')
let loadToken = 0

function reset() {
  loadToken++
  clinic.value = null
  settings.value = null
  role.value = null
  loaded.value = false
  loading.value = false
  loadError.value = ''
}

async function load(): Promise<void> {
  const client = supabase
  const userId = user.value?.id
  if (!client || !userId) return

  const token = ++loadToken
  loading.value = true
  loadError.value = ''

  try {
    const { data, error } = await client
      .from('clinic_members')
      .select('role, clinic:clinics(*)')
      .eq('user_id', userId)
      .eq('active', true)
      .order('created_at')
    if (error) throw error
    if (token !== loadToken) return

    type Row = { role: MemberRole; clinic: Clinic | Clinic[] | null }
    const rows = ((data ?? []) as unknown as Row[]).map((row) => ({
      role: row.role,
      clinic: Array.isArray(row.clinic) ? row.clinic[0] : row.clinic
    }))
    // Prioriza a quien administra/atiende una clínica sobre el acceso como profesional
    const chosen = rows.find((r) => r.clinic && r.role !== 'professional') ?? rows.find((r) => r.clinic)

    if (!chosen?.clinic) {
      clinic.value = null
      settings.value = null
      role.value = null
    } else {
      const { data: cs, error: csError } = await client
        .from('clinic_settings')
        .select('*')
        .eq('clinic_id', chosen.clinic.id)
        .single()
      if (csError) throw csError
      if (token !== loadToken) return
      clinic.value = chosen.clinic
      settings.value = cs as ClinicSettings
      role.value = chosen.role
    }
    loaded.value = true
  } catch (error) {
    if (token !== loadToken) return
    logDbError('Error al cargar la clínica:', error)
    loadError.value = describeDbError(error, 'No se ha podido cargar tu clínica.')
  } finally {
    if (token === loadToken) loading.value = false
  }
}

async function createClinic(name: string, slug: string): Promise<string | null> {
  if (!supabase) return 'No se ha podido conectar con Supabase.'
  const { error } = await supabase.rpc('create_clinic', { p_name: name, p_slug: slug.trim() || null })
  if (error) {
    logDbError('Error al crear la clínica:', error)
    return describeDbError(error, 'No se ha podido crear la clínica.')
  }
  await load()
  return null
}

async function updateClinic(patch: Partial<Omit<Clinic, 'id'>>): Promise<string | null> {
  if (!supabase || !clinic.value) return 'No hay clínica activa.'
  const { data, error } = await supabase.from('clinics').update(patch).eq('id', clinic.value.id).select().single()
  if (error) {
    logDbError('Error al guardar la clínica:', error)
    return describeDbError(error, 'No se han podido guardar los datos.')
  }
  clinic.value = data as Clinic
  return null
}

async function updateSettings(patch: Partial<Omit<ClinicSettings, 'clinic_id'>>): Promise<string | null> {
  if (!supabase || !clinic.value) return 'No hay clínica activa.'
  const { data, error } = await supabase
    .from('clinic_settings')
    .update(patch)
    .eq('clinic_id', clinic.value.id)
    .select()
    .single()
  if (error) {
    logDbError('Error al guardar la configuración:', error)
    return describeDbError(error, 'No se ha podido guardar la configuración.')
  }
  settings.value = data as ClinicSettings
  return null
}

// El almacén vive en un scope propio para que el watcher sobreviva al desmontaje de las vistas
effectScope(true).run(() => {
  watch(
    () => user.value?.id,
    (id) => {
      reset()
      if (id) void load()
    },
    { immediate: true }
  )
})

export function useClinic() {
  return {
    clinic,
    settings,
    role,
    loading,
    loaded,
    loadError,
    clinicId: computed(() => clinic.value?.id ?? null),
    timezone: computed(() => clinic.value?.timezone ?? 'Europe/Madrid'),
    isAdmin: computed(() => role.value === 'admin'),
    canManageAppointments: computed(() => role.value === 'admin' || role.value === 'receptionist'),
    load,
    createClinic,
    updateClinic,
    updateSettings
  }
}
