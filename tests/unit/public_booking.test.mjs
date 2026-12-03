// A-02 / M-01 / M-04: manejador real de la Edge Function public-booking con un rpc simulado
// (el límite de frecuencia replica la semántica de public_rate_limit) y verificadores de CAPTCHA falsos.
import { check, summary } from './lib.mjs'
import { createHandler, trustedClientIp, turnstileVerifier } from '../../supabase/functions/public-booking/index.ts'

function makeRpc() {
  const counts = new Map()
  const calls = []
  const rpc = async (fn, args) => {
    calls.push(fn)
    if (fn === 'public_rate_limit') {
      const n = (counts.get(args.p_key) ?? 0) + 1
      if (n > args.p_max) return { data: false, error: null }
      counts.set(args.p_key, n)
      return { data: true, error: null }
    }
    if (fn === 'public_create_booking') return { data: { ok: true, needs_verification: true }, error: null }
    return { data: { ok: true, found: true }, error: null }
  }
  return { rpc, calls, counts }
}
const goodCaptcha = async (t) => ({ ok: t === 'pass' })
let n = 0
const bookBody = (extra = {}) => ({
  action: 'book', slug: 'clinica-a', service_id: '11111111-1111-1111-1111-111111111111', starts_at: '2027-01-05T10:00:00Z',
  first_name: 'Ana', last_name: 'P', phone: '600123123', email: `u${n++}@example.com`, website: '', elapsed_ms: 9000,
  captcha_token: 'pass', ...extra
})
const req = (body, headers = {}) => new Request('http://fn/', { method: 'POST', headers: { 'content-type': 'application/json', ...headers }, body: JSON.stringify(body) })
async function run(h, body, headers) { const r = await h(req(body, headers)); return { status: r.status, body: await r.json() } }

// ---- CAPTCHA verificado en el servidor ----
{
  const { rpc, calls } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: null })
  let r = await run(h, bookBody({ captcha_token: '' }))
  check('A-02: reserva sin token CAPTCHA rechazada (403) sin llamar a la BD', r.status === 403 && r.body.code === 'captcha' && !calls.includes('public_create_booking'), JSON.stringify(r))
  r = await run(h, bookBody({ captcha_token: 'fake' }))
  check('A-02: token CAPTCHA falso rechazado por el servidor', r.status === 403 && !calls.includes('public_create_booking'))
  r = await run(h, bookBody({ captcha_token: 'x'.repeat(2049) }))
  check('A-02: token CAPTCHA demasiado largo rechazado', r.status === 403)
  r = await run(h, bookBody())
  check('A-02: con token válido se crea la reserva', r.status === 200 && r.body.ok === true && calls.includes('public_create_booking'))
}
{
  const { rpc, calls } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: null, trustedIpHeader: null })
  const r = await run(h, bookBody())
  check('A-02: sin secreto de CAPTCHA configurado, las reservas fallan cerrado (503)', r.status === 503 && !calls.includes('public_create_booking'))
}
{
  const { rpc, calls } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: async () => { throw new Error('caído') }, trustedIpHeader: null })
  const r = await run(h, bookBody())
  check('A-02: si el verificador falla, no se reserva', r.status === 500 && !calls.includes('public_create_booking'))
}
{
  const { rpc } = makeRpc()
  const h = createHandler({ rpc, salt: '', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: null })
  const r = await run(h, { action: 'clinic', slug: 'clinica-a' })
  check('M-01: sin RATE_LIMIT_SALT la función no atiende (503)', r.status === 503)
}

