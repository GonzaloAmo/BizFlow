-- Regresión de la auditoría: A-01 (correo compartido), A-02 (reservas públicas) y M-04 (correo)
\i t_helpers.sql
INSERT INTO auth.users(id,email) VALUES ('00000000-0000-4000-8000-000000000001','u1@a.com'),('00000000-0000-4000-8000-000000000002','u2@b.com'),('00000000-0000-4000-8000-000000000003','u3@c.com');
\set U1 '''00000000-0000-4000-8000-000000000001'''
\set U2 '''00000000-0000-4000-8000-000000000002'''
\set U3 '''00000000-0000-4000-8000-000000000003'''
-- En Supabase service_role tiene todos los privilegios sobre las tablas: se simula aquí
GRANT ALL ON public.clinic_settings, public.email_outbox, public.appointments TO service_role;

SELECT t.as_user(:U1);
SELECT public.create_clinic('Clínica Segura','clinica-segura') AS ca \gset
UPDATE public.clinic_settings SET notification_email='avisos@segura.example', public_booking_enabled=TRUE, min_notice_hours=0 WHERE clinic_id=:'ca';
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','Ana','Pérez') RETURNING id AS pa \gset
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','Luis','Gómez') RETURNING id AS pl \gset
SELECT id AS sv FROM public.services WHERE clinic_id=:'ca' AND name='Fisioterapia general' \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (:'ca',:'pa',:'sv'),(:'ca',:'pl',:'sv');
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute)
  SELECT :'ca',p,d,480,1200 FROM generate_series(1,7) d, unnest(ARRAY[:'pa',:'pl']::uuid[]) p;
SELECT t.as_user(:U2);
SELECT public.create_clinic('Clínica Dos','clinica-dos') AS cb \gset
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'cb','Berta','B') RETURNING id AS pb \gset
SELECT id AS svb FROM public.services WHERE clinic_id=:'cb' AND name='Fisioterapia general' \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (:'cb',:'pb',:'svb');
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute) SELECT :'cb',:'pb',d,0,1440 FROM generate_series(1,7) d;
SELECT t.as_user(:U3);
SELECT public.create_clinic('Clínica Tres','clinica-tres') AS cc \gset
RESET ROLE;
SELECT (date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '10 days')::date AS d0 \gset

-- =====================================================================
-- M-04: validación de correo
-- =====================================================================
CREATE TEMP TABLE vec(email text, expected boolean);
INSERT INTO vec VALUES
 ('ana@example.com',TRUE),('Ana.Perez+citas@sub.example.es',TRUE),('o''brien@example.ie',TRUE),
 ('x_y-z@xn--bcher-kva.example',TRUE),('a1@b2.co',TRUE),('user@dominio.xn--p1ai',TRUE),('pepe@gmail.com',TRUE),
 ('a,victim@x.com',FALSE),('a;b@x.com',FALSE),('"x"<v@x.com>',FALSE),('Ana <ana@x.com>',FALSE),('<ana@x.com>',FALSE),
 ('ana @x.com',FALSE),('ana@x.com ',FALSE),(' ana@x.com',FALSE),('ana@@x.com',FALSE),('a@b',FALSE),('a@b.c',FALSE),
 ('.ana@x.com',FALSE),('ana.@x.com',FALSE),('an..a@x.com',FALSE),('ana@-x.com',FALSE),('ana@x-.com',FALSE),
 ('ana@x..com',FALSE),('<script>@x.com',FALSE),('ana@x.com,otro@y.com',FALSE),('ana@x.com;otro@y.com',FALSE),
 (E'ana@x.com\nbcc:z@y.com',FALSE),(E'ana@x.com\r\nBcc: z@y.com',FALSE),('ana(c)@x.com',FALSE),('ana@[127.0.0.1]',FALSE),
 ('ana@x.com%0abcc:z@y.com',FALSE),('ana\@x.com',FALSE),('"ana"@x.com',FALSE),('ana@x.1com',FALSE),('',FALSE),(NULL,FALSE),
 (repeat('a',65)||'@x.com',FALSE),('a@'||repeat('b',250)||'.com',FALSE),('josé@x.com',FALSE),('ana@exámple.com',FALSE);
SELECT t.chk('M-04: vectores de correo (válidos y maliciosos) en SQL', NOT EXISTS (SELECT 1 FROM vec WHERE private.is_valid_email(email) IS DISTINCT FROM expected),
  (SELECT string_agg(coalesce(email,'NULL'),' | ') FROM vec WHERE private.is_valid_email(email) IS DISTINCT FROM expected));
