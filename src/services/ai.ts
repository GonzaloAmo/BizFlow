
import { supabase } from '../lib/supabase'

export interface RequestAnalysis {
  summary: string
  priority: 'Baja' | 'Media' | 'Alta'
  category: string
  reason: string
  suggested_reply: string
}

interface AnalyzeRequestInput {
  id: string
  name: string
  service: string
  message: string
}

interface AnalyzeRequestResponse {
  success: boolean
  analysis: RequestAnalysis
  error?: string
}

export async function analyzeRequest(
  request: AnalyzeRequestInput
): Promise<RequestAnalysis> {
  if (!supabase) {
    throw new Error('No se ha podido conectar con Supabase.')
  }

  if (!request.message || request.message.trim().length < 3) {
    throw new Error('La solicitud no contiene un mensaje suficiente para analizar.')
  }

  const { data: userData, error: userError } =
    await supabase.auth.getUser()

  if (userError || !userData.user) {
    throw new Error('No se ha podido identificar al usuario autenticado.')
  }

  const { data, error } = await supabase.functions.invoke<AnalyzeRequestResponse>(
    'analyze-request',
    {
      body: {
        first_name: request.name,
        service: request.service,
        message: request.message
      }
    }
  )

  if (error) {
    console.error('Error al llamar a la Edge Function:', error)
    throw new Error('No se ha podido conectar con el servicio de análisis IA.')
  }

  if (!data?.success || !data.analysis) {
    throw new Error(data?.error || 'La IA no ha devuelto un análisis válido.')
  }

  const analysis = data.analysis

  const { error: saveError } = await supabase
    .from('request_analyses')
    .upsert(
      {
        request_id: request.id,
        user_id: userData.user.id,
        summary: analysis.summary,
        priority: analysis.priority,
        category: analysis.category,
        reason: analysis.reason,
        suggested_reply: analysis.suggested_reply,
        analyzed_at: new Date().toISOString()
      },
      {
        onConflict: 'request_id'
      }
    )

  if (saveError) {
    console.error('Error al guardar el análisis:', saveError)
    throw new Error('El análisis se ha realizado, pero no se ha podido guardar en Supabase.')
  }

  return analysis
}
