import { computed, effectScope, ref, watch } from 'vue'
import { supabase } from '../lib/supabase'
import { describeDbError, logDbError } from '../lib/errors'
import { useClinic } from './useClinic'
import type {
  Professional,
  Service,
  TimeOff,
  TimeOffKind,
  WorkingHour,
  ProfessionalWorkingHour
} from '../types/clinic'

/**
 * Catálogo de la clínica activa: profesionales, servicios, horarios y ausencias.
 * Un único almacén compartido por todas las vistas. La seguridad real está en RLS.
 */
const { clinicId } = useClinic()

const professionals = ref<Professional[]>([])
const services = ref<Service[]>([])
const serviceLinks = ref<Record<string, string[]>>({})
const professionalHours = ref<Record<string, WorkingHour[]>>({})
const clinicHours = ref<WorkingHour[]>([])
const timeOff = ref<TimeOff[]>([])
const loading = ref(false)
const loaded = ref(false)
const loadError = ref('')
let loadToken = 0

function reset() {
  loadToken++
  professionals.value = []
  services.value = []
  serviceLinks.value = {}
  professionalHours.value = {}
  clinicHours.value = []
  timeOff.value = []
  loaded.value = false
  loading.value = false
  loadError.value = ''
}

async function load(): Promise<void> {
  const client = supabase
  const id = clinicId.value
  if (!client || !id) return
  const token = ++loadToken
  loading.value = true
  loadError.value = ''

  try {
    const [pros, svcs, links, hours, cHours, off] = await Promise.all([
      client.from('professionals').select('*').eq('clinic_id', id).order('first_name').order('last_name'),
      client.from('services').select('*').eq('clinic_id', id).order('name'),
      client.from('professional_services').select('professional_id, service_id').eq('clinic_id', id),
      client.from('professional_working_hours').select('*').eq('clinic_id', id).order('weekday').order('start_minute'),
      client.from('clinic_working_hours').select('*').eq('clinic_id', id).order('weekday').order('start_minute'),
      client.from('time_off').select('*').eq('clinic_id', id).order('starts_at', { ascending: false })
    ])
    for (const r of [pros, svcs, links, hours, cHours, off]) if (r.error) throw r.error
    if (token !== loadToken) return

    professionals.value = pros.data as Professional[]
    services.value = (svcs.data as Service[]).map((s) => ({ ...s, price: Number(s.price) }))

    const linkMap: Record<string, string[]> = {}
    for (const row of links.data as { professional_id: string; service_id: string }[]) {
      ;(linkMap[row.professional_id] ??= []).push(row.service_id)
    }
    serviceLinks.value = linkMap

    const hourMap: Record<string, WorkingHour[]> = {}
    for (const row of hours.data as ProfessionalWorkingHour[]) {
      ;(hourMap[row.professional_id] ??= []).push(row)
    }
    professionalHours.value = hourMap
    clinicHours.value = cHours.data as WorkingHour[]
    timeOff.value = off.data as TimeOff[]
    loaded.value = true
  } catch (error) {
    if (token !== loadToken) return
    logDbError('Error al cargar el catálogo:', error)
    loadError.value = describeDbError(error, 'No se han podido cargar los datos de la clínica.')
  } finally {
    if (token === loadToken) loading.value = false
  }
}

type ProfessionalInput = Pick<Professional, 'first_name' | 'last_name' | 'email' | 'phone' | 'specialty' | 'color' | 'active'>

async function saveProfessional(input: ProfessionalInput, id?: string): Promise<{ error: string | null; professional?: Professional }> {
  if (!supabase || !clinicId.value) return { error: 'No hay clínica activa.' }
  const query = id
    ? supabase.from('professionals').update(input).eq('id', id).select().single()
    : supabase.from('professionals').insert({ ...input, clinic_id: clinicId.value }).select().single()
  const { data, error } = await query
  if (error) {
    logDbError('Error al guardar el profesional:', error)
    return { error: describeDbError(error, 'No se ha podido guardar el profesional.') }
  }
  const saved = data as Professional
  professionals.value = [...professionals.value.filter((p) => p.id !== saved.id), saved].sort((a, b) =>
    `${a.first_name} ${a.last_name}`.localeCompare(`${b.first_name} ${b.last_name}`, 'es')
  )
  return { error: null, professional: saved }
}