SELECT t.chk('M-04: clave de límite ignora mayúsculas, +etiqueta y puntos de Gmail',
  private.email_rate_key('P.e.P.e+1@GoogleMail.com') = 'pepe@gmail.com' AND private.email_rate_key('ana+x@ejemplo.es') = 'ana@ejemplo.es'
  AND private.email_rate_key('a.na@ejemplo.es') = 'a.na@ejemplo.es');

SELECT t.as_user(:U1);
SELECT t.chk('M-04: cliente con dos destinatarios rechazado', t.err(format($$INSERT INTO public.clients(clinic_id,first_name,email) VALUES (%L,'X','a,victim@x.com')$$,:'ca')) LIKE '23514%');
SELECT t.chk('M-04: cliente con formato "Nombre <correo>" rechazado', t.err(format($$INSERT INTO public.clients(clinic_id,first_name,email) VALUES (%L,'X','"x"<v@x.com>')$$,:'ca')) LIKE '23514%');
SELECT t.chk('M-04: correo de avisos de la clínica con ; rechazado', t.err(format($$UPDATE public.clinic_settings SET notification_email='a@x.com;b@y.com' WHERE clinic_id=%L$$,:'ca')) LIKE '23514%');
SELECT t.chk('M-04: cliente con correo válido aceptado', t.err(format($$INSERT INTO public.clients(clinic_id,first_name,email) VALUES (%L,'Valido','valido+1@example.com')$$,:'ca')) IS NULL);
INSERT INTO public.requests(user_id, clinic_id, first_name, last_name, email, phone, service, message)
VALUES (:U1, :'ca', 'Req', 'Mala', 'a,victim@x.com', '600700800', 'Fisioterapia', 'hola') RETURNING id AS rq \gset
SELECT public.request_to_client(:'rq') AS rqc \gset
SELECT t.chk('M-04: request_to_client descarta un correo con separadores', (SELECT email IS NULL AND phone='600700800' FROM public.clients WHERE id=:'rqc'));
RESET ROLE;

-- =====================================================================
-- A-01: envío deshabilitado por defecto y solo habilitable por la plataforma
-- =====================================================================
SELECT t.chk('A-01: clínica nueva con envío deshabilitado y límites por defecto', (SELECT NOT email_sending_enabled AND email_max_per_hour=40 AND email_max_per_day=200 AND email_enabled_at IS NULL FROM public.clinic_settings WHERE clinic_id=:'ca'));
SELECT t.as_user(:U1);
SELECT t.chk('A-01: el admin de la clínica no puede habilitar el envío', t.err(format($$UPDATE public.clinic_settings SET email_sending_enabled=TRUE WHERE clinic_id=%L$$,:'ca')) LIKE '42501%');
SELECT t.chk('A-01: el admin no puede subir sus límites', t.err(format($$UPDATE public.clinic_settings SET email_max_per_day=9999 WHERE clinic_id=%L$$,:'ca')) LIKE '42501%');
SELECT t.chk('A-01: el admin no puede ejecutar la operación de plataforma', t.err(format($$SELECT private.platform_set_clinic_email(%L, TRUE)$$,:'ca')) LIKE '42501%');
SELECT t.chk('A-01: el admin puede ajustar el plazo de verificación (10-120)', t.err(format($$UPDATE public.clinic_settings SET public_verify_minutes=45 WHERE clinic_id=%L$$,:'ca')) IS NULL
  AND t.err(format($$UPDATE public.clinic_settings SET public_verify_minutes=5 WHERE clinic_id=%L$$,:'ca')) LIKE '23514%');
UPDATE public.clinic_settings SET public_verify_minutes=30 WHERE clinic_id=:'ca';
SELECT t.as_service();
SELECT t.chk('A-01: service_role no puede habilitar el envío (ni con la marca de plataforma)',
  t.err(format($$SELECT set_config('bizflow.platform_op','on',false); UPDATE public.clinic_settings SET email_sending_enabled=TRUE WHERE clinic_id=%L$$,:'ca')) LIKE '42501%');
SELECT set_config('bizflow.platform_op','',false);
SELECT t.chk('A-01: service_role no puede ejecutar la operación de plataforma', t.err(format($$SELECT private.platform_set_clinic_email(%L, TRUE)$$,:'ca')) LIKE '42501%');
RESET ROLE;
SET ROLE bizflow_n8n;
SELECT t.chk('A-01: el rol de n8n no puede ejecutar la operación de plataforma', t.err(format($$SELECT private.platform_set_clinic_email(%L, TRUE)$$,:'ca')) LIKE '42501%');
RESET ROLE;
-- Un alta directa con el envío activado (p. ej. con service_role) se fuerza a deshabilitado
INSERT INTO public.clinics(name, slug) VALUES ('Directa','clinica-directa') RETURNING id AS cd \gset
INSERT INTO public.clinic_settings(clinic_id, email_sending_enabled, email_max_per_day) VALUES (:'cd', TRUE, 9999);
SELECT t.chk('A-01: un alta directa no puede nacer con envío habilitado', (SELECT NOT email_sending_enabled AND email_max_per_day=200 FROM public.clinic_settings WHERE clinic_id=:'cd'));

