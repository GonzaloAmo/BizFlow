\i t_helpers.sql
INSERT INTO auth.users(id,email) VALUES ('00000000-0000-4000-8000-000000000001','u1@a.com'),('00000000-0000-4000-8000-000000000002','u2@b.com');
\set U1 '''00000000-0000-4000-8000-000000000001'''
\set U2 '''00000000-0000-4000-8000-000000000002'''
SELECT t.as_user(:U1);
SELECT public.create_clinic('Clínica Notif','clinica-notif') AS ca \gset
SELECT t.as_user(:U2);
SELECT public.create_clinic('Otra Clínica','otra-clinica') AS cb \gset
-- A-01: el envío de correos se habilita con la operación de plataforma (como propietario de la BD)
RESET ROLE;
SELECT private.platform_set_clinic_email(:'ca', TRUE, 200, 1000, 'pruebas');
SELECT t.as_user(:U1);
UPDATE public.clinic_settings SET notification_email='Aviso@Clinica.com' WHERE clinic_id=:'ca';
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','Ana','Pérez') RETURNING id AS pa1 \gset
SELECT id AS s45 FROM public.services WHERE clinic_id=:'ca' AND name='Fisioterapia general' \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (:'ca',:'pa1',:'s45');
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute) SELECT :'ca',:'pa1',d,480,1200 FROM generate_series(1,7) d;
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'ca','Carla','Soto','Carla@Mail.com') RETURNING id AS c1 \gset
INSERT INTO public.clients(clinic_id,first_name,last_name,phone) VALUES (:'ca','Sin','Correo','600111222') RETURNING id AS c2 \gset
RESET ROLE;
SELECT (date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '10 days')::date AS d0 \gset
SELECT ((:'d0'::date + time '10:00') AT TIME ZONE 'Europe/Madrid') AS t10 \gset
SELECT ((:'d0'::date + time '12:00') AT TIME ZONE 'Europe/Madrid') AS t12 \gset
SELECT ((:'d0'::date + time '15:00') AT TIME ZONE 'Europe/Madrid') AS t15 \gset

