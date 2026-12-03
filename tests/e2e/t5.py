from common import *
import concurrent.futures, re

errors = []
SLUG = 'clinica-aurora'
uidA = sql("select id from auth.users where email='a@test.dev'")
clinicA = sql("select id from clinics")
svcId = sql("select id from services where name='Fisioterapia general'")
tokA = user_token(uidA, 'a@test.dev')
CAPTCHA = 'e2e-pass'

# Widget de Turnstile falso: sustituye al script de Cloudflare (sin red en las pruebas) y entrega el
# token de pruebas. La verificación real del token la hace la Edge Function en el servidor.
FAKE_TURNSTILE = """window.turnstile = {
  render(el, o) { const d = document.createElement('div'); d.className = 'fake-turnstile'; d.textContent = 'verificación ok';
    el.appendChild(d); setTimeout(() => o.callback('e2e-pass'), 50); return 'w1'; },
  reset() {}, remove() {} };"""

# A-01: antes de habilitar el correo la página pública no está disponible
code, r = api('POST', '/functions/v1/public-booking', None, {'action': 'clinic', 'slug': SLUG}, {'x-e2e-client-ip': '3.3.3.3'})
check('A-01/A-02: sin envío de correo habilitado la reserva online no está disponible', r.get('found') is False, str(r)[:100])
# Operación de plataforma (como propietario de la base de datos, igual que desde el SQL Editor)
sql(f"select private.platform_set_clinic_email('{clinicA}', true, 200, 1000, 'e2e')")

def book(slug, svc, pro, starts, first='Test', last='Bot', phone='600123456', email='x@test.dev', ip='9.9.9.9', website='', elapsed=5000, captcha=CAPTCHA):
    return api('POST', '/functions/v1/public-booking', None, {'action': 'book', 'slug': slug, 'service_id': svc, 'professional_id': pro, 'starts_at': starts,
        'first_name': first, 'last_name': last, 'phone': phone, 'email': email, 'website': website, 'elapsed_ms': elapsed, 'captcha_token': captcha}, {'x-e2e-client-ip': ip})

def claim_all():
    parts = []
    for _ in range(10):   # n8n lo hace cada minuto en lotes; aquí se repite hasta vaciar la cola
        chunk = sql("select string_agg(x::text, E'\\n') from claim_email_outbox(100, 'http://localhost:5180') x")
        if not chunk: break
        parts.append(chunk)
    return '\n'.join(parts)

def avail(slug, svc, pro, frm, to, ip='8.8.8.8'):
    return api('POST', '/functions/v1/public-booking', None, {'action': 'availability', 'slug': slug, 'service_id': svc, 'professional_id': pro, 'from': frm, 'to': to}, {'x-e2e-client-ip': ip})

