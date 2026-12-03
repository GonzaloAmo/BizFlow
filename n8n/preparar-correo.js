// BizFlow - Preparar correo (nodo Code de n8n, modo "Run Once for All Items").
// Convierte cada fila reclamada de email_outbox en { id, to_email, subject, html }.
// TODO lo que viene de la base de datos se escapa antes de insertarlo en el HTML.
const esc = (value) =>
  String(value ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');

// Una ÚNICA dirección de correo (misma regla que private.is_valid_email en docs/sql/14). Se vuelve a
// comprobar aquí para que el nodo Gmail nunca reciba comas, punto y coma, espacios ni "Nombre <correo>"
// que pudieran convertirse en varios destinatarios.
const EMAIL_RE = /^[A-Za-z0-9_](?:[A-Za-z0-9._+'-]{0,62}[A-Za-z0-9_+'-])?@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,63}|xn--[A-Za-z0-9-]{1,59})$/;
const isSingleEmail = (value) =>
  typeof value === 'string' && value.length >= 6 && value.length <= 254 &&
  value.split('@')[0].length <= 64 && !value.includes('..') && EMAIL_RE.test(value);

// M-07: solo se admiten los enlaces que genera la base de datos: https (o http://localhost en pruebas),
// sin usuario, parámetros ni fragmentos, y con la forma exacta /cancelar/<token> o /verificar/<token>.
const LINK_RE = (kind) => new RegExp(
  '^(?:https:\\/\\/[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?(?::[0-9]{1,5})?|http:\\/\\/(?:localhost|127\\.0\\.0\\.1)(?::[0-9]{1,5})?)' +
  '(?:\\/[A-Za-z0-9._~-]+)*\\/' + kind + '\\/[A-Za-z0-9_-]{43}$');
const safeUrl = (value, kind) => {
  const url = String(value ?? '');
  return LINK_RE(kind).test(url) ? url : '';
};

const TEMPLATES = {
  clinic_requested: { subject: (p) => `Nueva solicitud de cita – ${p.client_name}`, title: 'Nueva solicitud de cita', intro: 'Un cliente ha solicitado una cita. Está pendiente de confirmación.' },
  clinic_confirmed: { subject: (p) => `Cita confirmada – ${p.client_name}`, title: 'Cita confirmada', intro: 'Se ha confirmado la siguiente cita.' },
  clinic_modified: { subject: (p) => `Cita modificada – ${p.client_name}`, title: 'Cita modificada', intro: 'Se ha modificado la siguiente cita.' },
  clinic_cancelled: { subject: (p) => `Cita cancelada – ${p.client_name}`, title: 'Cita cancelada', intro: 'Se ha cancelado la siguiente cita.' },
  client_received: { subject: (p) => `Hemos recibido tu solicitud de cita – ${p.clinic_name}`, title: 'Solicitud recibida', intro: 'Hemos recibido tu solicitud. Está pendiente de confirmación: la clínica la revisará y te avisará.' },
  client_confirmed: { subject: (p) => `Tu cita está confirmada – ${p.clinic_name}`, title: 'Cita confirmada', intro: 'Tu cita ha sido confirmada.' },
  client_modified: { subject: (p) => `Tu cita ha cambiado – ${p.clinic_name}`, title: 'Cita modificada', intro: 'Se han actualizado los datos de tu cita.' },
  client_cancelled: { subject: (p) => `Tu cita ha sido cancelada – ${p.clinic_name}`, title: 'Cita cancelada', intro: 'Tu cita ha sido cancelada.' },
  client_reminder: { subject: (p) => `Recordatorio de tu cita – ${p.clinic_name}`, title: 'Recordatorio de cita', intro: 'Te recordamos que tienes una cita próximamente.' },
  clinic_new_request: { subject: (p) => `Nueva solicitud – ${p.client_name}`, title: 'Nueva solicitud', intro: 'Se ha registrado una nueva solicitud. Por privacidad, el mensaje y los datos de contacto no se incluyen en este correo: consúltalos en BizFlow.' },
  client_verify: { subject: (p) => `Confirma tu reserva – ${p.clinic_name}`, title: 'Confirma tu reserva', intro: 'Hemos recibido una reserva online con esta dirección de correo. Para que sea válida, confírmala con el botón de abajo. Si no la has hecho tú, ignora este mensaje: caducará sola y no recibirás más correos.' },
};

