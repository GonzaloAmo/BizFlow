import { FunctionsHttpError } from '@supabase/supabase-js'
import { supabase } from '../lib/supabase'

export interface RequestAnalysis {
  summary: string
  priority: 'Baja' | 'Media' | 'Alta'
  category: string
  reason: string
  suggested_reply: string
}

interface AnalyzeRequestResponse {
  success: boolean
  analysis: RequestAnalysis
  /** true si el análisis ya estaba guardado y no se ha llamado a Gemini */
  cached?: boolean
  error?: string
}

/** Mensaje legible a partir del error de la Edge Function (el servidor responde { error }). */
async function describeFunctionError(error: unknown): Promise<string> {
  if (error instanceof FunctionsHttpError) {
    const status = error.context instanceof Response ? error.context.status : undefined
    if (status === 401) return 'Tu sesión ha caducado. Cierra sesión y vuelve a entrar.'

    try {
      const body = (await (error.context as Response).json()) as { error?: unknown }
      if (typeof body.error === 'string' && body.error.length <= 200) return body.error
    } catch {
      // El cuerpo no era JSON: se usa el mensaje genérico
    }
  }
  return 'No se ha podido conectar con el servicio de análisis IA.'
}

/**
 * Pide el análisis de una solicitud. Solo se envía el id: la Edge Function identifica al usuario
 * por su token, comprueba que la solicitud es suya, lee sus datos, llama a Gemini y guarda el
 * análisis en request_analyses. El navegador no envía (ni puede falsear) el contenido a analizar.
 */
export async function analyzeRequest(requestId: string): Promise<RequestAnalysis> {
  if (!supabase) {
    throw new Error('No se ha podido conectar con Supabase.')
  }

  const { data, error } = await supabase.functions.invoke<AnalyzeRequestResponse>(
    'analyze-request',
    { body: { request_id: requestId } }
  )

  if (error) {
    console.error('Error al llamar a la Edge Function:', error)
    throw new Error(await describeFunctionError(error))
  }

  if (!data?.success || !data.analysis) {
    throw new Error(data?.error || 'La IA no ha devuelto un análisis válido.')
  }

  return data.analysis
}
