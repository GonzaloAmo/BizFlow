# Bloque 3 (M-07 acceso de n8n, M-08 IA y cuotas). Se ejecuta después de t1–t7 sobre la base «e2e».
# Gemini está SIMULADO en la pasarela de pruebas: ninguna llamada sale a Google.
from common import *
import urllib.request

errors = []
CA = sql("select id from clinics where name='Clínica Aurora'")
CB = sql("select c.id from clinics c join clinic_members m on m.clinic_id=c.id join auth.users u on u.id=m.user_id where u.email='b@test.dev' limit 1")
uidA = sql("select id from auth.users where email='a@test.dev'"); uidB = sql("select id from auth.users where email='b@test.dev'")
uidR = new_user('recepcion@test.dev')
sql(f"insert into clinic_members(clinic_id,user_id,role) values ('{CA}','{uidR}','receptionist') on conflict do nothing")
tA, tB, tR = user_token(uidA, 'a@test.dev'), user_token(uidB, 'b@test.dev'), user_token(uidR, 'recepcion@test.dev')

def gemini_calls():
    return json.loads(urllib.request.urlopen(GW + '/__test/gemini').read())

def analyze(token, rid):
    return api('POST', '/functions/v1/analyze-request', token, {'request_id': rid})

# Repetible: limpia lo de una ejecución anterior
sql(f"delete from ai_usage; delete from requests where last_name='PruebaIA'; update clinic_settings set ai_enabled=true where clinic_id in ('{CA}','{CB}')")
sql(f"select private.platform_set_clinic_ai('{CA}', 3, 10)")
MSG = 'Hola, soy Lucía. Escribidme a lucia.prueba@correo.example o al 612 345 678 (DNI 12345678Z). Me duele el hombro desde hace dos semanas.'
def new_req(clinic, uid, first):
    return sql(f"""insert into requests(user_id, clinic_id, first_name, last_name, email, phone, service, message)
        values ('{uid}', '{clinic}', '{first}', 'PruebaIA', 'lucia.prueba@correo.example', '612345678', 'Fisioterapia', '{MSG}') returning id""").split('\n')[0]
rA = [new_req(CA, uidA, f'Lucía{i}') for i in range(2, 6)]
rB = new_req(CB, uidB, 'Bruna')
rUI = new_req(CA, uidA, 'Lucía1')   # la más reciente: primera fila del panel

