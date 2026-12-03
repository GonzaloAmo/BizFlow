// M-04: las cuatro implementaciones de la validación de correo (SQL, Edge Function, frontend y n8n)
// dan el mismo resultado con direcciones válidas y maliciosas.
import { readFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { check, summary } from './lib.mjs'
import * as fnEmail from '../../supabase/functions/_shared/email.ts'
import * as feEmail from '../../src/lib/email.ts'

const here = new URL('.', import.meta.url).pathname
const vec = JSON.parse(readFileSync(here + 'vectors.json', 'utf8'))
const cases = [...vec.valid.map((e) => [e, true]), ...vec.invalid.map((e) => [e, false])]

// n8n: se extrae isSingleEmail del código real del nodo «Preparar correo»
const code = readFileSync(here + '../../n8n/preparar-correo.js', 'utf8')
const n8nIsSingle = new Function(code.slice(code.indexOf('const EMAIL_RE'), code.indexOf('// M-07: solo se admiten los enlaces')) + '; return isSingleEmail;')()

for (const [name, impl] of [['Edge Function', fnEmail.isValidEmail], ['frontend', feEmail.isValidEmail], ['n8n', n8nIsSingle]]) {
  const wrong = cases.filter(([e, exp]) => impl(e) !== exp).map(([e]) => JSON.stringify(e))
  check(`M-04: ${name} acepta válidas y rechaza maliciosas (${cases.length} casos)`, wrong.length === 0, wrong.join(' | '))
}

// SQL real (PostgreSQL local de pruebas)
const env = { ...process.env, PGHOST: process.env.PGHOST ?? '/tmp/pgt', PGPORT: process.env.PGPORT ?? '5499', PGUSER: process.env.PGUSER ?? 'postgres' }
const db = process.env.EMAIL_TEST_DB ?? 'z_t_security'
try {
  const lit = (s) => "'" + s.replace(/'/g, "''") + "'"
  const sql = `select string_agg(case when private.is_valid_email(e) = x then '' else e end, '') from (values ${cases.map(([e, x]) => `(${lit(e)}, ${x})`).join(',')}) v(e, x)`
  const out = execFileSync('psql', ['-X', '-At', '-d', db, '-c', sql], { env }).toString().trim()
  check('M-04: SQL private.is_valid_email coincide con los mismos vectores', out === '', out)
} catch (e) {
  check('M-04: SQL private.is_valid_email coincide con los mismos vectores', false, 'no se pudo consultar PostgreSQL: ' + e.message)
}

// Clave de límite por persona
check('emailRateKey: alias de Gmail y +etiqueta', fnEmail.emailRateKey('P.e.P.e+1@GoogleMail.com') === 'pepe@gmail.com' && feEmail.emailRateKey('ana+x@ejemplo.es') === 'ana@ejemplo.es')
summary()
