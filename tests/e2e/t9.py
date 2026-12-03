# Hallazgos bajos (B-01, B-02, B-03, B-08, B-11, B-12). Se ejecuta después de t1–t8 sobre la base «e2e».
from common import *
import re, urllib.request

errors = []
SLUG = 'clinica-aurora'
CA = sql(f"select id from clinics where slug='{SLUG}'")
uidA = sql("select id from auth.users where email='a@test.dev'")
tA = user_token(uidA, 'a@test.dev')
uidR = new_user('recepcion@test.dev')
sql(f"insert into clinic_members(clinic_id,user_id,role) values ('{CA}','{uidR}','receptionist') on conflict do nothing")
tR = user_token(uidR, 'recepcion@test.dev')

def fn(body, raw=None, headers=None):
    data = raw if raw is not None else json.dumps(body).encode()
    req = urllib.request.Request(GW + '/functions/v1/public-booking', data=data, method='POST', headers={'Content-Type': 'application/json', **(headers or {})})
    try:
        r = urllib.request.urlopen(req); return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b'{}')

svc = sql(f"select id from services where clinic_id='{CA}' and active order by name limit 1")
# ---------------- B-02: fechas imposibles → 400 (antes 500 o reserva movida de día)
c, r = fn({'action': 'availability', 'slug': SLUG, 'service_id': svc, 'from': '2026-02-31', 'to': '2026-03-02'})
check('B-02: disponibilidad con 31 de febrero → 400', c == 400, f'{c} {r}')
c, r = fn({'action': 'book', 'slug': SLUG, 'service_id': svc, 'starts_at': '2026-02-31T10:00:00Z', 'first_name': 'A', 'last_name': 'B',
           'phone': '600000000', 'email': 'b02@test.dev', 'website': '', 'elapsed_ms': 9000, 'captcha_token': 'e2e-pass'})
check('B-02: reserva con 31 de febrero → 400', c == 400, f'{c} {r}')
# ---------------- B-03: cuerpo demasiado grande → 413
c, r = fn(None, raw=b'{"action":"clinic","slug":"' + b'x' * 10000 + b'"}')
check('B-03: cuerpo de 10 KB → 413', c == 413, f'{c} {r}')

# ---------------- B-11: recepción no borra solicitudes; el administrador sí
rq = sql(f"insert into requests(user_id,clinic_id,first_name,last_name,email,service,message) values ('{uidA}','{CA}','Borrar','B11','b11@test.dev','Fisio','m') returning id").split('\n')[0]
c, r = api('DELETE', f'/rest/v1/requests?id=eq.{rq}', tR, None, {'Prefer': 'return=representation'})
check('B-11: recepción no puede borrar una solicitud', sql(f"select count(*) from requests where id='{rq}'") == '1', f'{c} {r}')
c, r = api('DELETE', f'/rest/v1/requests?id=eq.{rq}', tA, None, {'Prefer': 'return=representation'})
check('B-11: el administrador sí', sql(f"select count(*) from requests where id='{rq}'") == '0', f'{c} {r}')

# ---------------- B-08: logo/portada
c, r = api('PATCH', f'/rest/v1/clinic_settings?clinic_id=eq.{CA}', tA, {'logo_url': 'https://tracker.example/pixel.png'})
check('B-08: la API rechaza un logo de un tercero', c >= 400, f'{c} {r}')
OWN = f'https://abcd.supabase.co/storage/v1/object/public/clinic-branding/{CA}/logo-1.png'
c, r = api('PATCH', f'/rest/v1/clinic_settings?clinic_id=eq.{CA}', tA, {'logo_url': OWN})
check('B-08: acepta una imagen de su carpeta del bucket', c in (200, 204), f'{c} {r}')
# Valor antiguo externo (anterior a la 17) en la portada: la página pública no debe cargarlo
sql(f"set session_replication_role = replica; update clinic_settings set cover_url='https://tracker.example/cover.png' where clinic_id='{CA}'")

# La página pública necesita la reserva online y el correo de la clínica habilitados
sql(f"select private.platform_set_clinic_email('{CA}', true, 100, 500, 'e2e')")
sql(f"update clinic_settings set public_booking_enabled=true where clinic_id='{CA}'")