// ---- Verificador Turnstile (siteverify simulado) ----
{
  const fake = (payload, ok = true) => async (url, init) => {
    fake.last = { url, body: String(init.body) }
    return new Response(JSON.stringify(payload), { status: ok ? 200 : 500 })
  }
  let f = fake({ success: true, action: 'book', hostname: 'citas.example' })
  let v = turnstileVerifier('secreto', { allowedHostnames: ['citas.example'], expectedAction: 'book', fetchImpl: f })
  check('Turnstile: éxito con acción y dominio esperados', (await v('tok', null)).ok === true && fake.last.url === 'https://challenges.cloudflare.com/turnstile/v0/siteverify' && fake.last.body.includes('secret=secreto') && !fake.last.body.includes('remoteip'))
  v = turnstileVerifier('secreto', { allowedHostnames: [], expectedAction: 'book', fetchImpl: fake({ success: true, action: 'book', hostname: 'x' }) })
  await v('tok', '203.0.113.9')
  check('Turnstile: envía remoteip solo si hay IP de confianza', fake.last.body.includes('remoteip=203.0.113.9'))
  v = turnstileVerifier('s', { allowedHostnames: [], expectedAction: 'book', fetchImpl: fake({ success: false, 'error-codes': ['timeout-or-duplicate'] }) })
  check('Turnstile: token reutilizado rechazado', (await v('tok', null)).ok === false)
  v = turnstileVerifier('s', { allowedHostnames: [], expectedAction: 'book', fetchImpl: fake({ success: true, action: 'login', hostname: 'x' }) })
  check('Turnstile: acción distinta rechazada', (await v('tok', null)).ok === false)
  v = turnstileVerifier('s', { allowedHostnames: ['citas.example'], expectedAction: 'book', fetchImpl: fake({ success: true, action: 'book', hostname: 'evil.example' }) })
  check('Turnstile: dominio no permitido rechazado', (await v('tok', null)).ok === false)
  v = turnstileVerifier('s', { allowedHostnames: [], expectedAction: 'book', fetchImpl: fake({}, false) })
  check('Turnstile: error HTTP de Cloudflare = rechazo', (await v('tok', null)).ok === false)
  v = turnstileVerifier('s', { allowedHostnames: [], expectedAction: 'book', fetchImpl: async () => { throw new Error('red') } })
  check('Turnstile: error de red = rechazo', (await v('tok', null)).ok === false)
  v = turnstileVerifier('s', { allowedHostnames: [], expectedAction: 'book', timeoutMs: 50, fetchImpl: (u, i) => new Promise((_, rej) => i.signal.addEventListener('abort', () => rej(new Error('abort')))) })
  check('Turnstile: tiempo de espera agotado = rechazo', (await v('tok', null)).ok === false)
}

