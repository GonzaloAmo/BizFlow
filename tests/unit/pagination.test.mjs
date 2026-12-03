// M-05: lectura completa por páginas (src/lib/pagination.ts) contra un servidor simulado con límite de filas
import { check, summary } from './lib.mjs'
import { fetchAllRows } from '../../src/lib/pagination.ts'

const make = (n) => Array.from({ length: n }, (_, i) => ({ id: `r${String(i).padStart(5, '0')}` }))
// Servidor tipo PostgREST: aplica su máximo aunque se pidan más filas; devuelve el recuento si se pide
function server(rows, maxRows, opts = {}) {
  let calls = 0
  const page = async (from, to, withCount) => {
    calls++
    if (opts.failAt === calls) return { data: null, error: { code: 'XX', message: 'fallo' } }
    const end = Math.min(to, from + maxRows - 1)
    return { data: rows.slice(from, end + 1), error: null, count: withCount && !opts.noCount ? rows.length : null }
  }
  return { page, calls: () => calls }
}

let s = server(make(2500), 1000)
let r = await fetchAllRows(s.page)
check('M-05: 2500 filas con máximo de 1000 por respuesta → se leen todas', r.data.length === 2500 && !r.truncated && r.total === 2500 && s.calls() === 3)
s = server(make(2500), 300)
r = await fetchAllRows(s.page)
check('M-05: si el servidor corta en 300 (menos de lo pedido) se siguen pidiendo páginas', r.data.length === 2500 && !r.truncated)
s = server(make(999), 1000)
r = await fetchAllRows(s.page)
check('M-05: menos de una página → una sola petición', r.data.length === 999 && s.calls() === 1)
s = server(make(0), 1000)
r = await fetchAllRows(s.page)
check('M-05: sin filas', r.data.length === 0 && !r.truncated)
s = server(make(1000), 1000)
r = await fetchAllRows(s.page)
check('M-05: exactamente 1000 filas → no se pierde ni se pide de más', r.data.length === 1000 && s.calls() === 1 && !r.truncated)
s = server(make(30000), 1000)
r = await fetchAllRows(s.page, { maxRows: 20000 })
check('M-05: por encima del tope de seguridad se marca como incompleto (no en silencio)', r.data.length === 20000 && r.truncated === true)
s = server(make(2500), 1000, { failAt: 2 })
r = await fetchAllRows(s.page)
check('M-05: un error a mitad se informa y se marca incompleto', r.error !== null && r.truncated === true)
s = server(make(2500), 1000, { noCount: true })
r = await fetchAllRows(s.page)
check('M-05: sin recuento, se sigue hasta una página vacía', r.data.length === 2500)
// Datos que cambian entre páginas: duplicados eliminados y recuento no alcanzado → incompleto
const rows = make(1500)
let calls = 0
r = await fetchAllRows(async (from, to, withCount) => {
  calls++
  if (calls === 2) return { data: rows.slice(from - 10, from - 10 + 1000), error: null, count: null } // desplazamiento
  return { data: rows.slice(from, Math.min(to, from + 999) + 1), error: null, count: withCount ? 1500 : null }
})
check('M-05: filas repetidas entre páginas no se duplican', new Set(r.data.map((x) => x.id)).size === r.data.length)
summary()