with sync_playwright() as p:
    b = p.chromium.launch()
    ctx = b.new_context(viewport={'width': 1200, 'height': 900})
    page = ctx.new_page()
    page.on('pageerror', lambda e: errors.append('PAGEERR ' + str(e)))
    third = []
    page.on('request', lambda req: third.append(req.url) if 'tracker.example' in req.url or 'supabase.co' in req.url else None)
    ctx.route('http://localhost:3200/storage/**', lambda route: route.fulfill(status=200, content_type='image/png', body=b'\x89PNG\r\n\x1a\n'))
    ctx.route('https://challenges.cloudflare.com/**', lambda route: route.fulfill(status=200, content_type='application/javascript', body='window.turnstile={render(){return "w"},reset(){},remove(){}}'))
    page.goto(APP + f'/reservas/{SLUG}')
    page.wait_for_selector('.public-hero')
    page.wait_for_timeout(800)
    check('B-08: un logo de otro proyecto de Supabase (no el configurado en la app) no se muestra', page.locator('img.public-logo').count() == 0)
    style = page.get_attribute('.public-hero', 'style') or ''
    check('B-08: no pinta la portada externa antigua ni la descarga', 'tracker.example' not in style and not third, f'{style} {third}')
    # ---------------- B-12 (d, e)
    check('B-12d: idioma del documento «es»', page.evaluate("document.documentElement.lang") == 'es')
    check('B-12e: política de Referer que no envía la ruta (con el token) a otros dominios',
          page.evaluate("document.querySelector('meta[name=referrer]')?.content") == 'strict-origin-when-cross-origin')

    # ---------------- B-01: enlace de cancelación de una cita ya pasada
    pro = sql(f"select id from professionals where clinic_id='{CA}' and active order by first_name limit 1")
    cli = sql(f"select id from clients where clinic_id='{CA}' and email is not null and anonymized_at is null limit 1")
    sql(f"update clinic_settings set send_client_emails=true where clinic_id='{CA}'")
    day = next_weekday(2, 11)
    appt = sql(f"""set role authenticated; select set_config('request.jwt.claim.sub','{uidA}',false);
        select public.create_appointment('{CA}','{cli}','{pro}','{svc}', ('{day} 11:00'::timestamp at time zone 'Europe/Madrid'), null, null, null, 'confirmed')""").split('\n')[-1]
    sql(f"update email_outbox set send_after=now()-interval '1 minute' where appointment_id='{appt}' and status='pending' and kind='client_confirmed'")
    claimed = sql("select string_agg(coalesce(payload->>'cancel_url',''), ' ') from claim_email_outbox(50, null)")
    m = re.search(r'http://localhost:5180/cancelar/([A-Za-z0-9_-]{43})', claimed or '')
    check('B-01: la cita futura recibe enlace de cancelación', bool(m), (claimed or '')[:200])
    sql("update email_outbox set status='sent', payload='{}' where status='sending'")
    page.goto(m.group(0)); page.wait_for_selector('.public-card h2')
    check('B-01: antes de la cita el enlace muestra la cita', 'Cancelar cita' in page.inner_text('.public-card'))
    sql(f"""set session_replication_role = replica;
        update appointments set starts_at=now()-interval '3 days', ends_at=now()-interval '3 days'+interval '45 minutes', blocked_until=now()-interval '3 days'+interval '45 minutes' where id='{appt}';
        update appointment_cancel_tokens set expires_at=now()-interval '3 days' where appointment_id='{appt}'""")
    page.reload(); page.wait_for_selector('.public-card')
    txt = page.inner_text('.public-card')
    check('B-01: después de la cita el enlace ha caducado y no muestra datos', 'no es válido' in txt and 'Fisioterapia' not in txt, txt[:200])
    sql(f"select private.platform_set_clinic_email('{CA}', false, null, null, 'e2e fin')")
    sql(f"set session_replication_role = replica; update clinic_settings set logo_url=null, cover_url=null where clinic_id='{CA}'")
    b.close()

check('sin errores de página', not [e for e in errors if e.startswith('PAGEERR')], str(errors[:5]))
print(sum(1 for r in results if r[1]), '/', len(results))
