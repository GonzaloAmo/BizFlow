// M-04 / A-02: código real del nodo «Preparar correo» de n8n
import { readFileSync } from 'node:fs'
import { check, summary } from './lib.mjs'

const code = readFileSync(new URL('../../n8n/preparar-correo.js', import.meta.url), 'utf8')
const prepare = (items) => new Function('$input', code)({ all: () => items.map((json) => ({ json })) }).map((x) => x.json)
const payload = { clinic_name: 'Clínica <b>X</b>', service_name: 'Fisio', date_text: 'lunes', time_text: '10:00', verify_url: 'https://citas.example/verificar/' + 'A'.repeat(43), verify_minutes: 30 }

let out = prepare([{ id: 1, kind: 'client_verify', to_email: 'ana@example.com', payload }])[0]
check('n8n: plantilla de verificación con botón y plazo', out.to_email === 'ana@example.com' && out.html.includes('/verificar/') && out.html.includes('30 minutos') && out.subject.startsWith('Confirma tu reserva'))
check('n8n: el contenido se escapa', out.html.includes('Clínica &lt;b&gt;X&lt;/b&gt;') && !out.html.includes('<b>X</b>'))
for (const bad of ['a,victim@x.com', 'ana@x.com; otro@y.com', 'Ana <ana@x.com>', 'ana@x.com\nbcc:z@y.com', '', null]) {
  out = prepare([{ id: 2, kind: 'client_confirmed', to_email: bad, payload }])[0]
  check(`n8n: destinatario malicioso ${JSON.stringify(bad)} → sin destinatario (no se envía)`, out.to_email === '' && out.error_text === 'Destinatario no válido')
}
out = prepare([{ id: 3, kind: 'client_verify', to_email: 'ana@example.com', payload: { ...payload, verify_url: 'javascript:alert(1)' } }])[0]
check('n8n: verificación sin enlace http(s) válido no se envía', out.to_email === '')
out = prepare([{ id: 4, kind: 'desconocido', to_email: 'ana@example.com', payload }])[0]
check('n8n: tipo desconocido no se envía', out.to_email === '')
// M-07: solo enlaces con la forma exacta que genera la base de datos
const T = 'A'.repeat(43)
const linkCases = [
  ['https://citas.example/cancelar/' + T, true], ['https://citas.example/app/cancelar/' + T, true], ['http://localhost:5180/cancelar/' + T, true],
  ['http://evil.example/cancelar/' + T, false], ['https://u@evil.example/cancelar/' + T, false], ['https://evil.example/cancelar/' + T + '?x=1', false],
  ['https://evil.example/x?y=/cancelar/' + T, false], ['https://citas.example/verificar/' + T, false], ['https://citas.example/cancelar/corto', false],
  ['javascript:alert(1)//cancelar/' + T, false], ['https://evil.example/cancelar/' + T + '"onclick="x', false],
]
for (const [u, ok] of linkCases) {
  const html = prepare([{ id: 5, kind: 'client_confirmed', to_email: 'ana@example.com', payload: { ...payload, cancel_url: u } }])[0].html
  check(`n8n: enlace de cancelación ${ok ? 'aceptado' : 'rechazado'}: ${u.slice(0, 48)}`, html.includes('Cancelar mi cita') === ok)
}
out = prepare([{ id: 6, kind: 'client_verify', to_email: 'ana@example.com', payload: { ...payload, verify_url: 'https://citas.example/cancelar/' + T } }])[0]
check('n8n: un enlace de cancelación no sirve como enlace de verificación', out.to_email === '')
// M-07: aviso de nueva solicitud (sustituye al workflow «Nueva solicitud»), sin mensaje ni contacto
out = prepare([{ id: 7, kind: 'clinic_new_request', to_email: 'avisos@clinica.example', payload: { clinic_name: 'Clínica', client_name: 'Ana <i>P</i>', service_name: 'Fisio', date_text: 'lunes', time_text: '10:00' } }])[0]
check('n8n: plantilla de nueva solicitud (escapada y sin enlaces)', out.to_email === 'avisos@clinica.example' && out.subject.startsWith('Nueva solicitud') && out.html.includes('Ana &lt;i&gt;P&lt;/i&gt;') && !out.html.includes('/cancelar/') && out.html.includes('consúltalos en BizFlow'))
// El nodo del workflow exportado contiene exactamente este código y no fija ninguna URL
const wf = JSON.parse(readFileSync(new URL('../../n8n/BizFlow-Correos-de-Citas.json', import.meta.url), 'utf8'))
check('n8n: el workflow exportado usa el mismo código del nodo', wf.nodes.find((n) => n.name === 'Preparar correo').parameters.jsCode === code)
check('n8n: el workflow exportado no pasa URL (la fija la plataforma) ni lleva credenciales', /claim_email_outbox\(10, NULL\)/.test(wf.nodes.find((n) => n.name === 'Reclamar correos').parameters.query) && wf.nodes.every((n) => !n.credentials))
summary()