// ---- M-01: IP solo desde la cabecera de confianza ----
{
  const mk = (h) => new Request('http://x/', { headers: h })
  check('M-01: sin cabecera configurada no se confía en x-forwarded-for', trustedClientIp(mk({ 'x-forwarded-for': '1.2.3.4' }), null) === null)
  check('M-01: sin cabecera configurada no se confía en cf-connecting-ip', trustedClientIp(mk({ 'cf-connecting-ip': '1.2.3.4' }), null) === null)
  check('M-01: cabecera configurada con IP válida', trustedClientIp(mk({ 'x-real-client': '198.51.100.7' }), 'x-real-client') === '198.51.100.7')
  check('M-01: IPv6 válida', trustedClientIp(mk({ 'x-real-client': '2001:db8::1' }), 'x-real-client') === '2001:db8::1')
  check('M-01: una lista en la cabecera de confianza no se acepta', trustedClientIp(mk({ 'x-real-client': '1.1.1.1, 2.2.2.2' }), 'x-real-client') === null)
  check('M-01: un valor que no es IP no se acepta', trustedClientIp(mk({ 'x-real-client': 'hola' }), 'x-real-client') === null && trustedClientIp(mk({ 'x-real-client': '999.1.1.1' }), 'x-real-client') === null)
}
{
  // Sin IP de confianza: rotar x-forwarded-for NO elude el límite (cubo por clínica)
  const { rpc } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: null })
  const st = []
  for (let i = 0; i < 25; i++) st.push((await run(h, bookBody(), { 'x-forwarded-for': `10.0.0.${i}, 9.9.9.9`, 'cf-connecting-ip': `10.1.0.${i}` })).status)
  check('M-01: rotando x-forwarded-for y cf-connecting-ip se aplica el límite conservador (20/10 min por clínica)', st.filter((s) => s === 200).length === 20 && st.slice(20).every((s) => s === 429), st.join(','))
}
{
  const { rpc } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: 'x-real-client' })
  let st = []
  for (let i = 0; i < 7; i++) st.push((await run(h, bookBody(), { 'x-real-client': '198.51.100.7', 'x-forwarded-for': `10.0.0.${i}` })).status)
  check('M-01: con IP de confianza, 5 reservas/10 min por IP aunque cambie x-forwarded-for', st.join(',') === '200,200,200,200,200,429,429', st.join(','))
  st = []
  for (let i = 0; i < 3; i++) st.push((await run(h, bookBody(), { 'x-real-client': `198.51.100.${20 + i}` })).status)
  check('M-01: otra IP de confianza tiene su propio límite', st.every((s) => s === 200), st.join(','))
}
{
  // Límite por persona: alias del mismo buzón cuentan juntos
  const { rpc } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: 'x-real-client' })
  const st = []
  const emails = ['victima@gmail.com', 'v.i.c.t.i.m.a@gmail.com', 'victima+1@googlemail.com', 'Victima+spam@gmail.com']
  for (let i = 0; i < emails.length; i++) st.push((await run(h, bookBody({ email: emails[i] }), { 'x-real-client': `203.0.113.${i}` })).status)
  check('A-02: el límite por correo (3/h) no se elude con alias de Gmail', st.join(',') === '200,200,200,429', st.join(','))
}

// ---- Revisión final: sin resolver CAPTCHAs no se pueden agotar cupos ajenos ----
{
  const { rpc } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: null })
  for (let i = 0; i < 60; i++) await run(h, bookBody({ captcha_token: 'basura', email: 'victima@gmail.com' }))
  let r = await run(h, bookBody())
  check('Revisión: 60 reservas con CAPTCHA falso no agotan el cupo compartido de la clínica', r.status === 200, JSON.stringify(r))
  r = await run(h, bookBody({ email: 'v.i.c.t.i.m.a+x@gmail.com' }))
  check('Revisión: ni el cupo por correo de la víctima', r.status === 200, JSON.stringify(r))
}
{
  // Tokens inventados no pueden bloquear la verificación de un token real (sin cubo global)
  const { rpc } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: null })
  for (let i = 0; i < 400; i++) await run(h, { action: 'verify', token: String(i).padStart(43, 'Z') })
  for (let i = 0; i < 700; i++) await run(h, { action: 'verify_info', token: String(i).padStart(43, 'Y') })
  const a = await run(h, { action: 'verify_info', token: 'R'.repeat(43) })
  const b = await run(h, { action: 'verify', token: 'R'.repeat(43) })
  check('Revisión: inundar con tokens inventados no impide verificar un token real', a.status === 200 && b.status === 200, `${a.status} ${b.status}`)
}

// ---- M-04: correos maliciosos rechazados antes de la BD ----
{
  const { rpc, calls } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: null })
  const bad = ['a,victim@x.com', 'a;b@x.com', 'Ana <ana@x.com>', '"x"<v@x.com>', 'ana@x.com otro@y.com', 'ana@x.com\nbcc:z@y.com']
  let all = true
  for (const e of bad) { const r = await run(h, bookBody({ email: e })); all = all && r.status === 400 && r.body.code === 'invalid' }
  check('M-04: la función rechaza correos con varios destinatarios o formato con nombre', all && !calls.includes('public_create_booking'))
  const r = await run(h, bookBody({ email: "O'Brien+citas@Example.ie" }))
  check('M-04: un correo válido poco habitual se acepta', r.status === 200)
}