-- ===== 1. Cita nueva pendiente =====
SELECT t.as_user(:U1);
SELECT public.create_appointment(:'ca',:'c1',:'pa1',:'s45',:'t10') AS ap1 \gset
RESET ROLE;
SELECT t.chk('nueva cita: notificación interna "requested"', (SELECT count(*) FROM public.notifications WHERE appointment_id=:'ap1' AND kind='appointment_requested')=1);
SELECT t.chk('nueva cita: correo a la clínica (en minúsculas)', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='clinic_requested' AND to_email='aviso@clinica.com')=1);
SELECT t.chk('nueva cita: correo "recibida" al cliente', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_received' AND to_email='carla@mail.com')=1);
SELECT t.chk('nueva cita pendiente: sin recordatorio', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_reminder')=0);
SELECT t.chk('el payload tiene fecha en español y zona horaria', (SELECT payload->>'date_text' ~ '^[a-záéíóú]+ [0-9]+ de [a-z]+ de 20[0-9]{2}$' AND payload->>'time_text'='10:00' AND payload->>'timezone'='Europe/Madrid' FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_received'), (SELECT payload::text FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_received'));

-- ===== 2. Confirmación =====
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'ap1','confirmed');
RESET ROLE;
SELECT t.chk('confirmar: notificación y correos clínica+cliente', (SELECT count(*) FROM public.notifications WHERE appointment_id=:'ap1' AND kind='appointment_confirmed')=1 AND (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind IN ('clinic_confirmed','client_confirmed'))=2);
SELECT t.chk('confirmar: recordatorio programado 24 h antes', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_reminder' AND status='pending' AND send_after=:'t10'::timestamptz - interval '24 hours')=1);

-- ===== 3. Modificación: el recordatorio se actualiza =====
SELECT t.as_user(:U1);
SELECT public.update_appointment(:'ap1',:'c1',:'pa1',:'s45',:'t12',45,NULL);
RESET ROLE;
SELECT t.chk('modificar: correos de modificación con la hora anterior', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind IN ('clinic_modified','client_modified'))=2 AND (SELECT payload->>'previous_when' LIKE '%a las 10:00' FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_modified'));
SELECT t.chk('modificar: recordatorio antiguo invalidado y uno nuevo pendiente', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_reminder' AND status='cancelled')=1 AND (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_reminder' AND status='pending' AND send_after=:'t12'::timestamptz - interval '24 hours')=1);
SELECT t.chk('modificar solo notas no genera avisos', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1')>0);
SELECT count(*) AS before_notes FROM public.email_outbox WHERE appointment_id=:'ap1' \gset
SELECT t.as_user(:U1);
SELECT public.update_appointment(:'ap1',:'c1',:'pa1',:'s45',:'t12',45,'Solo una nota');
RESET ROLE;
SELECT t.chk('modificar solo notas: sin correos nuevos', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1')=:before_notes);

-- ===== 4. Reclamar la cola (n8n) =====
SELECT t.as_n8n();
SELECT t.chk('claim: devuelve correos vencidos y no el recordatorio futuro', (SELECT count(*) FROM public.claim_email_outbox(50,'https://bizflow.example/'))=6);
RESET ROLE;
SELECT t.chk('claim: los reclamados pasan a "sending" con 1 intento', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND status='sending' AND attempts=1)=6, (SELECT string_agg(kind||':'||status,',') FROM public.email_outbox WHERE appointment_id=:'ap1'));
SELECT t.chk('claim: el recordatorio futuro sigue pendiente', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_reminder' AND status='pending')=1);
SELECT t.chk('tokens: solo se guarda el hash (64 hex) y ninguno aparece en claro', (SELECT count(*) FROM public.appointment_cancel_tokens WHERE appointment_id=:'ap1')=3 AND NOT EXISTS (SELECT 1 FROM public.appointment_cancel_tokens WHERE token_hash !~ '^[0-9a-f]{64}$'));
-- token en claro de un correo cliente
UPDATE public.email_outbox SET status='pending' WHERE appointment_id=:'ap1' AND kind='client_modified';
SELECT t.as_n8n();
SELECT payload->>'cancel_url' AS url FROM public.claim_email_outbox(50,'https://bizflow.example') WHERE kind='client_modified' \gset
RESET ROLE;
SELECT regexp_replace(:'url', '^.*/cancelar/', '') AS tok \gset
SELECT t.chk('el enlace tiene formato /cancelar/<token de 43 caracteres base64url>', :'url' ~ '^https://bizflow\.example/cancelar/[A-Za-z0-9_-]{43}$', :'url');
SELECT t.chk('los correos de la clínica no llevan enlace de cancelación', NOT EXISTS (SELECT 1 FROM public.email_outbox WHERE kind LIKE 'clinic_%' AND payload ? 'cancel_url'));

-- ===== 5. Marcar envíos =====
SELECT id AS e_ok FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_received' \gset
SELECT t.as_n8n();
SELECT public.mark_email_outbox(:'e_ok', TRUE);
RESET ROLE;
SELECT t.chk('enviado: estado sent y contenido vaciado', (SELECT status='sent' AND payload='{}'::jsonb AND sent_at IS NOT NULL FROM public.email_outbox WHERE id=:'e_ok'));
SELECT id AS e_ko FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='clinic_requested' \gset
SELECT t.as_n8n();
SELECT public.mark_email_outbox(:'e_ko', FALSE, 'SMTP caído');
RESET ROLE;
SELECT t.chk('fallo: vuelve a pendiente con reintento diferido', (SELECT status='pending' AND send_after > now() AND last_error='SMTP caído' FROM public.email_outbox WHERE id=:'e_ko'));

-- ===== 6. Cancelación por el cliente con token =====
SELECT t.as_service();
SELECT t.chk('cancel_info con token válido', (public.public_cancel_info(:'tok')->>'found')::boolean AND (public.public_cancel_info(:'tok')->>'can_cancel')::boolean);
SELECT t.chk('cancel_info no expone datos personales', NOT (public.public_cancel_info(:'tok')::text ~* '(carla|soto|@mail)'), public.public_cancel_info(:'tok')::text);
SELECT t.chk('token inventado: no encontrado', NOT (public.public_cancel_info(repeat('a',43))->>'found')::boolean);
SELECT t.chk('token con formato incorrecto: no encontrado', NOT (public.public_cancel_info('abc')->>'found')::boolean AND NOT (public.public_cancel_info(NULL)->>'found')::boolean);
SELECT t.chk('token con inyección SQL: no encontrado', NOT (public.public_cancel_info($$' OR '1'='1$$)->>'found')::boolean);
RESET ROLE;
UPDATE public.clinic_settings SET cancellation_deadline_hours=720 WHERE clinic_id=:'ca';
SELECT t.as_service();
SELECT t.chk('fuera de plazo: no se puede cancelar', (public.public_cancel_appointment(:'tok')->>'code')='too_late', public.public_cancel_appointment(:'tok')::text);
RESET ROLE;
UPDATE public.clinic_settings SET cancellation_deadline_hours=24 WHERE clinic_id=:'ca';
SELECT t.as_service();
SELECT public.public_cancel_appointment(:'tok','No puedo ir') AS r1 \gset
RESET ROLE;
SELECT t.chk('cancelar con token: ok', (:'r1'::jsonb->>'ok')::boolean);
SELECT t.chk('cita cancelada por el cliente con motivo', (SELECT status='cancelled' AND cancelled_by='client' AND cancel_reason='No puedo ir' FROM public.appointments WHERE id=:'ap1'));
SELECT t.chk('historial: actor client', (SELECT count(*) FROM public.appointment_history WHERE appointment_id=:'ap1' AND action='cancelled' AND actor='client')=1);
SELECT t.chk('notificación de cancelación indica al cliente', (SELECT body LIKE '%cancelada por el cliente%' FROM public.notifications WHERE appointment_id=:'ap1' AND kind='appointment_cancelled'));
SELECT t.chk('correo de cancelación a la clínica y al cliente', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind IN ('clinic_cancelled','client_cancelled'))=2);
SELECT t.chk('recordatorio pendiente invalidado al cancelar', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_reminder' AND status IN ('pending','sending'))=0);
SELECT t.chk('el horario cancelado queda libre', (SELECT count(*) FROM private.availability_slots(:'ca',:'s45',:'pa1',:'d0',:'d0',NULL,FALSE) WHERE slot_start=:'t12')=1);
SELECT t.as_service();
SELECT t.chk('cancelar de nuevo es idempotente', (public.public_cancel_appointment(:'tok')->>'ok')::boolean AND (public.public_cancel_appointment(:'tok')->>'already')::boolean);
RESET ROLE;
SELECT t.chk('no se generan correos extra al repetir la cancelación', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='client_cancelled')=1);

-- ===== 7. Recordatorio obsoleto (la hora cambió sin pasar por el trigger) =====
SELECT t.as_user(:U1);
SELECT public.create_appointment(:'ca',:'c1',:'pa1',:'s45',:'t15',NULL,NULL,NULL,'confirmed') AS ap2 \gset
RESET ROLE;
SELECT t.chk('cita creada confirmada genera recordatorio', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap2' AND kind='client_reminder' AND status='pending')=1);
UPDATE public.email_outbox SET send_after=now()-interval '1 minute' WHERE appointment_id=:'ap2' AND kind='client_reminder';
ALTER TABLE public.appointments DISABLE TRIGGER appointments_notify;
UPDATE public.appointments SET starts_at = starts_at + interval '1 hour' WHERE id=:'ap2';
ALTER TABLE public.appointments ENABLE TRIGGER appointments_notify;
SELECT t.as_n8n();
SELECT count(*) AS claimed FROM public.claim_email_outbox(50,'https://bizflow.example') WHERE kind='client_reminder' \gset
RESET ROLE;
SELECT t.chk('recordatorio con hora desfasada no se envía', :claimed=0 AND (SELECT status='cancelled' FROM public.email_outbox WHERE appointment_id=:'ap2' AND kind='client_reminder'));

-- ===== 8. Clientes sin correo y ajuste de avisos =====
SELECT t.as_user(:U1);
SELECT public.create_appointment(:'ca',:'c2',:'pa1',:'s45', :'t12'::timestamptz + interval '1 day') AS ap3 \gset
RESET ROLE;
SELECT t.chk('cliente sin correo: solo aviso a la clínica', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap3' AND kind LIKE 'client_%')=0 AND (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap3' AND kind='clinic_requested')=1);
UPDATE public.clinic_settings SET send_client_emails=FALSE WHERE clinic_id=:'ca';
SELECT t.as_user(:U1);
SELECT public.create_appointment(:'ca',:'c1',:'pa1',:'s45', :'t12'::timestamptz + interval '2 days') AS ap4 \gset
RESET ROLE;
SELECT t.chk('avisos al cliente desactivados: no se encolan', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap4' AND kind LIKE 'client_%')=0);

-- ===== 9. Permisos =====
SELECT t.as_user(:U2);
SELECT t.chk('otra clínica no ve notificaciones', (SELECT count(*) FROM public.notifications)=0);
SELECT t.chk('authenticated no puede leer email_outbox', t.err('SELECT * FROM public.email_outbox') LIKE '42501%');
SELECT t.chk('authenticated no puede leer tokens', t.err('SELECT * FROM public.appointment_cancel_tokens') LIKE '42501%');
SELECT t.chk('authenticated no puede ejecutar claim_email_outbox', t.err('SELECT * FROM public.claim_email_outbox(5, NULL)') LIKE '42501%');
SELECT t.chk('authenticated no puede ejecutar public_cancel_appointment', t.err($$SELECT public.public_cancel_appointment(repeat('a',43))$$) LIKE '42501%');
SELECT t.as_anon();
SELECT t.chk('anon no puede ejecutar public_cancel_info', t.err($$SELECT public.public_cancel_info(repeat('a',43))$$) LIKE '42501%');
SELECT t.chk('anon no puede leer notificaciones', t.err('SELECT * FROM public.notifications') LIKE '42501%');
SELECT t.as_user(:U1);
SELECT t.chk('admin ve las notificaciones de su clínica', (SELECT count(*) FROM public.notifications)>=4);
SELECT t.chk('admin marca como leída', t.cnt('UPDATE public.notifications SET read_at=now() WHERE read_at IS NULL')>=1);
SELECT t.chk('admin no puede editar el contenido de una notificación', t.err($$UPDATE public.notifications SET title='x'$$) LIKE '42501%');
SELECT t.chk('admin no puede borrar notificaciones', t.err($$DELETE FROM public.notifications$$) LIKE '42501%');
RESET ROLE;
\o
SELECT count(*) FILTER (WHERE ok) AS pass, count(*) FILTER (WHERE NOT ok) AS fail FROM t.results;
SELECT n, name, detail FROM t.results WHERE NOT ok ORDER BY n;
