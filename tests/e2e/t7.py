# Bloque 2 (M-03, M-05, M-06) en la interfaz. Se ejecuta después de t1–t6 sobre la base «e2e».
from common import *
import urllib.parse

errors = []
CLINIC = sql("select id from clinics where name='Clínica Aurora'")
uidA = sql("select id from auth.users where email='a@test.dev'")
tA = user_token(uidA, 'a@test.dev')

# ---------------------------------------------------------------- M-05: >1000 citas en una semana
LOAD_MON = next_weekday(0, 7)          # semana sin datos de otras pruebas
load_mon = dt.date.fromisoformat(LOAD_MON)
week_from = dt.datetime.combine(load_mon, dt.time(0), TZ)
week_to = week_from + dt.timedelta(days=7)
svc = sql(f"select id||'|'||name||'|'||duration_minutes from services where clinic_id='{CLINIC}' and active order by name limit 1").split('|')
# 7 profesionales de carga × 7 días × 24 huecos de 30 min (08:00–20:00) = 1176 citas, sin solapes.
# Se insertan con session_replication_role=replica (sin disparadores: ni correos ni historial) solo para la carga.
# Limpieza para poder repetir la prueba sin reiniciar la base
sql(f"""SET session_replication_role = replica;
DELETE FROM appointments WHERE clinic_id='{CLINIC}' AND (professional_id IN (SELECT id FROM professionals WHERE first_name='Carga')
  OR client_id IN (SELECT id FROM clients WHERE first_name='Carga' OR last_name='Borrable' OR (first_name='Cliente' AND anonymized_at IS NOT NULL)));
DELETE FROM professionals WHERE clinic_id='{CLINIC}' AND first_name='Carga';
DELETE FROM clients WHERE clinic_id='{CLINIC}' AND (first_name='Carga' OR last_name='Borrable' OR anonymized_at IS NOT NULL);
UPDATE clinic_settings SET email_log_retention_days=30, notification_retention_days=90, client_inactivity_anonymize_days=NULL WHERE clinic_id='{CLINIC}';
UPDATE services SET active=true WHERE clinic_id='{CLINIC}';
SET session_replication_role = origin;""")
sql(f"""
SET session_replication_role = replica;
INSERT INTO professionals (id, clinic_id, first_name, last_name, color, active)
SELECT gen_random_uuid(), '{CLINIC}', 'Carga', 'P' || g, '#527df0', true FROM generate_series(1, 7) g;
INSERT INTO clients (id, clinic_id, first_name, last_name, phone)
SELECT gen_random_uuid(), '{CLINIC}', 'Carga', 'C' || g, '6000000' || lpad(g::text, 2, '0') FROM generate_series(1, 7) g;
INSERT INTO appointments (clinic_id, client_id, professional_id, service_id, service_name, service_duration_minutes,
  starts_at, duration_minutes, ends_at, blocked_until, status, source)
SELECT '{CLINIC}', c.id, p.id, '{svc[0]}', '{svc[1]}', 30,
  ts, 30, ts + interval '30 minutes', ts + interval '30 minutes', 'pending', 'internal'
FROM (SELECT id, row_number() OVER (ORDER BY last_name) n FROM professionals WHERE clinic_id='{CLINIC}' AND first_name='Carga') p
JOIN (SELECT id, row_number() OVER (ORDER BY last_name) n FROM clients WHERE clinic_id='{CLINIC}' AND first_name='Carga') c USING (n)
CROSS JOIN generate_series(0, 6) d
CROSS JOIN generate_series(0, 23) s
CROSS JOIN LATERAL (SELECT (('{LOAD_MON}'::date + d)::timestamp + time '08:00' + s * interval '30 minutes') AT TIME ZONE 'Europe/Madrid' AS ts) t;
SET session_replication_role = origin;
""")
def db_count(frm, to, prof=None, active=False):
    extra = (f" and professional_id='{prof}'" if prof else '') + (" and status <> 'cancelled'" if active else '')
    return int(sql(f"select count(*) from appointments where clinic_id='{CLINIC}' and starts_at >= '{frm.isoformat()}' and starts_at < '{to.isoformat()}'{extra}"))
