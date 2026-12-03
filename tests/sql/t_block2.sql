-- Regresión de la auditoría, bloque 2: M-02 (recordatorios), M-03 (citas existentes) y M-06 (privacidad)
\i t_helpers.sql
INSERT INTO auth.users(id,email) VALUES
 ('00000000-0000-4000-8000-000000000001','u1@a.com'),('00000000-0000-4000-8000-000000000002','u2@b.com'),
 ('00000000-0000-4000-8000-000000000003','recep@a.com');
\set U1 '''00000000-0000-4000-8000-000000000001'''
\set U2 '''00000000-0000-4000-8000-000000000002'''
\set UR '''00000000-0000-4000-8000-000000000003'''
SELECT (date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '10 days')::date AS d0 \gset

SELECT t.as_user(:U1);
SELECT public.create_clinic('Clínica Uno','clinica-uno') AS ca \gset
UPDATE public.clinic_settings SET notification_email='avisos@uno.example', send_client_emails=TRUE WHERE clinic_id=:'ca';
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','Ana','A') RETURNING id AS p1 \gset
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','Bea','B') RETURNING id AS p2 \gset
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','Carlos','C') RETURNING id AS p3 \gset
INSERT INTO public.services(clinic_id,name,duration_minutes,price) VALUES (:'ca','Servicio S',45,30) RETURNING id AS s1 \gset
INSERT INTO public.services(clinic_id,name,duration_minutes,price) VALUES (:'ca','Servicio S2',30,20) RETURNING id AS s2 \gset
INSERT INTO public.services(clinic_id,name,duration_minutes,price) VALUES (:'ca','Servicio S3',60,50) RETURNING id AS s3 \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES
 (:'ca',:'p1',:'s1'),(:'ca',:'p1',:'s2'),(:'ca',:'p1',:'s3'),(:'ca',:'p2',:'s1'),(:'ca',:'p2',:'s3'),(:'ca',:'p3',:'s2');
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute)
  SELECT :'ca',p,d,480,1200 FROM generate_series(1,7) d, unnest(ARRAY[:'p1',:'p2',:'p3']::uuid[]) p;
INSERT INTO public.clients(clinic_id,first_name,last_name,phone,email,notes) VALUES (:'ca','Rosa','Recordatorio','600000001','rosa@uno.example','Prefiere tarde') RETURNING id AS cr \gset
SELECT t.as_user(:U2);
SELECT public.create_clinic('Clínica Dos','clinica-dos') AS cb \gset
INSERT INTO public.clients(clinic_id,first_name,last_name,phone,email) VALUES (:'cb','Beto','Dos','600000999','beto@dos.example') RETURNING id AS cbx \gset
RESET ROLE;
INSERT INTO public.clinic_members(clinic_id,user_id,role) VALUES (:'ca',:UR,'receptionist');
SELECT private.platform_set_clinic_email(:'ca', TRUE, 500, 2000, 'pruebas');
SELECT private.platform_set_clinic_email(:'cb', TRUE, 500, 2000, 'pruebas');

CREATE OR REPLACE FUNCTION t.live_reminders(p uuid) RETURNS bigint LANGUAGE sql AS
$$ SELECT count(*) FROM public.email_outbox WHERE appointment_id=p AND kind='client_reminder' AND status IN ('pending','sending') $$;
CREATE OR REPLACE FUNCTION t.reminder_ok(p uuid) RETURNS boolean LANGUAGE sql AS $$
  SELECT count(*)=1 AND bool_and((o.payload->>'reminder_rev')::int = a.reminder_rev
         AND (o.payload->>'starts_at')::timestamptz = a.starts_at
         AND o.send_after = a.starts_at - interval '24 hours')
  FROM public.email_outbox o JOIN public.appointments a ON a.id=o.appointment_id
  WHERE o.appointment_id=p AND o.kind='client_reminder' AND o.status='pending' $$;

-- =====================================================================
-- M-02: recordatorios
-- =====================================================================
SELECT t.as_user(:U1);
SELECT public.create_appointment(:'ca',:'cr',:'p1',:'s1',((:'d0'::date + time '10:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS ar \gset
RESET ROLE;
SELECT t.chk('M-02: cita confirmada > 24 h: un recordatorio con su revisión', t.reminder_ok(:'ar'));
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'ar','pending');
RESET ROLE;
SELECT t.chk('M-02: al pasar a pendiente el recordatorio queda invalidado', t.live_reminders(:'ar')=0);
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'ar','confirmed');
RESET ROLE;
SELECT t.chk('M-02 (1): confirmada → pendiente → confirmada vuelve a programar el recordatorio', t.reminder_ok(:'ar'),
  (SELECT string_agg(kind||':'||status||':'||coalesce(dedupe_key,''),',') FROM public.email_outbox WHERE appointment_id=:'ar'));
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'ar','cancelled','prueba');
RESET ROLE;
SELECT t.chk('M-02: cancelar invalida el recordatorio', t.live_reminders(:'ar')=0);
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'ar','confirmed');
RESET ROLE;
SELECT t.chk('M-02 (2): confirmada → cancelada → confirmada de nuevo programa un recordatorio', t.reminder_ok(:'ar'));
SELECT t.as_user(:U1);
SELECT public.update_appointment(:'ar',:'cr',:'p1',:'s1',((:'d0'::date + time '12:00') AT TIME ZONE 'Europe/Madrid'),45,NULL);
RESET ROLE;
SELECT t.chk('M-02 (3): cambiar la hora deja un único recordatorio para la hora nueva', t.reminder_ok(:'ar'));
SELECT t.as_user(:U1);
SELECT public.update_appointment(:'ar',:'cr',:'p1',:'s1',((:'d0'::date + time '10:00') AT TIME ZONE 'Europe/Madrid'),45,NULL);
RESET ROLE;
SELECT t.chk('M-02 (3): volver a la hora original reprograma el recordatorio (antes chocaba con la clave antigua)', t.reminder_ok(:'ar'));
SELECT t.as_user(:U1);
SELECT public.update_appointment(:'ar',:'cr',:'p1',:'s1',((:'d0'::date + time '12:00') AT TIME ZONE 'Europe/Madrid'),45,NULL);
RESET ROLE;
SELECT t.as_user(:U1);
SELECT public.reassign_appointment(:'ar',:'p2');
RESET ROLE;
SELECT t.chk('M-02: cambiar de profesional reprograma el recordatorio con el profesional nuevo', t.reminder_ok(:'ar')
  AND (SELECT payload->>'professional_name' FROM public.email_outbox WHERE appointment_id=:'ar' AND kind='client_reminder' AND status='pending') LIKE 'Bea%');