const row = (label, value) =>
  value
    ? `<tr><td style="padding:6px 0;color:#718096;width:130px;">${esc(label)}</td><td style="padding:6px 0;font-weight:600;">${esc(value)}</td></tr>`
    : '';

return $input.all().map((item) => {
  const { id, kind, to_email } = item.json;
  const p = item.json.payload || {};
  const t = TEMPLATES[kind];
  if (!isSingleEmail(to_email)) {
    // Destinatario vacío: el nodo Gmail falla, se registra el error y la fila no se envía
    return { json: { id, to_email: '', subject: '', html: '', error_text: 'Destinatario no válido' } };
  }
  if (!t) {
    // Tipo desconocido: se deja el destinatario vacío para que el envío falle y quede registrado (se reintenta y, tras 5 fallos, pasa a «failed»)
    return { json: { id, to_email: '', subject: '', html: '', error_text: `Tipo de correo desconocido: ${kind}` } };
  }

  const cancelUrl = safeUrl(p.cancel_url, 'cancelar');
  const verifyUrl = safeUrl(p.verify_url, 'verificar');
  if (kind === 'client_verify' && !verifyUrl) {
    return { json: { id, to_email: '', subject: '', html: '', error_text: 'Falta el enlace de verificación' } };
  }
  const verifyBlock = kind === 'client_verify'
    ? `<p style="margin:24px 0 8px;">Tienes ${esc(p.verify_minutes ?? 30)} minutos${p.verify_deadline_text ? ' (hasta las ' + esc(p.verify_deadline_text) + ')' : ''} para confirmarla:</p>
         <p><a href="${esc(verifyUrl)}" style="display:inline-block;background:#20a58a;color:#ffffff;text-decoration:none;padding:12px 20px;border-radius:8px;font-weight:600;">Confirmar mi reserva</a></p>`
    : '';
  const isClient = String(kind).startsWith('client_');
  const cancelBlock =
    isClient && cancelUrl
      ? `<p style="margin:24px 0 8px;">¿No puedes asistir? Puedes cancelar tu cita hasta ${esc(p.cancel_deadline_hours ?? 24)} horas antes:</p>
         <p><a href="${esc(cancelUrl)}" style="display:inline-block;background:#527df0;color:#ffffff;text-decoration:none;padding:12px 20px;border-radius:8px;font-weight:600;">Cancelar mi cita</a></p>`
      : '';
  const contact = isClient
    ? `<p style="margin-top:24px;color:#718096;font-size:13px;">${esc(p.clinic_name)}${p.clinic_address ? ' · ' + esc(p.clinic_address) : ''}${p.clinic_phone ? ' · Tel. ' + esc(p.clinic_phone) : ''}</p>`
    : '';

  const html = `
<div style="font-family:Arial,sans-serif;max-width:600px;margin:0 auto;color:#333;background:#ffffff;padding:24px;">
  <div style="background:#171923;padding:22px;border-radius:10px 10px 0 0;">
    <h1 style="color:#ffffff;margin:0;font-size:22px;">${esc(p.clinic_name || 'BizFlow')}</h1>
    <p style="color:#a0aec0;margin:8px 0 0;">${esc(t.title)}</p>
  </div>
  <div style="border:1px solid #e2e8f0;border-top:0;padding:24px;border-radius:0 0 10px 10px;">
    <p style="margin-top:0;">${esc(t.intro)}</p>
    <table style="width:100%;border-collapse:collapse;font-size:14px;">
      ${isClient ? '' : row('Cliente', p.client_name)}
      ${isClient ? '' : row('Teléfono', p.client_phone)}
      ${row('Servicio', p.service_name)}
      ${row('Profesional', p.professional_name)}
      ${row('Fecha', p.date_text)}
      ${row('Hora', p.time_text)}
      ${row('Duración', p.duration_minutes ? p.duration_minutes + ' min' : '')}
      ${kind.endsWith('_cancelled') ? row('Cancelada por', p.cancelled_by === 'client' ? 'el cliente' : 'la clínica') : ''}
      ${kind.endsWith('_cancelled') ? row('Motivo', p.cancel_reason) : ''}
    </table>
    ${verifyBlock}
    ${cancelBlock}
    ${contact}
  </div>
</div>`;

  return { json: { id, to_email, subject: t.subject(p), html } };
});