// ---- Verificación y tokens ----
{
  const { rpc, calls } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: null })
  let r = await run(h, { action: 'verify', token: 'corto' })
  check('A-02: token de verificación con formato inválido rechazado sin llamar a la BD', r.status === 404 && !calls.includes('public_verify_booking'))
  r = await run(h, { action: 'verify', token: 'A'.repeat(43) })
  check('A-02: verify llama a public_verify_booking', r.status === 200 && calls.includes('public_verify_booking'))
  r = await run(h, { action: 'verify_info', token: 'A'.repeat(43) })
  check('A-02: verify_info llama a public_verify_info', r.status === 200 && calls.includes('public_verify_info'))
  const st = []
  for (let i = 0; i < 7; i++) st.push((await run(h, { action: 'verify', token: 'B'.repeat(43) })).status)
  check('A-02: sin IP de confianza, máximo 5 intentos de verificar por token cada 10 min', st.filter((s) => s === 429).length >= 1, st.join(','))
}
// ---- B-02: fechas imposibles → 400 (antes llegaban a la BD y daban 500, o se movían de día) ----
{
  const { rpc, calls } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: null })
  const avail = (from, to) => run(h, { action: 'availability', slug: 'clinica-a', service_id: '11111111-1111-1111-1111-111111111111', from, to })
  for (const [from, to] of [['2026-02-31', '2026-03-05'], ['2026-02-01', '2026-02-30'], ['2027-02-29', '2027-03-01'], ['2026-13-01', '2026-13-02'], ['2026-04-31', '2026-05-01']]) {
    const n0 = calls.filter((c) => c === 'public_availability').length
    const r = await avail(from, to)
    check(`B-02: disponibilidad con fecha imposible ${from}/${to} → 400 sin llamar a la BD`, r.status === 400 && calls.filter((c) => c === 'public_availability').length === n0, JSON.stringify(r))
  }
  let r = await avail('2028-02-29', '2028-03-01')
  check('B-02: 29 de febrero de un año bisiesto es válido', r.status === 200 && calls.includes('public_availability'))
  for (const s of ['2026-02-31T10:00:00Z', '2026-02-30T10:00:00+01:00', '2026-06-31T09:00:00.000Z', '2026-12-08 10:00', 'mañana', '2026-12-08T25:00:00Z', '2026-12-08T10:00:00']) {
    const before = calls.filter((c) => c === 'public_create_booking').length
    r = await run(h, bookBody({ starts_at: s }))
    check(`B-02: hora de reserva no válida «${s}» → 400 sin reservar`, r.status === 400 && calls.filter((c) => c === 'public_create_booking').length === before, JSON.stringify(r))
  }
  r = await run(h, bookBody({ starts_at: '2026-12-08T09:00:00+00:00' }))
  check('B-02: el formato que envía la aplicación sigue aceptándose', r.status === 200 && r.body.ok === true, JSON.stringify(r))
}

// ---- B-03: el cuerpo se lee con tope (sin content-length, flujo infinito) ----
{
  const { rpc } = makeRpc()
  const h = createHandler({ rpc, salt: 's', allowedOrigins: [], verifyCaptcha: goodCaptcha, trustedIpHeader: null })
  let pulled = 0
  const endless = new ReadableStream({ pull: (ctrl) => new Promise((res) => setTimeout(() => { pulled++; ctrl.enqueue(new TextEncoder().encode('{"a":"' + 'x'.repeat(1000))); res() }, 1)) })
  const request = new Request('http://fn/', { method: 'POST', headers: { 'content-type': 'application/json' }, body: endless, duplex: 'half' })
  const r = await Promise.race([h(request).then((x) => x.status), new Promise((res) => setTimeout(() => res('colgado'), 3000))])
  check('B-03: cuerpo sin content-length e infinito → 413 sin leerlo entero', r === 413 && pulled < 20, `${r} (trozos leídos: ${pulled})`)
}
summary()
process.exit(process.exitCode ?? 0)   // por si un flujo infinito quedara abierto