SELECT count(*) AS rem_before, (SELECT reminder_rev FROM public.appointments WHERE id=:'ar') AS rev_before FROM public.email_outbox WHERE appointment_id=:'ar' AND kind='client_reminder' \gset
SELECT t.as_user(:U1);
SELECT public.update_appointment(:'ar',:'cr',:'p2',:'s1',((:'d0'::date + time '12:00') AT TIME ZONE 'Europe/Madrid'),45,'solo notas');
RESET ROLE;
SELECT t.chk('M-02: cambiar solo las notas no toca el recordatorio', t.reminder_ok(:'ar')
  AND (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ar' AND kind='client_reminder')=:rem_before
  AND (SELECT reminder_rev FROM public.appointments WHERE id=:'ar')=:rev_before);
-- (4) Muchos cambios seguidos: estado y hora alternados
SELECT set_config('t.ar', :'ar', false), set_config('t.d0', :'d0', false) \g /dev/null
SELECT t.as_user(:U1);
DO $$
DECLARE i int; v uuid := current_setting('t.ar')::uuid; d date := current_setting('t.d0')::date;
BEGIN
  FOR i IN 1..12 LOOP
    IF i % 3 = 0 THEN
      PERFORM public.update_appointment(v, (SELECT client_id FROM public.appointments WHERE id=v), (SELECT professional_id FROM public.appointments WHERE id=v),
        (SELECT service_id FROM public.appointments WHERE id=v), ((d + time '09:00') + (i % 4) * interval '1 hour') AT TIME ZONE 'Europe/Madrid', 45, NULL);
    ELSIF (SELECT status FROM public.appointments WHERE id=v) = 'confirmed' THEN
      PERFORM public.set_appointment_status(v, 'pending');
    ELSE
      PERFORM public.set_appointment_status(v, 'confirmed');
    END IF;
  END LOOP;
  IF (SELECT status FROM public.appointments WHERE id=v) <> 'confirmed' THEN PERFORM public.set_appointment_status(v, 'confirmed'); END IF;
END $$;
RESET ROLE;
SELECT t.chk('M-02 (4): tras muchos cambios seguidos hay exactamente un recordatorio vivo y es el de la revisión actual', t.reminder_ok(:'ar'),
  (SELECT string_agg(status||':'||coalesce(last_error,''),',') FROM public.email_outbox WHERE appointment_id=:'ar' AND kind='client_reminder'));
SELECT t.chk('M-02: ningún recordatorio de esa cita quedó bloqueado por los límites', NOT EXISTS (SELECT 1 FROM public.email_outbox WHERE appointment_id=:'ar' AND kind='client_reminder' AND status='blocked'));
SELECT t.chk('M-02: sin claves de deduplicación repetidas', (SELECT count(*) = count(DISTINCT dedupe_key) FROM public.email_outbox WHERE appointment_id=:'ar' AND kind='client_reminder'));
SELECT t.chk('M-02: la revisión no se puede fijar a mano', t.err(format($$UPDATE public.appointments SET reminder_rev = 999 WHERE id=%L$$,:'ar')) IS NULL
  AND (SELECT reminder_rev < 999 FROM public.appointments WHERE id=:'ar'));
-- Al enviar: un recordatorio de una revisión anterior no sale aunque siga en cola
INSERT INTO public.email_outbox(clinic_id, appointment_id, kind, to_email, payload, send_after)
SELECT a.clinic_id, a.id, 'client_reminder', 'rosa@uno.example', private.appointment_payload(a) || jsonb_build_object('event','reminder','reminder_rev', a.reminder_rev - 1), now() - interval '1 minute'
FROM public.appointments a WHERE a.id=:'ar';
UPDATE public.email_outbox SET send_after = now() - interval '1 minute' WHERE appointment_id=:'ar' AND kind='client_reminder' AND status='pending' AND (payload->>'reminder_rev')::int = (SELECT reminder_rev FROM public.appointments WHERE id=:'ar');
SELECT t.as_n8n();
SELECT string_agg((payload->>'reminder_rev'), ',') AS sent_revs FROM public.claim_email_outbox(50, 'https://bizflow.example') WHERE kind='client_reminder' \gset
RESET ROLE;
SELECT t.chk('M-02: al enviar solo sale el recordatorio de la revisión vigente', :'sent_revs' = (SELECT reminder_rev::text FROM public.appointments WHERE id=:'ar'), :'sent_revs');
SELECT t.chk('M-02: el de la revisión anterior queda cancelado', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ar' AND kind='client_reminder' AND status='cancelled' AND last_error LIKE 'La cita ya no requiere%')>=1);
-- Hora con muchas confirmaciones: los recordatorios no se pierden por el límite de encolado
SELECT private.platform_set_clinic_email(:'ca', TRUE, 3, 2000, 'pruebas hora llena');
SELECT t.as_user(:U1);
INSERT INTO public.clients(clinic_id,first_name,last_name,email) SELECT :'ca','Lote',g::text,'lote'||g||'@uno.example' FROM generate_series(1,4) g;
SELECT count(public.create_appointment(:'ca', c.id, :'p3', :'s2', ((:'d0'::date + 3 + time '09:00') AT TIME ZONE 'Europe/Madrid') + (c.last_name::int) * interval '1 hour', NULL,NULL,NULL,'confirmed'))
FROM public.clients c WHERE c.clinic_id=:'ca' AND c.first_name='Lote';
RESET ROLE;
SELECT t.chk('M-02: con la hora llena los recordatorios quedan programados (4/4)', (SELECT count(*) FROM public.email_outbox o JOIN public.clients c ON c.email=o.to_email WHERE c.first_name='Lote' AND o.kind='client_reminder' AND o.status='pending')=4);
UPDATE public.email_outbox SET send_after = now() - interval '1 minute' WHERE kind='client_reminder' AND status='pending' AND to_email LIKE 'lote%';
SELECT t.as_n8n();
SELECT count(*) AS lote_sent FROM public.claim_email_outbox(50, 'https://bizflow.example') WHERE kind='client_reminder' AND to_email LIKE 'lote%' \gset
RESET ROLE;
SELECT t.chk('M-02/A-01: al enviar se respeta el límite por hora (el resto se aplaza, no se pierde)', :lote_sent <= 3
  AND (SELECT count(*) FROM public.email_outbox WHERE kind='client_reminder' AND to_email LIKE 'lote%' AND status='pending' AND last_error LIKE 'Aplazado%') >= 1);
SELECT private.platform_set_clinic_email(:'ca', TRUE, 500, 2000, 'pruebas');

-- =====================================================================
-- M-03: citas existentes frente a cambios en servicios y profesionales
-- =====================================================================
SELECT t.as_user(:U1);
INSERT INTO public.clients(clinic_id,first_name,last_name,phone) VALUES (:'ca','Mario','M3','600000003') RETURNING id AS cm \gset
SELECT public.create_appointment(:'ca',:'cm',:'p1',:'s1',((:'d0'::date + 1 + time '09:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS x1 \gset
SELECT public.create_appointment(:'ca',:'cm',:'p1',:'s3',((:'d0'::date + 1 + time '12:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS x3 \gset
SELECT public.create_appointment(:'ca',:'cm',:'p1',:'s2',((:'d0'::date + 1 + time '15:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS x2 \gset
-- 1) El servicio S deja de ofrecerse (desactivado)
UPDATE public.services SET active=FALSE WHERE id=:'s1';
SELECT t.chk('M-03: servicio desactivado: no se pueden crear citas nuevas con él',
  t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L::timestamptz)$$,:'ca',:'cm',:'p1',:'s1',((:'d0'::date + 2 + time '09:00') AT TIME ZONE 'Europe/Madrid'))) LIKE 'BZ001%desactivado%');
SELECT t.chk('M-03: servicio desactivado: no aparece disponibilidad para citas nuevas',
  (SELECT count(*) FROM public.get_availability(:'ca',:'s1',NULL,(:'d0'::date+2),(:'d0'::date+2)))=0);
SELECT t.chk('M-03: servicio desactivado: la cita existente se puede mover', t.err(format($$SELECT public.update_appointment(%L,%L,%L,%L,%L::timestamptz,45,NULL)$$,
  :'x1',:'cm',:'p1',:'s1',((:'d0'::date + 1 + time '10:00') AT TIME ZONE 'Europe/Madrid'))) IS NULL);
SELECT t.chk('M-03: servicio desactivado: la disponibilidad para editar esa cita sí aparece',
  (SELECT count(*) FROM public.get_availability(:'ca',:'s1',:'p1',(:'d0'::date+1),(:'d0'::date+1),NULL,:'x1'))>0);
SELECT t.chk('M-03: servicio desactivado: reasignar a quien lo ofrece está permitido', t.err(format($$SELECT public.reassign_appointment(%L,%L)$$,:'x1',:'p2')) IS NULL);
SELECT t.chk('M-03: servicio desactivado: reasignar a quien no lo ofrece se rechaza', t.err(format($$SELECT public.reassign_appointment(%L,%L)$$,:'x1',:'p3')) LIKE 'BZ001%no ofrece este servicio%');
SELECT t.chk('M-03: cambiar la cita a un servicio desactivado se rechaza', t.err(format($$SELECT public.update_appointment(%L,%L,%L,%L,%L::timestamptz,45,NULL)$$,
  :'x2',:'cm',:'p1',:'s1',((:'d0'::date + 1 + time '15:00') AT TIME ZONE 'Europe/Madrid'))) LIKE 'BZ001%desactivado%');
SELECT public.set_appointment_status(:'x1','cancelled','x');
SELECT t.chk('M-03: servicio desactivado: cancelar y reabrir la cita existente funciona', t.err(format($$SELECT public.set_appointment_status(%L,'confirmed')$$,:'x1')) IS NULL);
-- 2) El profesional deja de ofrecer un servicio (se borra la relación)
DELETE FROM public.professional_services WHERE professional_id=:'p1' AND service_id=:'s2';
SELECT t.chk('M-03: sin relación profesional-servicio: no hay citas nuevas con esa combinación',
  t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L::timestamptz)$$,:'ca',:'cm',:'p1',:'s2',((:'d0'::date + 2 + time '11:00') AT TIME ZONE 'Europe/Madrid'))) LIKE 'BZ001%no ofrece%');
SELECT t.chk('M-03: sin relación: la cita existente se puede mover con el mismo profesional', t.err(format($$SELECT public.update_appointment(%L,%L,%L,%L,%L::timestamptz,30,NULL)$$,
  :'x2',:'cm',:'p1',:'s2',((:'d0'::date + 1 + time '16:00') AT TIME ZONE 'Europe/Madrid'))) IS NULL);
SELECT t.chk('M-03: sin relación: la disponibilidad para editarla incluye a su profesional',
  (SELECT count(*) FROM public.get_availability(:'ca',:'s2',:'p1',(:'d0'::date+1),(:'d0'::date+1),NULL,:'x2'))>0
  AND (SELECT count(*) FROM public.get_availability(:'ca',:'s2',:'p1',(:'d0'::date+1),(:'d0'::date+1)))=0);
SELECT public.set_appointment_status(:'x2','cancelled','x');
SELECT t.chk('M-03: sin relación: reabrir la cita existente funciona', t.err(format($$SELECT public.set_appointment_status(%L,'pending')$$,:'x2')) IS NULL);
SELECT t.chk('M-03: sin relación: cambiar el servicio a uno que el profesional sí ofrece funciona', t.err(format($$SELECT public.update_appointment(%L,%L,%L,%L,%L::timestamptz,60,NULL)$$,
  :'x2',:'cm',:'p1',:'s3',((:'d0'::date + 1 + time '16:00') AT TIME ZONE 'Europe/Madrid'))) IS NULL);
-- 3) El servicio se borra del catálogo: la cita conserva su copia
SELECT public.create_appointment(:'ca',:'cm',:'p2',:'s3',((:'d0'::date + 4 + time '09:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS xd \gset
DELETE FROM public.professional_services WHERE service_id=:'s3';
SELECT t.chk('M-03: un servicio con citas se puede borrar', t.err(format($$DELETE FROM public.services WHERE id=%L$$,:'s3')) IS NULL);
SELECT t.chk('M-03: la cita conserva el nombre, duración y precio del servicio', (SELECT service_id IS NULL AND service_name='Servicio S3' AND service_price=50 AND duration_minutes=60 FROM public.appointments WHERE id=:'xd'));
SELECT t.chk('M-03: servicio borrado: la cita se puede mover', t.err(format($$SELECT public.update_appointment(%L,%L,%L,NULL,%L::timestamptz,60,NULL)$$,
  :'xd',:'cm',:'p2',((:'d0'::date + 4 + time '11:00') AT TIME ZONE 'Europe/Madrid'))) IS NULL);
SELECT t.chk('M-03: servicio borrado: disponibilidad para editarla (duración de la cita)',
  (SELECT count(*) FROM public.get_availability(:'ca',NULL,:'p2',(:'d0'::date+4),(:'d0'::date+4),NULL,:'xd'))>0);
SELECT t.chk('M-03: servicio borrado: reasignar se rechaza con un motivo claro', t.err(format($$SELECT public.reassign_appointment(%L,%L)$$,:'xd',:'p1')) LIKE 'BZ001%ya no existe en el catálogo%');
SELECT public.set_appointment_status(:'xd','cancelled','x');
SELECT t.chk('M-03: servicio borrado: cancelar y reabrir funciona', t.err(format($$SELECT public.set_appointment_status(%L,'confirmed')$$,:'xd')) IS NULL);
SELECT t.chk('M-03: el historial se conserva', (SELECT count(*) FROM public.appointment_history WHERE appointment_id=:'xd')>=3);
-- 4) Profesional desactivado
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (:'ca',:'p1',:'s2') ON CONFLICT DO NOTHING;
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (:'ca',:'p3',:'s2') ON CONFLICT DO NOTHING;
SELECT public.create_appointment(:'ca',:'cm',:'p1',:'s2',((:'d0'::date + 5 + time '09:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS xp \gset
SELECT public.create_appointment(:'ca',:'cm',:'p1',:'s2',((:'d0'::date + 5 + time '11:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS xq \gset
INSERT INTO public.clients(clinic_id,first_name,last_name,phone) VALUES (:'ca','Otro','Cliente','600000004') RETURNING id AS co \gset
SELECT public.create_appointment(:'ca',:'co',:'p3',:'s2',((:'d0'::date + 5 + time '11:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS xo \gset
UPDATE public.professionals SET active=FALSE WHERE id=:'p1';
SELECT t.chk('M-03: profesional desactivado: mover la cita con él pide reasignarla', t.err(format($$SELECT public.update_appointment(%L,%L,%L,%L,%L::timestamptz,30,NULL)$$,
  :'xp',:'cm',:'p1',:'s2',((:'d0'::date + 5 + time '10:00') AT TIME ZONE 'Europe/Madrid'))) LIKE 'BZ001%reasigna%');
SELECT t.chk('M-03: profesional desactivado: cambiar solo las notas funciona', t.err(format($$SELECT public.update_appointment(%L,%L,%L,%L,%L::timestamptz,30,'nota')$$,
  :'xp',:'cm',:'p1',:'s2',((:'d0'::date + 5 + time '09:00') AT TIME ZONE 'Europe/Madrid'))) IS NULL);
SELECT t.chk('M-03: profesional desactivado: reasignar a otro válido y libre funciona', t.err(format($$SELECT public.reassign_appointment(%L,%L)$$,:'xp',:'p3')) IS NULL);
SELECT t.chk('M-03: reasignar exige disponibilidad del nuevo profesional', t.err(format($$SELECT public.reassign_appointment(%L,%L)$$,:'xq',:'p3')) LIKE 'BZ001%ya tiene una cita%');
UPDATE public.professionals SET active=TRUE WHERE id=:'p1';
UPDATE public.services SET active=TRUE WHERE id=:'s1';
-- Reserva pública: las combinaciones retiradas no se ofrecen
UPDATE public.clinic_settings SET public_booking_enabled=TRUE, min_notice_hours=0 WHERE clinic_id=:'ca';
UPDATE public.services SET active=FALSE WHERE id=:'s2';
RESET ROLE;
SELECT t.as_service();
SELECT t.chk('M-03: la reserva online no ofrece servicios desactivados', NOT (public.public_clinic_info('clinica-uno')->'services' @> jsonb_build_array(jsonb_build_object('id', :'s2'::text)))
  AND (public.public_create_booking('clinica-uno',:'s2',NULL,((:'d0'::date + 6 + time '09:00') AT TIME ZONE 'Europe/Madrid'),'X','Y','600111222','xy@uno.example')->>'code')='unavailable');
RESET ROLE;

-- =====================================================================
-- M-06: privacidad, anonimización y retención
-- =====================================================================
UPDATE public.services SET active=TRUE WHERE id=:'s2';
-- Cliente con historial: cita pasada con notas, cita cancelada con motivo, solicitud con análisis,
-- notificaciones, correos y enlaces de cancelación
INSERT INTO public.clients(clinic_id,first_name,last_name,phone,email,notes)
VALUES (:'ca','Penélope','Privada','611222333','penelope.privada@uno.example','Nota sensible de contacto') RETURNING id AS cp \gset
INSERT INTO public.appointments(clinic_id,client_id,professional_id,service_id,service_name,service_duration_minutes,service_price,starts_at,duration_minutes,buffer_minutes,status,notes)
VALUES (:'ca',:'cp',:'p2',:'s1','Servicio S',45,30, now() - interval '40 days', 45, 0, 'completed', 'Nota de cita de Penélope') RETURNING id AS pa1 \gset
SELECT t.as_user(:U1);
SELECT public.create_appointment(:'ca',:'cp',:'p3',:'s2',((:'d0'::date + 7 + time '09:00') AT TIME ZONE 'Europe/Madrid'),NULL,'Otra nota de Penélope',NULL,'confirmed') AS pa2 \gset
SELECT public.update_appointment(:'pa2',:'cp',:'p3',:'s2',((:'d0'::date + 7 + time '09:00') AT TIME ZONE 'Europe/Madrid'),30,'Nota cambiada de Penélope');
RESET ROLE;
INSERT INTO public.requests(user_id, clinic_id, client_id, first_name, last_name, email, phone, service, message)
VALUES (:U1, :'ca', :'cp', 'Penélope', 'Privada', 'penelope.privada@uno.example', '611222333', 'Fisio', 'Me duele la rodilla izquierda') RETURNING id AS preq \gset
INSERT INTO public.requests(user_id, clinic_id, first_name, last_name, email, phone, service, message)
VALUES (:U1, :'ca', 'Penélope', 'P', 'PENELOPE.PRIVADA@uno.example', NULL, 'Fisio', 'Otra consulta') RETURNING id AS preq2 \gset
INSERT INTO public.request_analyses(request_id, user_id, summary, priority, category, reason, suggested_reply)
VALUES (:'preq', :U1, 'Penélope refiere dolor de rodilla', 'Media', 'Consulta', 'Dolor de rodilla', 'Hola Penélope');
SELECT t.as_n8n();
SELECT count(*) FROM public.claim_email_outbox(50, 'https://bizflow.example') \g /dev/null
RESET ROLE;
SELECT t.as_user(:U1);
SELECT t.chk('M-06: con citas futuras activas no se puede anonimizar', t.err(format($$SELECT public.anonymize_client(%L)$$,:'cp')) LIKE 'BZ002%citas futuras%');
SELECT public.set_appointment_status(:'pa2','cancelled','Motivo con el nombre Penélope');
SELECT t.chk('M-06: la conservación exige motivo', t.err(format($$SELECT public.set_client_retention_hold(%L, TRUE, '')$$,:'cp')) LIKE 'BZ001%');
SELECT public.set_client_retention_hold(:'cp', TRUE, 'Reclamación en curso');
SELECT t.chk('M-06: con conservación activa no se puede anonimizar ni eliminar', t.err(format($$SELECT public.anonymize_client(%L)$$,:'cp')) LIKE 'BZ002%conservar%'
  AND t.err(format($$SELECT public.delete_client(%L)$$,:'cp')) LIKE 'BZ002%conservar%');
SELECT t.chk('M-06: las columnas de privacidad no se cambian a mano', t.err(format($$UPDATE public.clients SET retention_hold=FALSE WHERE id=%L$$,:'cp')) LIKE '42501%'
  AND t.err(format($$UPDATE public.clients SET anonymized_at=now() WHERE id=%L$$,:'cp')) LIKE '42501%');
SELECT public.set_client_retention_hold(:'cp', FALSE, 'Resuelta');
RESET ROLE;
SELECT t.as_user(:UR);
SELECT t.chk('M-06: recepción no puede anonimizar', t.err(format($$SELECT public.anonymize_client(%L)$$,:'cp')) LIKE '42501%');
RESET ROLE;
SELECT t.as_user(:U2);
SELECT t.chk('Aislamiento: otra clínica no puede anonimizar ni ver la vista previa', t.err(format($$SELECT public.anonymize_client(%L)$$,:'cp')) LIKE '42501%'
  AND t.err(format($$SELECT public.retention_preview(%L)$$,:'ca')) LIKE '42501%'
  AND t.err(format($$SELECT public.delete_client(%L)$$,:'cp')) LIKE '42501%');
SELECT t.chk('Aislamiento: otra clínica no ve el registro de privacidad', (SELECT count(*) FROM public.privacy_log WHERE clinic_id=:'ca')=0);
RESET ROLE;
SELECT t.as_user(:U1);
SELECT public.appointment_stats(:'ca', (now() - interval '60 days')::date, (now() + interval '60 days')::date, NULL) AS stats_before \gset
SELECT public.anonymize_client(:'cp', 'Solicitud de supresión del interesado');
RESET ROLE;
SELECT t.chk('M-06: el cliente queda anonimizado', (SELECT first_name='Cliente' AND last_name='anonimizado' AND phone IS NULL AND email IS NULL AND notes IS NULL AND anonymized_at IS NOT NULL FROM public.clients WHERE id=:'cp'));
SELECT t.chk('M-06: las citas se conservan (agenda y estadísticas)', (SELECT count(*) FROM public.appointments WHERE client_id=:'cp')=2
  AND (SELECT service_name FROM public.appointments WHERE id=:'pa1')='Servicio S');
SELECT t.as_user(:U1);
SELECT t.chk('M-06: las estadísticas no cambian', public.appointment_stats(:'ca', (now() - interval '60 days')::date, (now() + interval '60 days')::date, NULL)::text = :'stats_before');
RESET ROLE;
SELECT t.chk('M-06: no queda ningún rastro del nombre, correo, teléfono ni textos libres', NOT EXISTS (
  SELECT 1 FROM (
    SELECT row_to_json(c)::text AS x FROM public.clients c WHERE c.id=:'cp'
    UNION ALL SELECT row_to_json(a)::text FROM public.appointments a WHERE a.client_id=:'cp'
    UNION ALL SELECT row_to_json(h)::text FROM public.appointment_history h JOIN public.appointments a ON a.id=h.appointment_id WHERE a.client_id=:'cp'
    UNION ALL SELECT row_to_json(n)::text FROM public.notifications n JOIN public.appointments a ON a.id=n.appointment_id WHERE a.client_id=:'cp'
    UNION ALL SELECT row_to_json(o)::text FROM public.email_outbox o JOIN public.appointments a ON a.id=o.appointment_id WHERE a.client_id=:'cp'
    UNION ALL SELECT row_to_json(r)::text FROM public.requests r WHERE r.id IN (:'preq', :'preq2')
  ) z WHERE z.x ~* '(Pen[eé]lope|Privada|611222333|penelope|rodilla|Nota sensible|Nota de cita|Nota cambiada|Motivo con)'),
  (SELECT string_agg(left(x,120),' | ') FROM (SELECT row_to_json(h)::text AS x FROM public.appointment_history h JOIN public.appointments a ON a.id=h.appointment_id WHERE a.client_id=:'cp') q WHERE x ~* 'Pen'));
SELECT t.chk('M-06: los análisis de IA de sus solicitudes se eliminan', (SELECT count(*) FROM public.request_analyses WHERE request_id IN (:'preq', :'preq2'))=0);
SELECT t.chk('M-06: los enlaces de cancelación/verificación se eliminan', (SELECT count(*) FROM public.appointment_cancel_tokens t2 JOIN public.appointments a ON a.id=t2.appointment_id WHERE a.client_id=:'cp')=0);
SELECT t.chk('M-06: queda registrada la acción (sin datos personales)', (SELECT count(*) FROM public.privacy_log WHERE client_id=:'cp' AND action='anonymize' AND actor=:U1 AND reason='Solicitud de supresión del interesado')=1
  AND (SELECT count(*) FROM public.privacy_log WHERE client_id=:'cp' AND action IN ('hold_on','hold_off'))=2);
SELECT t.as_user(:U1);
SELECT t.chk('M-06: un cliente anonimizado no se puede volver a identificar', t.err(format($$UPDATE public.clients SET first_name='Penélope' WHERE id=%L$$,:'cp')) LIKE 'BZ002%');
SELECT t.chk('M-06: anonimizar dos veces se rechaza', t.err(format($$SELECT public.anonymize_client(%L)$$,:'cp')) LIKE 'BZ002%ya está anonimizado%');
SELECT t.chk('M-06: un cliente con citas no se puede eliminar (se anonimiza)', t.err(format($$SELECT public.delete_client(%L)$$,:'cp')) LIKE 'BZ002%Anonimízalo%');
SELECT t.chk('M-06: la exportación sigue funcionando y muestra el cliente anonimizado', (public.export_clinic_data(:'ca')::text LIKE '%anonimizado%'));
-- Eliminación de un cliente sin citas
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'ca','Sin','Citas','sin.citas@uno.example') RETURNING id AS cs \gset
RESET ROLE;
INSERT INTO public.requests(user_id, clinic_id, client_id, first_name, last_name, email, service, message)
VALUES (:U1, :'ca', :'cs', 'Sin', 'Citas', 'sin.citas@uno.example', 'Fisio', 'Mensaje de Sin Citas') RETURNING id AS sreq \gset
SELECT t.as_user(:U1);
SELECT public.delete_client(:'cs', 'Alta por error');
RESET ROLE;
SELECT t.chk('M-06: eliminar un cliente sin citas lo borra y anonimiza sus solicitudes', NOT EXISTS (SELECT 1 FROM public.clients WHERE id=:'cs')
  AND (SELECT email='anonimizado@anonimizado.invalid' AND message IS NULL FROM public.requests WHERE id=:'sreq')
  AND (SELECT count(*) FROM public.privacy_log WHERE client_id=:'cs' AND action='delete')=1);

-- Fallo definitivo de envío: no conserva el contenido
INSERT INTO public.email_outbox(clinic_id, kind, to_email, payload, status, attempts, claimed_at)
VALUES (:'ca','clinic_requested','avisos@uno.example','{"x":"contenido"}','sending',5, now()) RETURNING id AS fo \gset
SELECT t.as_n8n();
SELECT public.mark_email_outbox(:'fo', FALSE, 'error SMTP');
RESET ROLE;
SELECT t.chk('M-06: un correo fallido definitivamente no conserva su contenido', (SELECT status='failed' AND payload='{}'::jsonb FROM public.email_outbox WHERE id=:'fo'));

-- Retención técnica
SELECT t.chk('M-06: plazos técnicos por defecto (correos 30 días, notificaciones leídas 90) y sin anonimización automática',
  (SELECT email_log_retention_days=30 AND notification_retention_days=90 AND client_inactivity_anonymize_days IS NULL FROM public.clinic_settings WHERE clinic_id=:'ca'));
SELECT t.as_user(:U1);
SELECT t.chk('M-06: el admin puede ajustar los plazos y desactivarlos', t.err(format($$UPDATE public.clinic_settings SET email_log_retention_days=NULL, notification_retention_days=30 WHERE clinic_id=%L$$,:'ca')) IS NULL);
SELECT t.chk('M-06: plazos fuera de rango rechazados', t.err(format($$UPDATE public.clinic_settings SET client_inactivity_anonymize_days=5 WHERE clinic_id=%L$$,:'ca')) LIKE '23514%');
UPDATE public.clinic_settings SET email_log_retention_days=30, notification_retention_days=90 WHERE clinic_id=:'ca';
RESET ROLE;
SELECT t.as_user(:UR);
SELECT t.chk('M-06: recepción no puede cambiar los plazos', (SELECT count(*) FROM (SELECT 1) z) = 1 AND t.err(format($$UPDATE public.clinic_settings SET email_log_retention_days=2 WHERE clinic_id=%L$$,:'ca')) IS NULL
  AND (SELECT email_log_retention_days FROM public.clinic_settings WHERE clinic_id=:'ca')=30);
RESET ROLE;
-- Datos técnicos antiguos y recientes
INSERT INTO public.email_outbox(clinic_id, kind, to_email, payload, status, created_at, sent_at)
VALUES (:'ca','clinic_requested','viejo@uno.example','{}','sent', now()-interval '40 days', now()-interval '40 days'),
       (:'ca','clinic_requested','reciente@uno.example','{}','sent', now()-interval '5 days', now()-interval '5 days'),
       (:'ca','clinic_requested','pendiente@uno.example','{"a":1}','pending', now()-interval '40 days', NULL),
       (:'cb','clinic_requested','otraclinica@dos.example','{}','sent', now()-interval '40 days', now()-interval '40 days');
INSERT INTO public.notifications(clinic_id, kind, title, body, created_at, read_at)
VALUES (:'ca','appointment_requested','Vieja leída','x', now()-interval '100 days', now()-interval '99 days'),
       (:'ca','appointment_requested','Vieja sin leer','x', now()-interval '100 days', NULL),
       (:'ca','appointment_requested','Reciente leída','x', now()-interval '10 days', now()-interval '9 days');
-- Cliente inactivo (sin actividad desde hace 3 años) y otros que no deben tocarse
INSERT INTO public.clients(clinic_id,first_name,last_name,email,created_at,updated_at) VALUES (:'ca','Inactivo','Viejo','inactivo@uno.example', now()-interval '3 years', now()-interval '3 years') RETURNING id AS ci \gset
INSERT INTO public.clients(clinic_id,first_name,last_name,email,created_at,updated_at) VALUES (:'ca','Inactivo','Conservado','conservado@uno.example', now()-interval '3 years', now()-interval '3 years') RETURNING id AS ch \gset
INSERT INTO public.clients(clinic_id,first_name,last_name,email,created_at,updated_at) VALUES (:'cb','Inactivo','OtraClinica','inactivo@dos.example', now()-interval '3 years', now()-interval '3 years') RETURNING id AS cio \gset
-- (updated_at lo fija un trigger: para simular el paso del tiempo se desactivan los triggers en esta sesión)
SET session_replication_role = replica;
UPDATE public.clients SET created_at=now()-interval '3 years', updated_at=now()-interval '3 years' WHERE id IN (:'ci',:'ch',:'cio');
SET session_replication_role = origin;
SELECT t.as_user(:U1);
SELECT public.set_client_retention_hold(:'ch', TRUE, 'Obligación legal de la clínica');
RESET ROLE;
SET session_replication_role = replica;
UPDATE public.clients SET updated_at=now()-interval '3 years' WHERE id=:'ch';
SET session_replication_role = origin;
SELECT (SELECT count(*) FROM public.appointments) AS appts_before, (SELECT count(*) FROM public.clients) AS clients_before \gset
SELECT t.as_service();
SELECT public.run_retention() AS r1 \gset
RESET ROLE;
SELECT t.chk('M-06: sin configuración, la tarea NO anonimiza clientes inactivos', (SELECT anonymized_at IS NULL FROM public.clients WHERE id=:'ci') AND (:'r1'::jsonb->>'clients_anonymized')='0', :'r1');
SELECT t.chk('M-06: borra correos finalizados antiguos y conserva recientes y pendientes', NOT EXISTS (SELECT 1 FROM public.email_outbox WHERE to_email='viejo@uno.example')
  AND EXISTS (SELECT 1 FROM public.email_outbox WHERE to_email='reciente@uno.example') AND EXISTS (SELECT 1 FROM public.email_outbox WHERE to_email='pendiente@uno.example'));
SELECT t.chk('M-06: borra notificaciones leídas antiguas y conserva las no leídas', NOT EXISTS (SELECT 1 FROM public.notifications WHERE title='Vieja leída')
  AND EXISTS (SELECT 1 FROM public.notifications WHERE title='Vieja sin leer') AND EXISTS (SELECT 1 FROM public.notifications WHERE title='Reciente leída'));
SELECT t.chk('M-06: la tarea nunca borra citas ni clientes', (SELECT count(*) FROM public.appointments)=:appts_before AND (SELECT count(*) FROM public.clients)=:clients_before);
-- La clínica A activa la anonimización por inactividad (2 años); la B no
SELECT t.as_user(:U1);
SELECT public.retention_preview(:'ca') AS prev0 \gset
UPDATE public.clinic_settings SET client_inactivity_anonymize_days=730 WHERE clinic_id=:'ca';
SELECT public.retention_preview(:'ca') AS prev \gset
RESET ROLE;
SELECT t.chk('M-06: la vista previa cuenta los candidatos antes de actuar', (:'prev0'::jsonb->>'clients_to_anonymize')='0' AND (:'prev'::jsonb->>'clients_to_anonymize')::int >= 1, :'prev');
SELECT t.as_service();
SELECT public.run_retention() AS r2 \gset
RESET ROLE;
SELECT t.chk('M-06: con el plazo configurado, anonimiza al cliente inactivo', (SELECT anonymized_at IS NOT NULL AND email IS NULL FROM public.clients WHERE id=:'ci')
  AND (SELECT count(*) FROM public.privacy_log WHERE client_id=:'ci' AND action='auto_anonymize' AND actor IS NULL)=1, :'r2');
SELECT t.chk('M-06: respeta la conservación (legal hold)', (SELECT anonymized_at IS NULL AND email IS NOT NULL FROM public.clients WHERE id=:'ch'));
SELECT t.chk('Aislamiento: no anonimiza clientes de otra clínica que no lo ha configurado', (SELECT anonymized_at IS NULL AND email IS NOT NULL FROM public.clients WHERE id=:'cio'));
SELECT t.chk('M-06: no anonimiza clientes con actividad reciente', (SELECT anonymized_at IS NULL FROM public.clients WHERE id=:'cr'));
SELECT t.as_user(:U1);
SELECT t.chk('M-06: run_retention no la puede ejecutar un usuario', t.err('SELECT public.run_retention()') LIKE '42501%');
RESET ROLE;
SELECT t.as_anon();
SELECT t.chk('M-06: ni un anónimo', t.err('SELECT public.run_retention()') LIKE '42501%' AND t.err(format($$SELECT public.anonymize_client(%L)$$,:'ci')) LIKE '42501%');
RESET ROLE;

\o
SELECT count(*) FILTER (WHERE ok) AS pass, count(*) FILTER (WHERE NOT ok) AS fail FROM t.results;
SELECT n, name, detail FROM t.results WHERE NOT ok ORDER BY n;