week_db = db_count(week_from, week_to)
check('la semana de carga tiene más de 1000 citas', week_db > 1000, str(week_db))
qs = f"/rest/v1/appointments?select=id&clinic_id=eq.{CLINIC}&starts_at=gte.{urllib.parse.quote(week_from.isoformat())}&starts_at=lt.{urllib.parse.quote(week_to.isoformat())}"
c, r = api('GET', qs, tA)
check('una sola petición a PostgREST devuelve como máximo 1000 filas (el límite que causaba M-05)', c == 200 and len(r) == 1000, f'{c} {len(r) if isinstance(r, list) else r}')

# ventana del mes: 6 semanas a partir del lunes anterior al día 1 del mes de la semana de carga
first = load_mon.replace(day=1)
grid_start = first - dt.timedelta(days=first.weekday())
month_from = dt.datetime.combine(grid_start, dt.time(0), TZ)
month_to = month_from + dt.timedelta(days=42)
month_db = db_count(month_from, month_to)
month_active = db_count(month_from, month_to, active=True)
week_active = db_count(week_from, week_to, active=True)
day_from = week_from + dt.timedelta(days=2); day_to = day_from + dt.timedelta(days=1)
day_db = db_count(day_from, day_to)
prof1 = sql(f"select id from professionals where clinic_id='{CLINIC}' and first_name='Carga' and last_name='P1'")
prof_db = db_count(week_from, week_to, prof1)

