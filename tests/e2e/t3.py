from common import *

errors = []
MON = next_weekday(0)
print('lunes de prueba', MON)

def open_new(page):
    page.click('button:has-text("Nueva cita")')
    page.wait_for_selector('#appt-title')

def pick_slots(page):
    page.wait_for_timeout(700)
    page.wait_for_selector('.slot-grid, .modal .hint', timeout=8000)
    return [b.inner_text() for b in page.locator('.slot-grid .slot-button').all()]

with sync_playwright() as p:
    b, page = new_browser(p, errors)
    uid = sql("select id from auth.users where email='a@test.dev'")
    login(page, uid, 'a@test.dev', 'appointments')
    page.wait_for_selector('.cal-grid')
    check('calendario semana por defecto', page.locator('.segmented button.active', has_text='Semana').count() == 1)
    check('leyenda con 5 estados', page.locator('.cal-legend li').count() == 5)

    # --- Crear cita con cliente nuevo ---
    open_new(page)
    page.click('button:has-text("Crear cliente nuevo")')
    page.locator('.client-create .form-field').nth(0).locator('input').fill('Marta')
    page.locator('.client-create .form-field').nth(1).locator('input').fill('Ruiz')
    page.locator('.client-create .form-field').nth(2).locator('input').fill('600111222')
    page.locator('.client-create .form-field').nth(3).locator('input').fill('marta@test.dev')
    page.click('button:has-text("Guardar cliente")')
    page.wait_for_selector('.client-chip')
    check('cliente creado inline y seleccionado', 'Marta Ruiz' in page.inner_text('.client-chip'))
    page.select_option('#appt-service', label='Fisioterapia general · 45 min')
    page.select_option('#appt-pro', label='Ana Pérez')
    page.fill('#appt-date', MON)
    slots = pick_slots(page)
    check('hay huecos el lunes', '09:00' in slots, str(slots[:5]))
    check('sin huecos durante el descanso (14:00-15:45)', not any(s in slots for s in ['14:00', '14:15', '14:30', '15:00', '15:45']), str(slots))
    check('slots cada 15 min', '09:15' in slots and '09:30' in slots)
    page.locator('.slot-button', has_text='10:00').first.click()
    page.click('.modal-footer button:has-text("Crear cita")')
    check('cita creada (toast)', wait_toast(page, 'Cita creada'))
    appt = sql("select id||'|'||status||'|'||service_name||'|'||duration_minutes||'|'||price_check from (select a.*, a.service_price::text as price_check from appointments a) x")
    print('cita:', appt)
    check('cita en BD confirmada con snapshot', '|confirmed|Fisioterapia general|45|' in appt)
    check('historial creado', sql("select count(*) from appointment_history where action='created'") == '1')

    # --- buffer/huecos tras reservar ---
    open_new(page)
    page.locator('.picker-results, .search-input input').first.fill('Marta')
    page.wait_for_selector('.picker-results button'); page.click('.picker-results button')
    page.select_option('#appt-service', label='Fisioterapia general · 45 min')
    page.select_option('#appt-pro', label='Ana Pérez')
    page.fill('#appt-date', MON)
    slots = pick_slots(page)
    check('hora ocupada no ofrecida (10:00, 10:15, 10:30, 10:45)', not any(s in slots for s in ['10:00', '10:15', '10:30', '10:45']), str(slots))
    check('buffer 10 min respetado: 09:15 no cabe, 09:00 sí', '09:00' in slots and '09:15' not in slots, str(slots))
    check('11:00 disponible tras el buffer', '11:00' in slots)
    # búsqueda cliente existente evita duplicado: crear con mismo email -> sugerencia
    page.click('.modal .icon-button[aria-label="Cerrar"]')

    # --- Navegar a la semana de la cita y abrir detalle ---
    page.evaluate("window.location.hash='#/appointments'")
    for _ in range(3):
        if page.locator('.cal-event').count(): break
        page.click('button[aria-label="Siguiente"]'); page.wait_for_timeout(500)
    page.wait_for_selector('.cal-event', timeout=8000)
    check('cita visible en el calendario', 'Marta' in page.inner_text('.cal-event'))
    page.click('.cal-event')
    page.wait_for_selector('#detail-title')
    check('detalle: estado Confirmada', 'Confirmada' in page.inner_text('.modal'))
    # El historial se carga de forma asíncrona tras abrir el detalle: se espera a que aparezca (máx. 5 s)
    try:
        page.wait_for_function("() => (document.querySelector('.history')?.innerText || '').includes('Cita creada')", timeout=5000)
    except Exception:
        pass
    check('detalle: historial con creación', 'Cita creada' in page.inner_text('.history'))
    # estados
    page.click('.modal-footer button:has-text("Volver a pendiente")')
    page.wait_for_selector('.appt-status.appt-pending'); check('cambio a pendiente', True)
    page.click('.modal-footer button:has-text("Confirmar")')
    page.wait_for_selector('.appt-status.appt-confirmed'); check('cambio a confirmada', True)
    check('historial registra cambios de estado', sql("select count(*) from appointment_history where action='status_changed'") == '2')
    # reasignar
    page.click('button:has-text("Reasignar")')
    page.wait_for_selector('.reassign-box select')
    page.select_option('.reassign-box select', label='Luis Gómez')
    page.click('.reassign-box button:has-text("Reasignar")')
    page.wait_for_function("document.querySelector('.detail-grid')?.innerText.includes('Luis Gómez')", timeout=6000)
    check('reasignada a Luis', True)
    check('historial reassigned', sql("select count(*) from appointment_history where action='reassigned'") == '1')
    # editar -> 11:00 con Luis
    page.click('button:has-text("Modificar")')
    page.wait_for_selector('#appt-title')
    page.wait_for_timeout(900)
    page.select_option('#appt-pro', label='Luis Gómez')
    page.wait_for_timeout(900)
    sl = [x.inner_text() for x in page.locator('.slot-grid .slot-button').all()]
    page.locator('.slot-button', has_text='11:00').first.click()
    page.click('.modal-footer button:has-text("Guardar cambios")')
    check('cita modificada', wait_toast(page, 'Cita modificada'))
    st = sql("select to_char(starts_at at time zone 'Europe/Madrid','HH24:MI') from appointments")
    check('hora actualizada en BD', st == '11:00', st)
    check('historial updated', int(sql("select count(*) from appointment_history where action='updated'")) >= 1)

    # --- solape (RPC directa) ---
    proA = sql("select id from professionals where first_name='Luis'")
    cli = sql("select id from clients limit 1"); svc = sql("select id from services where name='Fisioterapia general'")
    clinic = sql("select id from clinics")
    tok = user_token(uid, 'a@test.dev')
    starts = sql("select starts_at from appointments")
    code, body = api('POST', '/rest/v1/rpc/create_appointment', tok, {'p_clinic': clinic, 'p_client': cli, 'p_professional': proA, 'p_service': svc, 'p_starts_at': starts, 'p_duration_minutes': None, 'p_notes': None, 'p_request_id': None, 'p_status': 'confirmed'})
    check('solape exacto rechazado por el backend', code >= 400, f'{code} {body}')
    starts2 = sql("select starts_at + interval '20 minutes' from appointments")
    code, body = api('POST', '/rest/v1/rpc/create_appointment', tok, {'p_clinic': clinic, 'p_client': cli, 'p_professional': proA, 'p_service': svc, 'p_starts_at': starts2, 'p_duration_minutes': None, 'p_notes': None, 'p_request_id': None, 'p_status': 'confirmed'})
    check('solape parcial rechazado', code >= 400, f'{code} {body}')
    code, body = api('POST', '/rest/v1/appointments', tok, {'clinic_id': clinic, 'client_id': cli, 'professional_id': proA, 'service_name': 'x', 'starts_at': starts, 'duration_minutes': 30})
    check('INSERT directo en appointments denegado', code in (401, 403), f'{code}')

    # --- cancelar y liberar hueco ---
    page.click('.cal-event')
    page.wait_for_selector('#detail-title')
    page.click('button:has-text("Cancelar cita")')
    page.fill('#confirm-reason', 'Paciente enfermo')
    page.click('.confirm-backdrop button:has-text("Cancelar cita")')
    page.wait_for_selector('.appt-status.appt-cancelled')
    check('cita cancelada', sql("select status||'|'||coalesce(cancel_reason,'')||'|'||cancelled_by from appointments") == 'cancelled|Paciente enfermo|clinic')
    code, body = api('POST', '/rest/v1/rpc/get_availability', tok, {'p_clinic': clinic, 'p_service': svc, 'p_professional': proA, 'p_from': MON, 'p_to': MON, 'p_duration_minutes': None, 'p_exclude_appointment': None})
    free = [x['slot_start'] for x in body]
    check('cancelar libera el hueco', any('T10:00:00' in s or 'T09:00:00' in s for s in free) and any(s.startswith(MON + 'T10:00') for s in free), str(free[:6]))
    page.click('.modal .icon-button[aria-label="Cerrar"]')
    check('cancelada oculta por defecto', page.locator('.cal-event').count() == 0)
    page.locator('label:has-text("Mostrar canceladas") input').check()
    page.wait_for_timeout(300)
    check('mostrar canceladas la enseña', page.locator('.cal-event.appt-cancelled').count() == 1)

    print('errors:', errors)
    b.close()
print(sum(1 for r in results if r[1]), '/', len(results))
