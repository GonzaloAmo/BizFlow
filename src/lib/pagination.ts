// Lectura completa por páginas (auditoría M-05). Supabase/PostgREST corta cada respuesta en su máximo de
// filas (1000 por defecto) aunque se pida más, sin avisar. Aquí se pide primero el recuento exacto y se
// sigue pidiendo por rangos hasta tenerlas todas; si no se puede garantizar, se marca `truncated` para que
// la interfaz lo diga en lugar de mostrar datos incompletos en silencio.

export interface PageError {
  code?: string
  message?: string
}

export interface PageResponse<T> {
  data: T[] | null
  error: PageError | null
  count?: number | null
}

export interface AllRowsResult<T> {
  data: T[]
  error: PageError | null
  /** true si no se han podido traer todas las filas (límite de seguridad o datos cambiando) */
  truncated: boolean
  total: number | null
}

/**
 * @param page   función que pide las filas [from, to] (inclusive); con `withCount` debe pedir también el
 *               recuento exacto (`{ count: 'exact' }`). La consulta debe estar ordenada de forma estable.
 * @param pageSize tamaño solicitado por página (el servidor puede devolver menos: se avanza por lo recibido)
 * @param maxRows  tope de seguridad para no traer volúmenes absurdos en el navegador
 */
export async function fetchAllRows<T extends { id: string }>(
  page: (from: number, to: number, withCount: boolean) => PromiseLike<PageResponse<T>>,
  { pageSize = 1000, maxRows = 20000 }: { pageSize?: number; maxRows?: number } = {}
): Promise<AllRowsResult<T>> {
  const seen = new Set<string>()
  const rows: T[] = []
  let total: number | null = null
  let from = 0
  for (let i = 0; i < 1000; i++) {
    const res = await page(from, from + pageSize - 1, i === 0)
    if (res.error) return { data: rows, error: res.error, truncated: true, total }
    if (i === 0) total = typeof res.count === 'number' ? res.count : null
    const batch = res.data ?? []
    for (const r of batch) {
      if (!seen.has(r.id)) {
        seen.add(r.id)
        rows.push(r)
      }
    }
    from += batch.length
    if (batch.length === 0) break
    if (total !== null && from >= total) break
    if (rows.length >= maxRows) break
  }
  const truncated = rows.length >= maxRows && (total === null || total > rows.length)
    ? true
    : total !== null && rows.length < total
  return { data: rows.slice(0, maxRows), error: null, truncated, total }
}
