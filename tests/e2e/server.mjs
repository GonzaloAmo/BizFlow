// Servidor de pruebas: simula la pasarela de Supabase (REST -> PostgREST real, auth mínima y la Edge
// Function public-booking real llamando a PostgREST con un JWT service_role de PRUEBA, y analyze-request
// real con la identidad del usuario y un Gemini simulado).
import http from 'node:http'
import crypto from 'node:crypto'
import { createHandler } from '../../supabase/functions/public-booking/index.ts'
import { createHandler as createAnalyzeHandler } from '../../supabase/functions/analyze-request/index.ts'
import { createClient } from '@supabase/supabase-js'

const SECRET = 'e2e-test-secret-e2e-test-secret-123456'
const PGREST = 'http://127.0.0.1:3100'
const b64 = (o) => Buffer.from(typeof o === 'string' ? o : JSON.stringify(o)).toString('base64url')
export function mint(claims) {
  const head = b64({ alg: 'HS256', typ: 'JWT' })
  const body = b64({ iat: Math.floor(Date.now() / 1000), exp: Math.floor(Date.now() / 1000) + 3600, aud: 'authenticated', ...claims })
  const sig = crypto.createHmac('sha256', SECRET).update(`${head}.${body}`).digest('base64url')
  return `${head}.${body}.${sig}`
}
const serviceJwt = mint({ role: 'service_role' })

// CAPTCHA de pruebas: solo se acepta el token 'e2e-pass' (el navegador lo obtiene de un widget falso que
// el test sirve en lugar del script de Cloudflare). La IP de confianza viene de una cabecera propia del
// entorno de pruebas; x-forwarded-for se ignora igual que en producción.
const handler = createHandler({
  salt: 'test-salt',
  allowedOrigins: [],
  verifyCaptcha: async (token) => ({ ok: token === 'e2e-pass' }),
  trustedIpHeader: 'x-e2e-client-ip',
  rpc: async (fn, args) => {
    const r = await fetch(`${PGREST}/rpc/${fn}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${serviceJwt}` },
      body: JSON.stringify(args)
    })
    const text = await r.text()
    const data = text ? JSON.parse(text) : null
    if (!r.ok) return { data: null, error: { code: data?.code, message: data?.message } }
    return { data, error: null }
  }
})

// analyze-request real con un Gemini SIMULADO: guarda lo que se le enviaría (para comprobar la
// minimización) y responde un análisis válido. Ninguna llamada sale a Google.
const geminiCalls = []
const analyzeHandler = createAnalyzeHandler({
  env: (n) => ({ SUPABASE_URL: 'http://127.0.0.1:3200', SUPABASE_ANON_KEY: 'e2e-publishable-key', GEMINI_API_KEY: 'e2e-fake-gemini-key' })[n],
  createClient,
  fetch: async (url, init) => {
    geminiCalls.push({ url: String(url), body: JSON.parse(init.body) })
    const analysis = { summary: 'Resumen de prueba', priority: 'Media', category: 'Consulta', reason: 'Prueba', suggested_reply: 'Hola: gracias por escribirnos.' }
    return Response.json({ steps: [{ type: 'model_output', content: [{ type: 'text', text: JSON.stringify(analysis) }] }] })
  }
})

const users = new Map() // id -> email (se rellena desde el test mediante /__test/users)

http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x')
  const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': '*', 'Access-Control-Allow-Methods': '*' }
  if (req.method === 'OPTIONS') { res.writeHead(204, cors); return res.end() }

  const chunks = []
  for await (const c of req) chunks.push(c)
  const body = Buffer.concat(chunks)

  if (url.pathname === '/__test/mint') {
    const claims = JSON.parse(body.toString())
    res.writeHead(200, { ...cors, 'Content-Type': 'application/json' })
    return res.end(JSON.stringify({ token: mint(claims) }))
  }

  if (url.pathname.startsWith('/rest/v1/')) {
    const headers = { ...req.headers }
    delete headers.host
    delete headers['content-length']
    // La "publishable key" de pruebas no es un JWT: la pasarela real la convierte en rol anon
    const auth = headers.authorization ?? ''
    if (auth.startsWith('Bearer ') && auth.split('.').length !== 3) delete headers.authorization
    delete headers.apikey
    const target = PGREST + url.pathname.replace('/rest/v1', '') + url.search
    const r = await fetch(target, { method: req.method, headers, body: ['GET', 'HEAD'].includes(req.method) ? undefined : body })
    const out = Buffer.from(await r.arrayBuffer())
    const h = {}
    r.headers.forEach((v, k) => { if (!['content-encoding', 'transfer-encoding', 'content-length'].includes(k) && !k.startsWith('access-control-')) h[k] = v })
    res.writeHead(r.status, { ...cors, ...h })
    return res.end(out)
  }

  if (url.pathname === '/__test/gemini') {
    res.writeHead(200, { ...cors, 'Content-Type': 'application/json' })
    return res.end(JSON.stringify(geminiCalls))
  }

  if (url.pathname === '/functions/v1/analyze-request') {
    const r = await analyzeHandler(new Request('http://x/fn', { method: req.method, headers: req.headers, body: ['GET', 'HEAD'].includes(req.method) ? undefined : body }))
    const h = { ...cors, 'Content-Type': 'application/json' }
    if (r.headers.get('retry-after')) h['Retry-After'] = r.headers.get('retry-after')
    res.writeHead(r.status, h)
    return res.end(await r.text())
  }

  if (url.pathname === '/functions/v1/public-booking') {
    const r = await handler(new Request('http://x/fn', { method: req.method, headers: req.headers, body: ['GET', 'HEAD'].includes(req.method) ? undefined : body }))
    res.writeHead(r.status, { ...cors, 'Content-Type': 'application/json' })
    return res.end(await r.text())
  }

  if (url.pathname.startsWith('/auth/v1/')) {
    const token = (req.headers.authorization ?? '').replace('Bearer ', '')
    let claims = {}
    try { claims = JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString()) } catch {}
    const user = { id: claims.sub, aud: 'authenticated', role: 'authenticated', email: claims.email, app_metadata: {}, user_metadata: {}, created_at: new Date().toISOString() }
    res.writeHead(200, { ...cors, 'Content-Type': 'application/json' })
    if (url.pathname.endsWith('/user')) return res.end(JSON.stringify(user))
    return res.end(JSON.stringify({ access_token: token, refresh_token: 'r', token_type: 'bearer', expires_in: 3600, expires_at: claims.exp, user }))
  }

  res.writeHead(404, cors)
  res.end('not found')
}).listen(3200, '127.0.0.1', () => console.log('test gateway on 3200'))