with sync_playwright() as p:
    b = p.chromium.launch()
    ctx = b.new_context(viewport={'width': 1200, 'height': 1000})   # sin sesión
    ctx.route('https://challenges.cloudflare.com/**', lambda route: route.fulfill(status=200, content_type='application/javascript', body=FAKE_TURNSTILE))
    page = ctx.new_page()
    page.on('pageerror', lambda e: errors.append('PAGEERR ' + str(e)))
    page.on('console', lambda m: errors.append(m.text) if m.type == 'error' and 'Failed to load resource' not in m.text else None)

    # ---------- Reserva pública por la interfaz ----------
    page.goto(APP + f'/reservas/{SLUG}')
    page.wait_for_selector('.public-hero')
    check('página pública muestra el nombre de la clínica', 'Clínica Aurora' in page.inner_text('.public-hero'))
    check('no se muestran emails de profesionales', 'a@test.dev' not in page.content() and 'clinica@test.dev' not in page.content())
    check('paso 1: servicios activos', 'Fisioterapia general' in page.inner_text('.choice-list'))
    page.click('.choice:has-text("Fisioterapia general")')
    names = page.inner_text('.choice-list')
    check('paso 2: «Cualquiera disponible» y ambos profesionales', 'Cualquiera disponible' in names and 'Ana Pérez' in names and 'Luis Gómez' in names)
    page.click('.choice:has-text("Cualquiera disponible")')
    page.wait_for_selector('.slot-button', timeout=10000)
    page.fill('#pb-day', next_weekday(1)); page.wait_for_timeout(1200); page.wait_for_selector('.slot-button')
    first_slot = page.locator('.slot-button').first
    slot_text = first_slot.inner_text()
    first_slot.click()
    page.click('button:has-text("Continuar")')
    page.wait_for_selector('#pb-first')
    # validación en cliente
    page.wait_for_timeout(2800)
    page.click('button:has-text("Solicitar cita")')
    check('validación: campos obligatorios', 'Indica tu nombre' in page.inner_text('form') and 'Debes aceptar' in page.inner_text('form'))
    page.fill('#pb-first', 'Carla'); page.fill('#pb-last', 'Soto'); page.fill('#pb-phone', '655 444 333'); page.fill('#pb-email', 'carla@test.dev')
    page.locator('form label.check-inline input').check()
    page.wait_for_selector('.fake-turnstile')
    check('A-02: el formulario muestra la verificación anti-bots', page.locator('[data-test=captcha]').is_visible())
    page.click('button:has-text("Solicitar cita")')
    page.wait_for_selector('.public-done', timeout=10000)
    check('A-02: la página pide confirmar la reserva desde el correo', 'Revisa tu correo' in page.inner_text('.public-done') and '30 minutos' in page.inner_text('[data-test=verify-notice]'))
    row = sql("select a.status||'|'||a.source||'|'||c.email||'|'||(a.client_verified_at is null) from appointments a join clients c on c.id=a.client_id where c.email='carla@test.dev'")
    check('reserva pública guardada como pendiente/public sin verificar', row == 'pending|public|carla@test.dev|true', row)
    carla_appt = sql("select a.id from appointments a join clients c on c.id=a.client_id where c.email='carla@test.dev'")
    check('A-02: sin verificar no hay notificación a la clínica', sql(f"select count(*) from notifications where appointment_id='{carla_appt}'") == '0')
    check('A-02: sin verificar solo se encola el correo de verificación', sql(f"select string_agg(kind,',') from email_outbox where appointment_id='{carla_appt}'") == 'client_verify', sql("select string_agg(kind,',') from email_outbox"))

    # ---------- Verificación por enlace (doble opt-in) ----------
    claimed = claim_all()
    vline = [l for l in claimed.split('\n') if 'client_verify' in l]
    mv = re.search(r'http://localhost:5180/verificar/([A-Za-z0-9_-]{43})', vline[0] if vline else '')
    check('A-02: el correo de verificación lleva el enlace', bool(mv), claimed[:300])
    for rid in sql("select id from email_outbox where status='sending'").split('\n'):
        if rid: sql(f"select mark_email_outbox({rid}, true, null)")
    page.goto(mv.group(0))
    page.wait_for_selector('.public-card h2')
    check('A-02: la página de verificación no confirma sola al abrirse', sql("select count(*) from appointments where client_verified_at is not null and source='public'") == '0' and 'Confirmar tu reserva' in page.inner_text('.public-card'))
    check('A-02: la página de verificación no muestra datos personales', 'carla' not in page.inner_text('.public-card').lower() and '655' not in page.inner_text('.public-card'))
    page.click('button:has-text("Confirmar mi reserva")')
    page.wait_for_selector('.public-done', timeout=8000)
    check('A-02: reserva confirmada por el cliente', 'Reserva confirmada' in page.inner_text('.public-done') and sql("select count(*) from appointments where client_verified_at is not null and source='public'") == '1')
    check('A-02: tras verificar se notifica a la clínica', sql(f"select count(*) from notifications where appointment_id='{carla_appt}' and kind='appointment_requested'") == '1')
    check('A-02: tras verificar se encolan los avisos (clínica + cliente)', sql("select string_agg(kind,',' order by kind) from email_outbox where status='pending'") == 'client_received,clinic_requested', sql("select string_agg(kind||':'||status,',') from email_outbox"))
    # Revisión final: una reserva YA VERIFICADA no caduca aunque haya pasado su plazo de verificación
    sql(f"update appointments set verify_deadline = now() - interval '2 hours' where id='{carla_appt}'")
    sql("select public.expire_unverified_bookings()")
    check('Revisión: reserva verificada con plazo vencido sigue pendiente y ocupando su hueco', sql(f"select status||'|'||coalesce(cancelled_by,'-') from appointments where id='{carla_appt}'") == 'pending|-')
    page.reload(); page.wait_for_selector('.public-card h2')
    check('A-02: reabrir el enlace muestra que ya está confirmada', 'Reserva confirmada' in page.inner_text('.public-card'))

    # ---------- Cancelación por enlace seguro ----------
    claimed = claim_all()
    line = [l for l in (claimed or '').split('\n') if 'carla@test.dev' in l and 'client_received' in l]
    m = re.search(r'http://localhost:5180/cancelar/([A-Za-z0-9_-]{43})', line[0] if line else '')
    check('el correo del cliente incluye enlace de cancelación', bool(m), (line[0] if line else claimed or '')[:300])
    check('las plantillas de clínica no llevan enlace de cancelación', not any('cancelar/' in l for l in (claimed or '').split('\n') if l.startswith('(') and 'clinic_' in l.split(',')[1]))
    check('el token no se guarda en claro', m and sql(f"select count(*) from appointment_cancel_tokens where token_hash='{m.group(1)}'") == '0')
    # marcar enviados
    for rid in sql("select id from email_outbox where status in ('sending','pending')").split('\n'):
        if rid: sql(f"select mark_email_outbox({rid}, true, null)")
    page.goto(m.group(0))
    page.wait_for_selector('.public-card h2')
    check('página de cancelación muestra la cita', 'Cancelar cita' in page.inner_text('.public-card') and 'Fisioterapia general' in page.inner_text('.public-card'))
    check('no muestra datos personales del cliente', 'carla' not in page.inner_text('.public-card').lower() and '655' not in page.inner_text('.public-card'))
    page.click('button:has-text("Cancelar mi cita")')
    page.fill('#pc-reason', 'No puedo asistir')
    page.click('button:has-text("Confirmar cancelación")')
    page.wait_for_selector('.public-done', timeout=8000)
    check('cancelación confirmada al cliente', 'Cita cancelada' in page.inner_text('.public-done'))
    check('estado cancelled por el cliente', sql("select status||'|'||cancelled_by from appointments a join clients c on c.id=a.client_id where c.email='carla@test.dev'") == 'cancelled|client')
    check('historial con actor cliente', int(sql("select count(*) from appointment_history where actor='client'")) >= 1)
    check('notificación de cancelación', int(sql("select count(*) from notifications where kind='appointment_cancelled'")) >= 1)
    page.reload(); page.wait_for_selector('.public-card h2')
    check('enlace reutilizado muestra ya cancelada', 'ya estaba cancelada' in page.inner_text('.public-card'))
    # tokens inválidos
    page.goto(APP + '/cancelar/' + 'A' * 43); page.wait_for_selector('.public-card')
    check('token inventado: enlace no válido', 'no es válido' in page.inner_text('.public-card'))

    # ---------- Seguridad de la API pública ----------
    tue = next_weekday(1)
    code, r = avail(SLUG, svcId, None, tue, tue)
    slots = r.get('slots', []) if isinstance(r, dict) else []
    check('disponibilidad pública devuelve huecos', code == 200 and len(slots) > 0, str(r)[:100])
    check('disponibilidad no expone ids de profesionales', 'professional' not in json.dumps(r))
    code, r = avail(SLUG, svcId, None, '2026-01-01', '2026-03-01')
    check('rango >14 días rechazado', r.get('ok') is False, str(r))
    code, r = api('POST', '/functions/v1/public-booking', None, {'action': 'clinic', 'slug': "x'; drop table clinics;--"})
    check('slug malicioso rechazado', code == 404)
    code, r = api('POST', '/functions/v1/public-booking', None, {'action': 'hack'})
    check('acción desconocida rechazada', code == 400)
    code, r = api('POST', '/functions/v1/public-booking', None, {'action': 'clinic', 'slug': SLUG, 'pad': 'x' * 6000})
    check('body > 4 KB rechazado', code == 413, str(code))
    code, r = api('GET', '/functions/v1/public-booking')
    check('GET rechazado', code == 405, str(code))

    # A-02: el CAPTCHA se verifica en el servidor
    before = sql("select count(*) from appointments")
    code, r = book(SLUG, svcId, None, slots[0], email='sincaptcha@test.dev', ip='7.1.0.1', captcha='')
    code2, r2 = book(SLUG, svcId, None, slots[0], email='captchafalso@test.dev', ip='7.1.0.2', captcha='token-inventado')
    check('A-02: sin token o con token falso no se reserva (403)', code == 403 and code2 == 403 and sql("select count(*) from appointments") == before, f'{code} {code2}')
    # M-04: correos maliciosos
    bad = [book(SLUG, svcId, None, slots[0], email=e, ip=f'7.2.0.{i}') for i, e in enumerate(['a,victim@test.dev', 'Ana <ana@test.dev>', 'a@test.dev;b@test.dev'])]
    check('M-04: la API rechaza correos con varios destinatarios', all(c == 400 and r.get('ok') is False for c, r in bad) and sql("select count(*) from appointments") == before, str(bad)[:200])

    # honeypot / demasiado rápido: no crea nada
    before = sql("select count(*) from appointments")
    code, r = book(SLUG, svcId, None, slots[0], email='bot1@test.dev', website='http://spam', ip='7.0.0.1')
    code2, r2 = book(SLUG, svcId, None, slots[0], email='bot2@test.dev', elapsed=100, ip='7.0.0.2')
    check('honeypot y envío instantáneo no crean citas', sql("select count(*) from appointments") == before)
    # entradas inválidas
    code, r = book(SLUG, svcId, None, slots[0], phone='abc', ip='7.0.0.3'); check('teléfono inválido', r.get('ok') is False)
    code, r = book(SLUG, svcId, None, slots[0], email='no-es-correo', ip='7.0.0.4'); check('correo inválido', r.get('ok') is False)
    code, r = book(SLUG, 'no-uuid', None, slots[0], ip='7.0.0.5'); check('service_id manipulado rechazado', code == 400)
    # ID manipulation: profesional de otra clínica
    uidB = new_user('b@test.dev'); tokB = user_token(uidB, 'b@test.dev')
    code, _ = api('POST', '/rest/v1/rpc/create_clinic', tokB, {'p_name': 'Clínica B', 'p_slug': 'clinica-b'})
    check('usuario B crea su clínica', code in (200, 201, 204), str(code))
    proB = None
    code, prof = api('POST', '/rest/v1/professionals', tokB, {'clinic_id': sql("select id from clinics where slug='clinica-b'"), 'first_name': 'Berta', 'last_name': 'B'}, {'Prefer': 'return=representation'})
    proB = prof[0]['id'] if code in (200, 201) else None
    code, r = book(SLUG, svcId, proB, slots[0], email='cross@test.dev', ip='7.0.0.6')
    check('profesional de otra clínica rechazado', r.get('ok') is False, str(r))
    svcB = sql("select id from services where clinic_id=(select id from clinics where slug='clinica-b') limit 1")
    code, r = book(SLUG, svcB, None, slots[0], email='cross2@test.dev', ip='7.0.0.7')
    check('servicio de otra clínica rechazado', r.get('ok') is False, str(r))
    code, r = api('POST', '/functions/v1/public-booking', None, {'action': 'clinic', 'slug': 'clinica-b'}, {'x-e2e-client-ip': '7.0.0.8'})
    check('clínica con reservas desactivadas = no encontrada', r.get('found') is False)

    # reservas simultáneas al mismo hueco
    target = slots[1]
    def one(i): return book(SLUG, svcId, None, target, first=f'Par{i}', email=f'par{i}@test.dev', phone=f'6001000{i:02d}', ip=f'6.0.0.{i}')
    with concurrent.futures.ThreadPoolExecutor(8) as ex: res = list(ex.map(one, range(8)))
    oks = [r for c, r in res if isinstance(r, dict) and r.get('ok')]
    # "cualquiera" reparte entre 2 profesionales: caben como máximo 2 (uno por profesional)
    pros = sql(f"select count(distinct professional_id) from appointments where starts_at='{target}' and status<>'cancelled'")
    taken = int(sql(f"select count(*) from appointments where starts_at='{target}' and status<>'cancelled'"))
    check('simultáneas: nunca dos citas del mismo profesional en el mismo hueco', taken == int(pros) and taken <= 2 and len(oks) == taken, f'ok={len(oks)} taken={taken} pros={pros}')

    # A-02: caducidad. Una reserva sin verificar cuyo plazo vence libera el hueco y queda en el historial
    target2 = slots[len(slots) // 2]
    code, r = book(SLUG, svcId, None, target2, first='Caduca', email='caduca@test.dev', phone='600200300', ip='6.1.0.1')
    check('A-02: reserva para probar la caducidad creada', r.get('ok') is True, str(r))
    stale_pro = sql(f"select professional_id from appointments a join clients c on c.id=a.client_id where c.email='caduca@test.dev'")
    sql("update appointments set verify_deadline = now() - interval '1 minute' where client_id=(select id from clients where email='caduca@test.dev')")
    code, r = avail(SLUG, svcId, stale_pro, tue, tue, ip='6.1.0.2')
    check('A-02: el hueco vencido vuelve a estar disponible', target2 in (r.get('slots') or []), str(r)[:120])
    code, r = book(SLUG, svcId, stale_pro, target2, first='Nueva', email='nueva@test.dev', phone='600200400', ip='6.1.0.3')
    check('A-02: otra persona reserva el hueco liberado', r.get('ok') is True, str(r))
    check('A-02: la reserva vencida queda cancelada por el sistema con historial', sql("select a.status||'|'||a.cancelled_by from appointments a join clients c on c.id=a.client_id where c.email='caduca@test.dev'") == 'cancelled|system'
          and sql("select count(*) from appointment_history h join appointments a on a.id=h.appointment_id join clients c on c.id=a.client_id where c.email='caduca@test.dev' and h.actor='system' and h.action='cancelled'") == '1')
    check('A-02: una reserva falsa solo genera el correo de verificación', sql("select string_agg(kind,',') from email_outbox where to_email='caduca@test.dev'") == 'client_verify')

    # límite de frecuencia: misma IP, muchas reservas
    codes = []
    for i in range(8):
        c, r = book(SLUG, svcId, None, slots[min(2 + i, len(slots) - 1)], email=f'spam{i}@test.dev', phone='600555444', ip='5.5.5.5')
        codes.append(c)
    check('límite por IP: 429 tras 5 intentos', 429 in codes and codes.index(429) <= 5, str(codes))
    # límite por correo
    codes = []
    for i in range(5):
        c, r = book(SLUG, svcId, None, slots[-1 - i], email='mismo@test.dev', ip=f'4.4.4.{i}')
        codes.append(c)
    check('límite por correo: 429 tras 3 intentos', 429 in codes, str(codes))

    # ---------- Aislamiento entre clínicas y acceso anónimo ----------
    for t in ['appointments', 'clients', 'requests', 'professionals', 'services', 'time_off', 'notifications', 'appointment_history', 'email_outbox']:
        c, r = api('GET', f'/rest/v1/{t}?select=*', tokB)
        check(f'B no ve {t} de A', (c == 200 and all(x.get('clinic_id') != clinicA for x in r)) or c in (401, 403), f'{c} {str(r)[:80]}')
    c, r = api('GET', '/rest/v1/clinics?select=id,slug', tokB)
    check('B solo ve su clínica', c == 200 and [x['slug'] for x in r] == ['clinica-b'], str(r))
    for t in ['appointments', 'clients', 'clinics', 'professionals', 'requests']:
        c, r = api('GET', f'/rest/v1/{t}?select=*')
        check(f'anónimo no lee {t}', c in (401, 403), str(c))
    c, r = api('PATCH', f'/rest/v1/clinic_settings?clinic_id=eq.{clinicA}', tokB, {'public_booking_enabled': False}, {'Prefer': 'return=representation'})
    check('B no puede modificar ajustes de A', c in (401, 403) or r == [], f'{c} {r}')
    c, r = api('PATCH', f'/rest/v1/professionals?id=eq.{proB}', tokB, {'clinic_id': clinicA}, {'Prefer': 'return=representation'})
    check('no se puede mover un registro a otra clínica (clinic_id)', c >= 400 or r == [], f'{c} {r}')
    for fn, args in [('get_availability', {'p_clinic': clinicA, 'p_service': svcId, 'p_professional': None, 'p_from': tue, 'p_to': tue, 'p_duration_minutes': None, 'p_exclude_appointment': None}),
                     ('appointment_stats', {'p_clinic': clinicA, 'p_from': tue, 'p_to': tue, 'p_professional': None}),
                     ('export_clinic_data', {'p_clinic': clinicA}),
                     ('search_clients', {'p_clinic': clinicA, 'p_query': '', 'p_limit': 5})]:
        c, r = api('POST', f'/rest/v1/rpc/{fn}', tokB, args)
        check(f'B no puede ejecutar {fn} sobre la clínica de A', c >= 400 or r in ([], None), f'{c} {str(r)[:80]}')
    for fn, args in [('claim_email_outbox', {'p_limit': 5, 'p_base_url': 'http://x'}), ('public_create_booking', {'p_slug': SLUG, 'p_service': svcId, 'p_professional': None, 'p_starts_at': '2026-12-08T10:00:00Z', 'p_first_name': 'a', 'p_last_name': 'b', 'p_phone': '600000000', 'p_email': 'a@b.cc'}), ('public_cancel_info', {'p_token': 'x'}), ('public_rate_limit', {'p_key': 'k', 'p_max': 1, 'p_window_seconds': 1})]:
        for who, t in [('anónimo', None), ('autenticado', tokA)]:
            c, r = api('POST', f'/rest/v1/rpc/{fn}', t, args)
            check(f'{who} no puede ejecutar {fn}', c in (401, 403), f'{c} {str(r)[:80]}')
    # RLS: A tampoco ve las de B
    c, r = api('GET', '/rest/v1/professionals?select=first_name', tokA)
    check('A no ve profesionales de B', 'Berta' not in json.dumps(r))
    print('errors:', errors)
    b.close()
print(sum(1 for r in results if r[1]), '/', len(results))