with sync_playwright() as p:
    b, page = new_browser(p, errors)
    login(page, uidA, 'a@test.dev', 'appointments')
    page.wait_for_selector('.cal-grid')
    res = page.evaluate("""async ([clinic, ranges]) => {
        const m = await import('/src/composables/useAppointments.ts')
        const out = []
        for (const [f, t, prof] of ranges) {
            const r = await m.fetchAppointments(clinic, f, t, prof)
            const ids = new Set((r.data || []).map(a => a.id))
            out.push({ error: r.error, n: (r.data || []).length, unique: ids.size, truncated: !!r.truncated })
        }
        const bad = await m.fetchAppointments(clinic, '2026-01-01T00:00:00Z', '2026-06-01T00:00:00Z')
        out.push({ error: bad.error })
        return out
    }""", [CLINIC, [[week_from.isoformat(), week_to.isoformat(), None], [month_from.isoformat(), month_to.isoformat(), None],
                    [day_from.isoformat(), day_to.isoformat(), None], [week_from.isoformat(), week_to.isoformat(), prof1]]])
    for name, got, want in [('semana', res[0], week_db), ('mes (42 días)', res[1], month_db), ('día', res[2], day_db), ('semana filtrada por profesional', res[3], prof_db)]:
        check(f'fetchAppointments {name}: devuelve todas las citas ({want}) sin duplicados ni truncado',
              not got['error'] and got['n'] == want and got['unique'] == want and not got['truncated'], str(got))
    check('fetchAppointments rechaza ventanas de más de 62 días', bool(res[4]['error']), str(res[4]))

    # Vista semanal: navegar hasta la semana de carga
    today = dt.datetime.now(TZ).date()
    weeks = (load_mon - (today - dt.timedelta(days=today.weekday()))).days // 7
    for _ in range(weeks): page.click('button[aria-label="Siguiente"]'); page.wait_for_timeout(150)
    page.wait_for_function(f"document.querySelectorAll('.cal-event').length >= {week_active}", timeout=30000)
    n_dom = page.locator('.cal-event').count()
    check('la vista semanal pinta todas las citas de la semana (más de 1000)', n_dom == week_active and n_dom > 1000, f'{n_dom} vs {week_active}')
    check('sin aviso de calendario truncado', page.locator('[data-test=calendar-truncated]').count() == 0)
    # Vista mensual: cada celda muestra 3 y «+N más»; la suma debe cuadrar con la base de datos
    page.click('.segmented button:has-text("Mes")')
    page.wait_for_timeout(2500)
    total = page.evaluate("""() => { let n = 0; for (const cell of document.querySelectorAll('.month-grid .month-cell')) {
        n += cell.querySelectorAll('.month-chip').length;
        const more = cell.querySelector('.month-more'); if (more) n += parseInt(more.textContent.replace(/\\D/g, '')) } return n }""")
    check('la vista mensual cuenta todas las citas de las 6 semanas', total == month_active, f'{total} vs {month_active}')
    page.click('.segmented button:has-text("Semana")')

    # ------------------------------------------------------------ M-03: cita existente con servicio retirado
    M3_DAY = next_weekday(1, 9)        # martes, semana sin carga
    ana = sql(f"select id from professionals where clinic_id='{CLINIC}' and first_name='Ana'")
    s_ret = sql(f"select id||'|'||name||'|'||duration_minutes from services where clinic_id='{CLINIC}' and active and id in (select service_id from professional_services where professional_id='{ana}') order by name limit 1").split('|')
    cli = sql(f"select id from clients where clinic_id='{CLINIC}' and first_name='Carga' and last_name='C1'")
    a3 = sql(f"""INSERT INTO appointments (clinic_id, client_id, professional_id, service_id, service_name, service_duration_minutes,
        starts_at, duration_minutes, ends_at, blocked_until, status, source)
        VALUES ('{CLINIC}', '{cli}', '{ana}', '{s_ret[0]}', '{s_ret[1]}', {s_ret[2]},
        ('{M3_DAY} 10:00'::timestamp AT TIME ZONE 'Europe/Madrid'), {s_ret[2]},
        ('{M3_DAY} 10:00'::timestamp AT TIME ZONE 'Europe/Madrid') + {s_ret[2]} * interval '1 minute',
        ('{M3_DAY} 10:00'::timestamp AT TIME ZONE 'Europe/Madrid') + {s_ret[2]} * interval '1 minute', 'confirmed', 'internal') RETURNING id""")
    sql(f"update services set active=false where id='{s_ret[0]}'")
    m3 = dt.date.fromisoformat(M3_DAY)
    page.reload(); page.wait_for_selector('.cal-grid')   # el catálogo se carga al entrar
    weeks = ((m3 - dt.timedelta(days=m3.weekday())) - (today - dt.timedelta(days=today.weekday()))).days // 7
    page.wait_for_timeout(500)
    for _ in range(weeks): page.click('button[aria-label="Siguiente"]'); page.wait_for_timeout(150)
    page.wait_for_selector('.cal-event:has-text("Carga C1")', timeout=10000)
    page.click('.cal-event:has-text("Carga C1")')
    page.wait_for_selector('[data-test=detail-service-retired]', timeout=5000)
    check('el detalle avisa de que el servicio ya no se ofrece para citas nuevas', True)
    page.click('button:has-text("Modificar")')
    page.wait_for_selector('#appt-notes')
    check('el formulario de edición explica que la cita existente sigue siendo gestionable', page.locator('[data-test=service-retired]').count() == 1)
    page.fill('#appt-notes', 'Cambio tras retirar el servicio')
    page.click('.modal-footer button[type=submit]')
    ok = wait_toast(page, 'Cita modificada', 8000)
    check('se puede guardar la cita existente con el servicio desactivado', ok, toast_text(page))
    check('la cita conserva su servicio y se ha actualizado', sql(f"select service_id||'|'||coalesce(notes,'') from appointments where id='{a3}'") == f"{s_ret[0]}|Cambio tras retirar el servicio")
    # la reserva nueva sigue sin ofrecer el servicio retirado
    c, r = api('POST', '/rest/v1/rpc/create_appointment', tA, {'p_clinic': CLINIC, 'p_client': cli, 'p_professional': ana, 'p_service': s_ret[0],
        'p_starts_at': f'{M3_DAY}T12:00:00+01:00', 'p_duration_minutes': None, 'p_notes': None, 'p_request_id': None, 'p_status': 'pending'})
    check('una cita nueva con el servicio retirado sigue rechazándose', c >= 400, f'{c} {r}')
    sql(f"update services set active=true where id='{s_ret[0]}'")

    # ------------------------------------------------------------ M-06: anonimizar cliente y plazos de conservación
    pc = sql(f"""INSERT INTO clients (clinic_id, first_name, last_name, phone, email, notes)
        VALUES ('{CLINIC}', 'Privado', 'Borrable', '611222333', 'privado@test.dev', 'nota administrativa') RETURNING id""")
    sql(f"""SET session_replication_role = replica;
        INSERT INTO appointments (clinic_id, client_id, professional_id, service_id, service_name, service_duration_minutes,
        starts_at, duration_minutes, ends_at, blocked_until, status, source, notes)
        VALUES ('{CLINIC}', '{pc}', '{ana}', '{s_ret[0]}', '{s_ret[1]}', 30, now() - interval '40 days', 30,
        now() - interval '40 days' + interval '30 minutes', now() - interval '40 days' + interval '30 minutes', 'completed', 'internal', 'texto libre');
        SET session_replication_role = origin;""")
    goto(page, 'clients')
    page.fill('input[aria-label="Buscar clientes"]', 'Privado')
    page.wait_for_selector('tr.clickable:has-text("Privado Borrable")', timeout=8000)
    page.click('tr.clickable:has-text("Privado Borrable")')
    page.wait_for_selector('[data-test=privacy-anonymize]', timeout=8000)
    check('con citas, la ficha ofrece anonimizar (no eliminar)', page.locator('[data-test=privacy-delete]').count() == 0)
    page.click('[data-test=privacy-anonymize]')
    page.fill('#confirm-reason', 'Solicitud del interesado')
    page.click('[role=alertdialog] button.primary-button')
    page.wait_for_selector('[data-test=client-anonymized]', timeout=8000)
    check('la ficha muestra «Anonimizado»', True)
    row = sql(f"select first_name||'|'||coalesce(phone,'')||'|'||coalesce(email,'')||'|'||coalesce(notes,'') from clients where id='{pc}'")
    check('nombre, teléfono, correo y notas borrados', row.split('|')[1:] == ['', '', ''] and 'Privado' not in row, row)
    check('la cita histórica se conserva sin texto libre', sql(f"select count(*)||'|'||coalesce(max(notes),'') from appointments where client_id='{pc}'") == '1|')
    check('queda registro en privacy_log', sql(f"select count(*) from privacy_log where clinic_id='{CLINIC}' and action='anonymize'") != '0')
    check('un cliente anonimizado no se puede editar desde la ficha', page.locator('button:has-text("Nueva cita")').count() == 0)

    goto(page, 'settings')
    page.click('button[role=tab]:has-text("Datos")')
    page.wait_for_selector('[data-test=retention-form]')
    page.wait_for_selector('[data-test=retention-preview]', timeout=8000)
    check('vista previa de conservación visible', True, page.inner_text('[data-test=retention-preview]')[:120])
    check('valores por defecto: 30 días correos, 90 notificaciones, inactividad desactivada',
          page.input_value('#r-email') == '30' and page.input_value('#r-notif') == '90' and page.input_value('#r-inactive') == '')
    page.fill('#r-email', '1')
    page.click('[data-test=retention-form] button[type=submit]')
    page.wait_for_timeout(800)
    check('rechaza un plazo de correos menor que 2 días', sql(f"select email_log_retention_days from clinic_settings where clinic_id='{CLINIC}'") == '30')
    page.fill('#r-email', '45'); page.fill('#r-notif', ''); page.fill('#r-inactive', '')
    page.click('[data-test=retention-form] button[type=submit]')
    check('guarda los plazos', wait_toast(page, 'Plazos de conservación guardados'), toast_text(page))
    check('plazos guardados en la base (vacío = conservar)', sql(f"select email_log_retention_days||'|'||coalesce(notification_retention_days::text,'null')||'|'||coalesce(client_inactivity_anonymize_days::text,'null') from clinic_settings where clinic_id='{CLINIC}'") == '45|null|null')
    page.reload(); page.wait_for_selector('.sidebar')
    b.close()

check('sin errores de consola', not errors, str(errors[:5]))
print(sum(1 for r in results if r[1]), '/', len(results))
