import { supabase } from '../lib/supabase'
import { describeDbError, logDbError } from '../lib/errors'
import type { Client } from '../types/clinic'

type Result<T = undefined> = { error: string | null; data?: T }

export async function searchClients(clinicId: string, query: string, limit = 50): Promise<Result<Client[]>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { data, error } = await supabase.rpc('search_clients', { p_clinic: clinicId, p_query: query, p_limit: limit })
  if (error) {
    logDbError('Error al buscar clientes:', error)
    return { error: describeDbError(error, 'No se han podido buscar clientes.') }
  }
  return { error: null, data: (data ?? []) as Client[] }
}

export async function findSimilarClients(
  clinicId: string,
  input: { first: string; last: string; phone: string; email: string }
): Promise<Client[]> {
  if (!supabase) return []
  const { data, error } = await supabase.rpc('find_similar_clients', {
    p_clinic: clinicId,
    p_first: input.first,
    p_last: input.last,
    p_phone: input.phone,
    p_email: input.email
  })
  if (error) {
    logDbError('Error al buscar duplicados:', error)
    return []
  }
  return (data ?? []) as Client[]
}

export interface ClientInput {
  first_name: string
  last_name: string
  phone: string | null
  email: string | null
  notes: string | null
}

export async function saveClient(clinicId: string, input: ClientInput, id?: string): Promise<Result<Client>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const query = id
    ? supabase.from('clients').update(input).eq('id', id).select().single()
    : supabase.from('clients').insert({ ...input, clinic_id: clinicId }).select().single()
  const { data, error } = await query
  if (error) {
    logDbError('Error al guardar el cliente:', error)
    return {
      error: error.code === '23505'
        ? 'Ya existe un cliente con ese correo electrónico.'
        : error.code === '23514'
          ? 'Indica al menos un teléfono o un correo electrónico válido.'
          : describeDbError(error, 'No se ha podido guardar el cliente.')
    }
  }
  return { error: null, data: data as Client }
}

export async function clientFromRequest(requestId: string): Promise<Result<string>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { data, error } = await supabase.rpc('request_to_client', { p_request: requestId })
  if (error) {
    logDbError('Error al crear el cliente desde la solicitud:', error)
    return { error: describeDbError(error, 'No se ha podido crear el cliente desde la solicitud.') }
  }
  return { error: null, data: data as string }
}

export async function fetchClient(id: string): Promise<Result<Client>> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { data, error } = await supabase.from('clients').select('*').eq('id', id).maybeSingle()
  if (error) {
    logDbError('Error al cargar el cliente:', error)
    return { error: describeDbError(error, 'No se ha podido cargar el cliente.') }
  }
  if (!data) return { error: 'No se ha encontrado el cliente.' }
  return { error: null, data: data as Client }
}

// --- Privacidad (auditoría M-06). Solo administradores; la base de datos lo comprueba. ---

async function privacyRpc(fn: string, args: Record<string, unknown>, fallback: string): Promise<Result> {
  if (!supabase) return { error: 'No se ha podido conectar con Supabase.' }
  const { error } = await supabase.rpc(fn, args)
  if (error) {
    logDbError(`Error en ${fn}:`, error)
    return { error: describeDbError(error, fallback) }
  }
  return { error: null }
}

/** Anonimiza al cliente: conserva sus citas (agenda y estadísticas) sin datos que lo identifiquen. Irreversible. */
export const anonymizeClient = (id: string, reason: string | null) =>
  privacyRpc('anonymize_client', { p_client: id, p_reason: reason }, 'No se ha podido anonimizar el cliente.')

/** Elimina un cliente sin citas (y anonimiza sus solicitudes). Con citas hay que anonimizarlo. */
export const deleteClient = (id: string, reason: string | null) =>
  privacyRpc('delete_client', { p_client: id, p_reason: reason }, 'No se ha podido eliminar el cliente.')

/** Activa o quita la conservación de datos (impide anonimizar o eliminar mientras esté activa). */
export const setClientRetentionHold = (id: string, hold: boolean, reason: string | null) =>
  privacyRpc('set_client_retention_hold', { p_client: id, p_hold: hold, p_reason: reason }, 'No se ha podido actualizar la conservación.')