-- Clínica sin envío: no se encola nada, pero las notificaciones internas siguen funcionando
SELECT t.as_user(:U1);
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'ca','Cli','Uno','cli1@example.com') RETURNING id AS c1 \gset
SELECT public.create_appointment(:'ca',:'c1',:'pa',:'sv',((:'d0'::date + time '09:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS a0 \gset
RESET ROLE;
SELECT t.chk('A-01: clínica sin envío habilitado no encola correos', (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'ca')=0);
SELECT t.chk('A-01: las notificaciones internas siguen generándose', (SELECT count(*) FROM public.notifications WHERE appointment_id=:'a0')=1);

-- Habilitación controlada con auditoría
SELECT private.platform_set_clinic_email(:'ca', TRUE, 5, 6, 'Alta revisada');
SELECT t.chk('A-01: la plataforma habilita el envío y fija límites', (SELECT email_sending_enabled AND email_max_per_hour=5 AND email_max_per_day=6 AND email_enabled_at IS NOT NULL FROM public.clinic_settings WHERE clinic_id=:'ca'));
SELECT t.chk('A-01: la operación queda auditada', (SELECT count(*) FROM private.platform_email_audit WHERE clinic_id=:'ca' AND enabled AND note='Alta revisada' AND db_user=current_user)=1);
SELECT t.chk('A-01: límites incoherentes rechazados (hora > día)', t.err(format($$SELECT private.platform_set_clinic_email(%L, TRUE, 50, 10)$$,:'ca')) LIKE '23514%');
SELECT t.as_user(:U1);
SELECT t.chk('A-01: authenticated no lee la auditoría', t.err('SELECT * FROM private.platform_email_audit') LIKE '42501%');

-- Límite por hora (5): cubre confirmaciones y recordatorios
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'ca','Cli','Dos','cli2@example.com') RETURNING id AS c2 \gset
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'ca','Cli','Tres','cli3@example.com') RETURNING id AS c3 \gset
SELECT public.create_appointment(:'ca',:'c2',:'pa',:'sv',((:'d0'::date + time '10:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS a1 \gset
SELECT public.create_appointment(:'ca',:'c3',:'pa',:'sv',((:'d0'::date + time '11:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS a2 \gset
SELECT public.create_appointment(:'ca',:'c1',:'pa',:'sv',((:'d0'::date + time '12:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS a3 \gset
RESET ROLE;
SELECT t.chk('A-01: como máximo 5 correos/hora en cola para la clínica', (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'ca' AND status='pending' AND kind <> 'client_reminder')=5,
  (SELECT string_agg(kind||':'||status,',' ORDER BY id) FROM public.email_outbox WHERE clinic_id=:'ca'));
SELECT t.chk('A-01: el exceso queda bloqueado y sin contenido', (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'ca' AND status='blocked' AND payload='{}'::jsonb AND last_error LIKE 'Límite de correos por hora%')=1);
-- M-02 (migración 15): los recordatorios no se bloquean al encolar; su límite se aplica al enviarlos
SELECT t.chk('A-01/M-02: los recordatorios quedan programados aunque la hora esté llena (se limitan al enviar)', (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'ca' AND kind='client_reminder' AND status='pending')=3);
-- Límite por día (6): los correos anteriores pasan a ser de hace 2 horas (fuera de la ventana horaria)
UPDATE public.email_outbox SET created_at = now() - interval '2 hours' WHERE clinic_id=:'ca';
SELECT private.platform_set_clinic_email(:'ca', TRUE, 5, 6);
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'a2','pending');
SELECT public.set_appointment_status(:'a2','confirmed');
RESET ROLE;
SELECT t.chk('A-01: límite diario respetado', (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'ca' AND status NOT IN ('blocked','cancelled') AND kind <> 'client_reminder')<=6
  AND (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'ca' AND status='blocked' AND last_error LIKE '%por día%')>=1,
  (SELECT string_agg(kind||':'||status,',' ORDER BY id) FROM public.email_outbox WHERE clinic_id=:'ca'));

-- Límite por cita y por destinatario (clínica B con límites amplios)
SELECT private.platform_set_clinic_email(:'cb', TRUE, 500, 1000, 'pruebas');
SELECT t.as_user(:U2);
UPDATE public.clinic_settings SET notification_email='avisos@dos.example' WHERE clinic_id=:'cb';
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'cb','Cli','B','cliente.b@gmail.com') RETURNING id AS cb1 \gset
SELECT public.create_appointment(:'cb',:'cb1',:'pb',:'svb',((:'d0'::date + time '08:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS ab1 \gset
SELECT public.update_appointment(:'ab1',:'cb1',:'pb',:'svb',((:'d0'::date + time '08:00') AT TIME ZONE 'Europe/Madrid') + g * interval '15 minutes',45,NULL) FROM generate_series(1,6) g;
RESET ROLE;
-- (desde la migración 15 el recordatorio no cuenta para este límite: solo hay uno vivo por cita)
SELECT t.chk('A-01: como máximo 10 correos por cita y día', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ab1' AND status NOT IN ('blocked','cancelled') AND kind <> 'client_reminder')<=10
  AND (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ab1' AND kind='client_reminder' AND status='pending')<=1
  AND (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ab1' AND status='blocked' AND last_error LIKE '%por cita%')>=1,
  (SELECT count(*)::text FROM public.email_outbox WHERE appointment_id=:'ab1'));
SELECT t.as_user(:U2);
UPDATE public.clinic_settings SET notification_email=NULL WHERE clinic_id=:'cb';
-- Variantes del mismo buzón de Gmail en clientes distintos
INSERT INTO public.clients(clinic_id,first_name,last_name,email)
  SELECT :'cb','Alias',g::text, CASE WHEN g % 2 = 0 THEN 'victima+'||g||'@gmail.com' ELSE 'v.i.c.t.i.m.a+'||g||'@googlemail.com' END FROM generate_series(1,10) g;
SELECT count(public.create_appointment(:'cb', x.id, :'pb', :'svb', ((:'d0'::date + 2 + time '00:00') AT TIME ZONE 'Europe/Madrid') + x.n * interval '1 hour')) AS made
FROM (SELECT id, row_number() OVER (ORDER BY last_name::int) AS n FROM public.clients WHERE clinic_id=:'cb' AND first_name='Alias') x \gset
RESET ROLE;
SELECT t.chk('A-01: como máximo 8 correos por destinatario y día (alias incluidos)',
  (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'cb' AND private.email_rate_key(to_email)='victima@gmail.com' AND status NOT IN ('blocked','cancelled'))=8
  AND (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'cb' AND status='blocked' AND last_error LIKE '%destinatario%' AND private.email_rate_key(to_email)='victima@gmail.com')=2);

-- Límite de ENVÍO al reclamar (n8n): clínica C con 3/hora
SELECT private.platform_set_clinic_email(:'cc', TRUE, 3, 100, 'pruebas');
INSERT INTO public.email_outbox(clinic_id, kind, to_email, payload) SELECT :'cc','clinic_requested','dest'||g||'@example.com','{"a":1}' FROM generate_series(1,8) g;
INSERT INTO public.email_outbox(clinic_id, kind, to_email, payload) VALUES (:'cc','clinic_requested','a,victim@x.com','{"a":1}');
SELECT t.as_n8n();
SELECT count(*) AS claimed_c FROM public.claim_email_outbox(50, 'https://bizflow.example') WHERE to_email LIKE 'dest%' \gset
RESET ROLE;
SELECT t.chk('A-01: al reclamar solo salen 3 correos/hora de la clínica', :claimed_c = 3);
SELECT t.chk('A-01: el resto se aplaza sin consumir intentos', (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'cc' AND status='pending' AND send_after > now() AND attempts=0 AND last_error LIKE 'Aplazado%')=5);
SELECT t.chk('M-04: una dirección con separadores en la cola se bloquea al reclamar', (SELECT status='blocked' AND payload='{}'::jsonb FROM public.email_outbox WHERE clinic_id=:'cc' AND to_email='a,victim@x.com'));
-- queue_email rechaza destinatarios maliciosos
SELECT private.queue_email('client_confirmed', a, 'ana@x.com, otro@y.com', '{"a":1}'::jsonb) FROM public.appointments a WHERE id=:'ab1';
SELECT t.chk('M-04: queue_email no encola una dirección con varios destinatarios', (SELECT status='blocked' AND last_error LIKE '%no válida%' FROM public.email_outbox WHERE to_email='ana@x.com, otro@y.com'));
-- Deshabilitar: lo pendiente deja de salir
SELECT private.platform_set_clinic_email(:'cc', FALSE, NULL, NULL, 'baja');
SELECT t.chk('A-01: al deshabilitar, lo pendiente queda bloqueado', (SELECT count(*) FROM public.email_outbox WHERE clinic_id=:'cc' AND status='pending')=0);
INSERT INTO public.email_outbox(clinic_id, kind, to_email, payload) VALUES (:'cc','clinic_requested','tarde@example.com','{"a":1}');
SELECT t.as_n8n();
SELECT count(*) AS claimed_off FROM public.claim_email_outbox(50, 'https://bizflow.example') WHERE to_email='tarde@example.com' \gset
RESET ROLE;
SELECT t.chk('A-01: una clínica deshabilitada no envía aunque haya filas en cola', :claimed_off = 0 AND (SELECT status='blocked' FROM public.email_outbox WHERE to_email='tarde@example.com'));

-- =====================================================================
-- A-02: verificación del cliente y caducidad
-- =====================================================================
SELECT private.platform_set_clinic_email(:'ca', TRUE, 500, 1000, 'pruebas A-02');
DELETE FROM public.email_outbox WHERE clinic_id=:'ca';
SELECT ((:'d0'::date + 1 + time '09:00') AT TIME ZONE 'Europe/Madrid') AS s9 \gset
SELECT ((:'d0'::date + 1 + time '12:00') AT TIME ZONE 'Europe/Madrid') AS s12 \gset
SELECT t.as_service();
SELECT public.public_create_booking('clinica-segura',:'sv',:'pa',:'s9','Rosa','Real','600100200','Rosa.Real@Example.com') AS b1 \gset
SELECT t.chk('A-02: reserva pública creada pendiente de verificar', (:'b1'::jsonb->>'ok')='true' AND (:'b1'::jsonb->>'needs_verification')='true', :'b1');
RESET ROLE;
SELECT id AS ap1 FROM public.appointments WHERE clinic_id=:'ca' AND source='public' AND starts_at=:'s9' \gset
SELECT t.chk('A-02: plazo de verificación de 30 min', (SELECT client_verified_at IS NULL AND verify_deadline BETWEEN now()+interval '29 minutes' AND now()+interval '31 minutes' FROM public.appointments WHERE id=:'ap1'));
SELECT t.chk('A-02: una reserva sin verificar genera un único correo (verificación) y ninguna notificación',
  (SELECT string_agg(kind,',') FROM public.email_outbox WHERE appointment_id=:'ap1')='client_verify' AND (SELECT count(*) FROM public.notifications WHERE appointment_id=:'ap1')=0);
SELECT t.as_service();
SELECT t.chk('A-02: segunda reserva con un alias del mismo correo mientras la primera está sin verificar',
  (public.public_create_booking('clinica-segura',:'sv',:'pl',:'s12','Rosa','Real','600100200','rosa.real+otra@example.com')->>'code')='pending_verification');
SELECT t.as_n8n();
SELECT payload->>'verify_url' AS vurl, payload ? 'cancel_url' AS has_cancel FROM public.claim_email_outbox(50,'https://bizflow.example/') WHERE kind='client_verify' \gset
RESET ROLE;
SELECT regexp_replace(:'vurl', '^.*/verificar/', '') AS vtok \gset
SELECT t.chk('A-02: el correo lleva enlace /verificar/<token> y no de cancelación', :'vurl' ~ '^https://bizflow\.example/verificar/[A-Za-z0-9_-]{43}$' AND :'has_cancel'='f', :'vurl');
SELECT t.chk('A-02: el token de verificación solo se guarda como hash', (SELECT count(*) FROM public.appointment_verify_tokens WHERE appointment_id=:'ap1' AND token_hash ~ '^[0-9a-f]{64}$')=1
  AND NOT EXISTS (SELECT 1 FROM public.appointment_verify_tokens WHERE token_hash=:'vtok'));
SELECT t.as_service();
SELECT public.public_verify_info(:'vtok') AS vinfo \gset
SELECT t.chk('A-02: verify_info indica pendiente y no expone datos personales', (:'vinfo'::jsonb->>'state')='pending' AND NOT (:'vinfo' ~* '(rosa|real|600100200|example\.com)'), :'vinfo');
SELECT t.chk('A-02: token inventado no encontrado', (public.public_verify_info(repeat('b',43))->>'found')='false' AND (public.public_verify_booking('x')->>'code')='not_found');
SELECT public.public_verify_booking(:'vtok') AS v1 \gset
RESET ROLE;
SELECT t.chk('A-02: verificar marca la reserva', (:'v1'::jsonb->>'ok')='true' AND (SELECT client_verified_at IS NOT NULL AND status='pending' FROM public.appointments WHERE id=:'ap1'));
SELECT t.chk('A-02: tras verificar se avisa a la clínica y al cliente', (SELECT count(*) FROM public.notifications WHERE appointment_id=:'ap1' AND kind='appointment_requested')=1
  AND (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind IN ('clinic_requested','client_received'))=2);
SELECT t.chk('A-02: la verificación queda en el historial (actor cliente)', (SELECT count(*) FROM public.appointment_history WHERE appointment_id=:'ap1' AND actor='client' AND changes ? 'client_verified')=1);
SELECT t.as_service();
SELECT t.chk('A-02: verificar dos veces es idempotente', (public.public_verify_booking(:'vtok')->>'already')='true');
RESET ROLE;
SELECT t.chk('A-02: no se repiten los avisos', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap1' AND kind='clinic_requested')=1);

-- Caducidad: una reserva sin verificar vencida no bloquea el hueco y se cancela conservando historial
SELECT t.as_service();
SELECT public.public_create_booking('clinica-segura',:'sv',:'pl',:'s12','Falsa','Victima','600100300','victima.ajena@example.com') AS bf \gset
RESET ROLE;
SELECT id AS apf FROM public.appointments WHERE clinic_id=:'ca' AND source='public' AND starts_at=:'s12' AND professional_id=:'pl' \gset
UPDATE public.appointments SET verify_deadline = now() - interval '1 minute' WHERE id=:'apf';
SELECT t.chk('A-02: una reserva vencida no bloquea el hueco', private.slot_error(:'ca',:'pl',:'sv',:'s12',45,NULL,TRUE,TRUE) IS NULL
  AND (SELECT count(*) FROM private.availability_slots(:'ca',:'sv',:'pl',(:'d0'::date+1),(:'d0'::date+1),NULL,TRUE) WHERE slot_start=:'s12')=1);
SELECT t.as_service();
SELECT public.public_create_booking('clinica-segura',:'sv',:'pl',:'s12','Otra','Persona','600100400','otra.persona@example.com') AS b2 \gset
RESET ROLE;
SELECT t.chk('A-02: otra persona puede reservar el hueco liberado', (:'b2'::jsonb->>'ok')='true', :'b2');
SELECT t.chk('A-02: la reserva vencida queda cancelada por el sistema (no se borra)', (SELECT status='cancelled' AND cancelled_by='system' AND cancel_reason LIKE 'Caducada%' FROM public.appointments WHERE id=:'apf'));
SELECT t.chk('A-02: la caducidad queda en el historial con actor system', (SELECT count(*) FROM public.appointment_history WHERE appointment_id=:'apf' AND action='cancelled' AND actor='system')=1);
SELECT t.chk('A-02: la caducidad no genera notificaciones ni correos', (SELECT count(*) FROM public.notifications WHERE appointment_id=:'apf')=0
  AND (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'apf' AND status NOT IN ('cancelled'))=0);
SELECT t.chk('A-02: una reserva falsa generó como máximo un correo a la víctima', (SELECT count(*) FROM public.email_outbox WHERE to_email='victima.ajena@example.com')=1);
-- Caducidad masiva (tarea programada)
SELECT t.as_service();
SELECT public.public_create_booking('clinica-segura',:'sv',:'pa',:'s12','Tarde','Lenta','600100500','tarde.lenta@example.com') AS b3 \gset
RESET ROLE;
SELECT id AS ap3 FROM public.appointments WHERE clinic_id=:'ca' AND source='public' AND starts_at=:'s12' AND professional_id=:'pa' \gset
UPDATE public.appointments SET verify_deadline = now() - interval '1 minute' WHERE id=:'ap3';
SELECT t.as_service();
SELECT public.expire_unverified_bookings() AS nexp \gset
SELECT t.chk('A-02: expire_unverified_bookings caduca las vencidas', :nexp >= 1 AND (SELECT status='cancelled' AND cancelled_by='system' FROM public.appointments WHERE id=:'ap3'));
RESET ROLE;
-- token de verificación de la reserva caducada
INSERT INTO public.appointment_verify_tokens(token_hash, clinic_id, appointment_id, expires_at)
VALUES (encode(extensions.digest('C234567890123456789012345678901234567890123','sha256'),'hex'), :'ca', :'ap3', now() - interval '1 minute');
SELECT t.as_service();
SELECT t.chk('A-02: verificar una reserva caducada devuelve expired', (public.public_verify_booking('C234567890123456789012345678901234567890123')->>'code')='expired'
  AND (public.public_verify_info('C234567890123456789012345678901234567890123')->>'state')='expired');
RESET ROLE;
SELECT t.as_user(:U1);
SELECT t.chk('A-02: authenticated no puede ejecutar expire_unverified_bookings', t.err('SELECT public.expire_unverified_bookings()') LIKE '42501%');
SELECT t.chk('A-02: authenticated no puede verificar reservas', t.err($$SELECT public.public_verify_booking(repeat('a',43))$$) LIKE '42501%');
SELECT t.as_anon();
SELECT t.chk('A-02: anon no puede consultar verificaciones', t.err($$SELECT public.public_verify_info(repeat('a',43))$$) LIKE '42501%');
RESET ROLE;
SET ROLE bizflow_n8n;
SELECT t.chk('A-02: el rol de n8n no puede verificar reservas', t.err($$SELECT public.public_verify_booking(repeat('a',43))$$) LIKE '42501%');
RESET ROLE;

-- Revisión final: una reserva YA VERIFICADA no caduca nunca (solo caduca la fase de verificación)
UPDATE public.appointments SET verify_deadline = now() - interval '2 hours' WHERE id=:'ap1';
SELECT private.expire_public_bookings(NULL) \g /dev/null
SELECT t.as_service();
SELECT public.expire_unverified_bookings() \g /dev/null
RESET ROLE;
SELECT t.chk('Revisión: reserva verificada con plazo vencido sigue pendiente tras la caducidad', (SELECT status='pending' AND cancelled_by IS NULL AND client_verified_at IS NOT NULL FROM public.appointments WHERE id=:'ap1'));
SELECT t.chk('Revisión: la reserva verificada sigue bloqueando su hueco', private.slot_error(:'ca',:'pa',:'sv',:'s9',45,NULL,FALSE,TRUE) IS NOT NULL
  AND (SELECT count(*) FROM private.availability_slots(:'ca',:'sv',:'pa',(:'d0'::date+1),(:'d0'::date+1),NULL,FALSE) WHERE slot_start=:'s9')=0);
SELECT t.as_service();
SELECT public.public_create_booking('clinica-segura',:'sv',:'pa',:'s9','Intrusa','X','600999111','intrusa@example.com') AS bi \gset
RESET ROLE;
SELECT t.chk('Revisión: nadie puede reservar encima de una reserva verificada', (:'bi'::jsonb->>'code')='slot_unavailable' AND (SELECT status FROM public.appointments WHERE id=:'ap1')='pending', :'bi');
SELECT t.as_user(:U1);
SELECT t.chk('Revisión: la clínica tampoco puede crear una cita encima', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L::timestamptz)$$,:'ca',:'c1',:'pa',:'sv',:'s9')) IS NOT NULL);
RESET ROLE;
SELECT t.chk('Revisión: la reserva verificada no se ha tocado', (SELECT status='pending' AND cancelled_at IS NULL FROM public.appointments WHERE id=:'ap1')
  AND NOT EXISTS (SELECT 1 FROM public.appointment_history WHERE appointment_id=:'ap1' AND action='cancelled'));

-- Revisión final: una reserva sin verificar que la clínica confirma (p. ej. tras llamar al cliente) y
-- luego vuelve a dejar en pendiente no debe caducar por el plazo antiguo
SELECT t.as_service();
SELECT public.public_create_booking('clinica-segura',:'sv',:'pl',((:'d0'::date + 5 + time '09:00') AT TIME ZONE 'Europe/Madrid'),'Tel','Efono','600999222','telefono@example.com') AS bt \gset
RESET ROLE;
SELECT id AS apt FROM public.appointments WHERE client_id=(SELECT id FROM public.clients WHERE email='telefono@example.com') \gset
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'apt','confirmed');
RESET ROLE;
UPDATE public.appointments SET verify_deadline = COALESCE(verify_deadline, now()) - interval '1 hour' WHERE id=:'apt' AND verify_deadline IS NOT NULL;
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'apt','pending');
RESET ROLE;
SELECT private.expire_public_bookings(NULL) \g /dev/null
SELECT t.chk('Revisión: confirmada por la clínica y devuelta a pendiente no caduca', (SELECT status='pending' AND verify_deadline IS NULL FROM public.appointments WHERE id=:'apt'));
INSERT INTO public.appointment_verify_tokens(token_hash, clinic_id, appointment_id, expires_at)
VALUES (encode(extensions.digest('T234567890123456789012345678901234567890123','sha256'),'hex'), :'ca', :'apt', now() + interval '10 minutes');
SELECT count(*) AS n_notif_apt FROM public.notifications WHERE appointment_id=:'apt' \gset
SELECT t.as_service();
SELECT public.public_verify_booking('T234567890123456789012345678901234567890123') AS vt \gset
RESET ROLE;
SELECT t.chk('Revisión: el cliente puede confirmar con su enlace una reserva que la clínica ya asumió (no "caducada")', (:'vt'::jsonb->>'ok')='true' AND (SELECT status='pending' AND client_verified_at IS NOT NULL FROM public.appointments WHERE id=:'apt'), :'vt');
SELECT t.chk('Revisión: esa confirmación no repite el aviso de nueva reserva', (SELECT count(*) FROM public.notifications WHERE appointment_id=:'apt') = :n_notif_apt);

-- Revisión final: n8n (rol bizflow_n8n) puede reclamar correos aunque en ese momento caduquen reservas
SELECT t.as_service();
SELECT public.public_create_booking('clinica-segura',:'sv',:'pl',((:'d0'::date + 6 + time '09:00') AT TIME ZONE 'Europe/Madrid'),'Para','Caducar','600999333','caducar.n8n@example.com') AS bn \gset
RESET ROLE;
UPDATE public.appointments SET verify_deadline = now() - interval '1 minute' WHERE client_id=(SELECT id FROM public.clients WHERE email='caducar.n8n@example.com');
SET ROLE bizflow_n8n;
SELECT t.chk('Revisión: claim_email_outbox como bizflow_n8n funciona y caduca la reserva', t.err($$SELECT count(*) FROM public.claim_email_outbox(10, 'https://bizflow.example')$$) IS NULL);
RESET ROLE;
SELECT t.chk('Revisión: la reserva se caducó en la ejecución de n8n', (SELECT a.status||'|'||a.cancelled_by FROM public.appointments a JOIN public.clients c ON c.id=a.client_id WHERE c.email='caducar.n8n@example.com')='cancelled|system');

-- Reabrir una reserva caducada: la clínica la asume y ya no vuelve a caducar
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'ap3','pending');
RESET ROLE;
SELECT private.expire_public_bookings(NULL) \g /dev/null
SELECT t.chk('A-02: una reserva reabierta por la clínica no vuelve a caducar', (SELECT status='pending' AND verify_deadline IS NULL FROM public.appointments WHERE id=:'ap3'));

-- Una reserva sin verificar cancelada por la clínica no escribe al cliente
SELECT t.as_service();
SELECT public.public_create_booking('clinica-segura',:'sv',:'pa',((:'d0'::date + 2 + time '09:00') AT TIME ZONE 'Europe/Madrid'),'Sin','Verificar','600100600','sin.verificar@example.com') AS b4 \gset
RESET ROLE;
SELECT id AS ap4 FROM public.appointments WHERE clinic_id=:'ca' AND client_id=(SELECT id FROM public.clients WHERE email='sin.verificar@example.com') \gset
SELECT t.as_user(:U1);
SELECT public.set_appointment_status(:'ap4','cancelled','Sospechosa');
RESET ROLE;
SELECT t.chk('A-02: cancelar una reserva sin verificar no envía correo al cliente', (SELECT count(*) FROM public.email_outbox WHERE appointment_id=:'ap4' AND kind='client_cancelled')=0);

-- Tope por clínica: solo cuentan las reservas activas
INSERT INTO public.clients(clinic_id,first_name,last_name,email) SELECT :'ca','Bot','N'||g,'bot'||g||'@example.com' FROM generate_series(1,45) g;
INSERT INTO public.appointments(clinic_id,client_id,professional_id,service_id,service_name,service_duration_minutes,service_price,starts_at,duration_minutes,buffer_minutes,status,source,cancelled_by,client_verified_at)
SELECT :'ca',c.id,:'pl',:'sv','Fisioterapia general',45,0,:'s9'::timestamptz + (row_number() over ())*interval '1 hour' + interval '20 days',45,0,'cancelled','public','system',NULL
FROM public.clients c WHERE c.clinic_id=:'ca' AND c.first_name='Bot';
SELECT t.as_service();
SELECT t.chk('A-02: 45 reservas canceladas/caducadas no activan el tope por clínica',
  (public.public_create_booking('clinica-segura',:'sv',:'pa',((:'d0'::date + 3 + time '09:00') AT TIME ZONE 'Europe/Madrid'),'Legit','Cliente','600100700','legit@example.com')->>'ok')='true');
RESET ROLE;
UPDATE public.appointments SET status='pending', cancelled_by=NULL, client_verified_at=now()
WHERE client_id IN (SELECT id FROM public.clients WHERE clinic_id=:'ca' AND first_name='Bot');
SELECT t.as_service();
SELECT t.chk('A-02: 40 reservas activas en una hora sí activan el tope (busy)',
  (public.public_create_booking('clinica-segura',:'sv',:'pa',((:'d0'::date + 3 + time '11:00') AT TIME ZONE 'Europe/Madrid'),'Otro','Legit','600100800','otro.legit@example.com')->>'code')='busy');
-- Reservas públicas con correo malicioso
SELECT t.chk('M-04: la reserva pública rechaza correos con separadores o formato con nombre',
  (SELECT bool_and((public.public_create_booking('clinica-segura',:'sv',:'pa',((:'d0'::date + 4 + time '09:00') AT TIME ZONE 'Europe/Madrid'),'Mal','Icioso','600100900', e)->>'code')='invalid')
   FROM unnest(ARRAY['a,victim@x.com','a;b@x.com','"x"<v@x.com>','Ana <ana@x.com>','ana@x.com otro@y.com', E'ana@x.com\nbcc:z@y.com']) e));
RESET ROLE;

\o
SELECT count(*) FILTER (WHERE ok) AS pass, count(*) FILTER (WHERE NOT ok) AS fail FROM t.results;
SELECT n, name, detail FROM t.results WHERE NOT ok ORDER BY n;