with sync_playwright() as p:
    b, page = new_browser(p, errors)
    login(page, uidA, 'a@test.dev', 'dashboard')
    row = page.locator('tr', has_text='Lucía1 PruebaIA')
    row.wait_for(timeout=10000)
    n_before = len(gemini_calls())
    row.locator('button:has-text("Analizar con IA")').click()
    row.locator('button:has-text("Ver análisis")').click(timeout=10000)
    page.wait_for_selector('.analysis-panel:has-text("Resumen de prueba")', timeout=10000)
    check('M-08: el análisis desde la interfaz funciona (C1/C2 intactos)', True)
    calls = gemini_calls()
    sent = json.dumps(calls[-1]['body'], ensure_ascii=False) if len(calls) > n_before else ''
    check('M-08: a Gemini no llegan nombre, apellidos, correo, teléfono ni DNI',
          sent and not any(x in sent for x in ['Lucía1', 'PruebaIA', 'lucia.prueba@', '612 345 678', '12345678Z']) and '[correo]' in sent and '[teléfono]' in sent,
          sent[:300])
    check('M-08: store:false en la petición a Gemini', calls[-1]['body'].get('store') is False)

    # Dos usuarios de la misma clínica comparten la cuota (3/día fijada por la plataforma)
    c1, _ = analyze(tA, rA[0])
    c2, _ = analyze(tR, rA[1])
    c3, r3 = analyze(tR, rA[2])
    c4, r4 = analyze(tA, rA[3])
    check('M-08: admin + recepción de la misma clínica: 3 análisis permitidos y luego 429 para ambos',
          (c1, c2, c3, c4) == (200, 200, 429, 429) and 'Tu clínica' in r3.get('error', ''), f'{c1} {c2} {c3} {c4} {r3}')
    check('M-08: el uso queda contado en la clínica (3)', sql(f"select count(*) from ai_usage where clinic_id='{CA}'") == '3')
    cb, _ = analyze(tB, rB)
    check('M-08: la cuota agotada de una clínica no afecta a otra', cb == 200, str(cb))
    cx, _ = analyze(tB, rA[3])
    check('M-08: un usuario de otra clínica no puede analizar (ni gastar cuota) una solicitud ajena', cx == 404 and sql(f"select count(*) from ai_usage where clinic_id='{CA}'") == '3', str(cx))
    n_calls = len(gemini_calls())
    cc, rc = analyze(tR, rUI)
    check('M-08: un análisis ya guardado se devuelve sin gastar cuota ni llamar a Gemini', cc == 200 and rc.get('cached') is True and len(gemini_calls()) == n_calls)

    # Interruptor por clínica desde la configuración
    goto(page, 'settings')
    page.click('button[role=tab]:has-text("Datos")')
    page.wait_for_selector('[data-test=ai-usage]', timeout=8000)
    check('M-08: la configuración muestra el consumo de la clínica', '3 de 3' in page.inner_text('[data-test=ai-usage]'), page.inner_text('[data-test=ai-usage]'))
    page.uncheck('#ai-enabled')
    check('M-08: desactivar la IA desde la configuración', wait_toast(page, 'Análisis con IA desactivado') and sql(f"select ai_enabled from clinic_settings where clinic_id='{CA}'") == 'f')
    cd, rd = analyze(tR, rA[3])
    check('M-08: con la IA desactivada la función responde 403 sin llamar a Gemini', cd == 403 and len(gemini_calls()) == n_calls, f'{cd} {rd}')
    goto(page, 'dashboard')
    page.wait_for_selector('tr:has-text("Lucía5 PruebaIA")', timeout=8000)
    check('M-08: el botón de análisis aparece desactivado', page.locator('tr:has-text("Lucía5 PruebaIA") [data-test=ai-disabled]').is_disabled())
    c_lim, _ = api('PATCH', f'/rest/v1/clinic_settings?clinic_id=eq.{CA}', tA, {'ai_max_per_day': 10000})
    check('M-08: el administrador no puede subir su límite de IA', c_lim >= 400 and sql(f"select ai_max_per_day from clinic_settings where clinic_id='{CA}'") == '3', str(c_lim))
    goto(page, 'settings')
    page.click('button[role=tab]:has-text("Datos")')
    page.wait_for_selector('#ai-enabled')
    page.check('#ai-enabled')
    check('M-08: reactivar la IA', wait_toast(page, 'Análisis con IA activado') and sql(f"select ai_enabled from clinic_settings where clinic_id='{CA}'") == 't')

    # ---------------------------------------------------------------- M-07
    svc = mint({'role': 'service_role'})
    c, r = api('POST', '/rest/v1/rpc/claim_email_outbox', svc, {'p_limit': 5, 'p_base_url': None})
    check('M-07: la clave service_role ya no puede reclamar la cola de correos', c in (401, 403), f'{c} {r}')
    c, r = api('POST', '/rest/v1/rpc/claim_email_outbox', tA, {'p_limit': 5, 'p_base_url': None})
    check('M-07: un usuario tampoco', c in (401, 403, 404), f'{c} {r}')
    try:
        sql("select count(*) from claim_email_outbox(5, 'https://evil.example')"); bad = False
    except RuntimeError as e:
        bad = 'no coincide' in str(e)
    check('M-07: una URL distinta de la de la plataforma hace fallar la reclamación', bad)
    # Aviso de nueva solicitud por la cola, al correo de avisos de la clínica, sin el mensaje
    sql(f"select private.platform_set_clinic_email('{CA}', true, 100, 500, 'e2e')")
    sql(f"update clinic_settings set notification_email='avisos@aurora.example' where clinic_id='{CA}'")
    c, r = api('POST', '/rest/v1/requests', tA, {'user_id': uidA, 'clinic_id': CA, 'first_name': 'Nueva', 'last_name': 'PruebaIA', 'email': 'nueva@correo.example', 'service': 'Fisioterapia', 'message': 'Tengo una lesión de espalda'}, {'Prefer': 'return=representation'})
    rid = r[0]['id'] if c == 201 else None
    row = sql(f"select kind||'|'||to_email||'|'||payload::text from email_outbox where dedupe_key='request:{rid}'") if rid else ''
    check('M-07: nueva solicitud → aviso en la cola para el correo de avisos de su clínica', row.startswith('clinic_new_request|avisos@aurora.example|'), row[:120])
    check('M-07/M-08: el aviso no incluye el mensaje ni el correo del solicitante', 'espalda' not in row and 'nueva@correo' not in row)
    claimed = sql("select string_agg(kind||'|'||coalesce(payload->>'cancel_url',''), ';') from claim_email_outbox(50, null)")
    links = [x.split('|')[1] for x in (claimed or '').split(';') if '|' in x and x.split('|')[1]]
    check('M-07: los enlaces salen siempre con la URL de la plataforma', all(l.startswith('http://localhost:5180/cancelar/') for l in links), str(links[:3]))
    sql("update email_outbox set status='sent', payload='{}' where status='sending'")
    sql(f"select private.platform_set_clinic_email('{CA}', false, null, null, 'e2e fin')")
    b.close()

check('sin errores de consola', not errors, str(errors[:5]))
print(sum(1 for r in results if r[1]), '/', len(results))