async function setProfessionalServices(professionalId: string, serviceIds: string[]): Promise<string | null> {
  if (!supabase || !clinicId.value) return 'No hay clínica activa.'
  const current = new Set(serviceLinks.value[professionalId] ?? [])
  const next = new Set(serviceIds)
  const toAdd = [...next].filter((s) => !current.has(s))
  const toRemove = [...current].filter((s) => !next.has(s))

  if (toAdd.length) {
    const { error } = await supabase
      .from('professional_services')
      .insert(toAdd.map((service_id) => ({ clinic_id: clinicId.value, professional_id: professionalId, service_id })))
    if (error) {
      logDbError('Error al asignar servicios:', error)
      return describeDbError(error, 'No se han podido asignar los servicios.')
    }
  }
  if (toRemove.length) {
    const { error } = await supabase
      .from('professional_services')
      .delete()
      .eq('professional_id', professionalId)
      .in('service_id', toRemove)
    if (error) {
      logDbError('Error al quitar servicios:', error)
      return describeDbError(error, 'No se han podido quitar los servicios.')
    }
  }
  serviceLinks.value = { ...serviceLinks.value, [professionalId]: [...next] }
  return null
}

type ServiceInput = Pick<Service, 'name' | 'description' | 'duration_minutes' | 'price' | 'active'>

async function saveService(input: ServiceInput, id?: string): Promise<{ error: string | null }> {
  if (!supabase || !clinicId.value) return { error: 'No hay clínica activa.' }
  const query = id
    ? supabase.from('services').update(input).eq('id', id).select().single()
    : supabase.from('services').insert({ ...input, clinic_id: clinicId.value }).select().single()
  const { data, error } = await query
  if (error) {
    logDbError('Error al guardar el servicio:', error)
    return {
      error: error.code === '23505'
        ? 'Ya existe un servicio con ese nombre.'
        : describeDbError(error, 'No se ha podido guardar el servicio.')
    }
  }
  const saved = { ...(data as Service), price: Number((data as Service).price) }
  services.value = [...services.value.filter((s) => s.id !== saved.id), saved].sort((a, b) => a.name.localeCompare(b.name, 'es'))
  return { error: null }
}

/** Guarda el horario semanal completo (de un profesional o, con null, el general) de forma atómica */
async function saveHours(professionalId: string | null, hours: WorkingHour[]): Promise<string | null> {
  if (!supabase || !clinicId.value) return 'No hay clínica activa.'
  const { error } = await supabase.rpc('replace_working_hours', {
    p_clinic: clinicId.value,
    p_professional: professionalId,
    p_hours: hours.map((h) => ({ weekday: h.weekday, start_minute: h.start_minute, end_minute: h.end_minute }))
  })
  if (error) {
    logDbError('Error al guardar el horario:', error)
    return describeDbError(error, 'No se ha podido guardar el horario.')
  }
  const sorted = [...hours].sort((a, b) => a.weekday - b.weekday || a.start_minute - b.start_minute)
  if (professionalId) professionalHours.value = { ...professionalHours.value, [professionalId]: sorted }
  else clinicHours.value = sorted
  return null
}

interface TimeOffInput {
  professional_id: string | null
  kind: TimeOffKind
  starts_at: string
  ends_at: string
  note: string | null
}

async function addTimeOff(input: TimeOffInput): Promise<string | null> {
  if (!supabase || !clinicId.value) return 'No hay clínica activa.'
  const { data, error } = await supabase
    .from('time_off')
    .insert({ ...input, clinic_id: clinicId.value })
    .select()
    .single()
  if (error) {
    logDbError('Error al registrar la ausencia:', error)
    return describeDbError(error, 'No se ha podido registrar la ausencia.')
  }
  timeOff.value = [data as TimeOff, ...timeOff.value]
  return null
}

async function removeTimeOff(id: string): Promise<string | null> {
  if (!supabase) return 'No hay conexión.'
  const { error } = await supabase.from('time_off').delete().eq('id', id)
  if (error) {
    logDbError('Error al eliminar la ausencia:', error)
    return describeDbError(error, 'No se ha podido eliminar la ausencia.')
  }
  timeOff.value = timeOff.value.filter((t) => t.id !== id)
  return null
}

effectScope(true).run(() => {
  watch(
    clinicId,
    (id) => {
      reset()
      if (id) void load()
    },
    { immediate: true }
  )
})

export function useCatalog() {
  return {
    professionals,
    services,
    serviceLinks,
    professionalHours,
    clinicHours,
    timeOff,
    loading,
    loaded,
    loadError,
    activeProfessionals: computed(() => professionals.value.filter((p) => p.active)),
    activeServices: computed(() => services.value.filter((s) => s.active)),
    professionalById: (id: string | null | undefined) => professionals.value.find((p) => p.id === id),
    serviceById: (id: string | null | undefined) => services.value.find((s) => s.id === id),
    /** Profesionales activos que ofrecen un servicio */
    professionalsForService: (serviceId: string) =>
      professionals.value.filter((p) => p.active && (serviceLinks.value[p.id] ?? []).includes(serviceId)),
    load,
    saveProfessional,
    setProfessionalServices,
    saveService,
    saveHours,
    addTimeOff,
    removeTimeOff
  }
}
