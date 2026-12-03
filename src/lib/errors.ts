interface DbErrorLike {
  code?: string
  message?: string
  name?: string
}

/**
 * Convierte un error de Supabase en un mensaje legible. Los errores de negocio de las funciones SQL
 * (códigos BZ001/BZ002) ya vienen redactados para el usuario y se muestran tal cual.
 */
export function describeDbError(error: unknown, fallback = 'No se ha podido completar la operación.'): string {
  const e = (error ?? {}) as DbErrorLike
  if (e.code === 'BZ001' || e.code === 'BZ002' || e.code === '22023') {
    return e.message || fallback
  }
  switch (e.code) {
    case '42501':
      return 'No tienes permiso para realizar esta operación.'
    case '23505':
      return 'Ya existe un registro con esos datos.'
    case '23503':
      return 'No se puede completar porque hay datos relacionados (por ejemplo, citas).'
    case '23514':
    case '23502':
    case '22P02':
      return 'Algún dato no es válido. Revisa el formulario.'
    case '23P01':
      return 'Ese horario acaba de ser ocupado. Elige otro.'
    case 'P0002':
      return 'No se ha encontrado el registro.'
    case 'PGRST116':
      return 'No se ha encontrado el registro o no tienes permiso para verlo.'
  }
  if (e.name === 'TypeError' || /fetch|network/i.test(e.message ?? '')) {
    return 'No se pudo conectar con el servidor. Comprueba tu conexión.'
  }
  return fallback
}

/** Registra el error técnico en consola (sin datos personales) */
export function logDbError(context: string, error: unknown): void {
  const e = (error ?? {}) as DbErrorLike
  console.error(context, e.code ?? '', e.message ?? '')
}
