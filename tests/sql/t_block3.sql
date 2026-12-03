-- Regresión de la auditoría, bloque 3: M-07 (acceso de n8n) y M-08 (IA y cuotas)
\i t_helpers.sql
-- En Supabase service_role tiene todos los privilegios sobre las tablas: se simula aquí
GRANT ALL ON public.clinic_settings, public.email_outbox, public.appointments, public.ai_usage, public.requests TO service_role;
INSERT INTO auth.users(id,email) VALUES
 ('00000000-0000-4000-8000-000000000001','u1@a.com'),('00000000-0000-4000-8000-000000000002','u2@b.com'),
 ('00000000-0000-4000-8000-000000000003','recep@a.com');
\set U1 '''00000000-0000-4000-8000-000000000001'''
\set U2 '''00000000-0000-4000-8000-000000000002'''
\set UR '''00000000-0000-4000-8000-000000000003'''
SELECT (date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '6 days')::date AS d0 \gset

SELECT t.as_user(:U1);
SELECT public.create_clinic('Clínica Aurora','clinica-aurora') AS ca \gset
RESET ROLE;
SELECT t.as_user(:U2);
SELECT public.create_clinic('Clínica Boreal','clinica-boreal') AS cb \gset
RESET ROLE;
INSERT INTO public.clinic_members(clinic_id,user_id,role) VALUES (:'ca',:UR,'receptionist');
SELECT private.platform_set_clinic_email(:'ca', TRUE, 100, 500, 'pruebas') \g /dev/null
SELECT private.platform_set_clinic_email(:'cb', TRUE, 100, 500, 'pruebas') \g /dev/null
UPDATE public.clinic_settings SET notification_email='avisos@aurora.example', send_client_emails=TRUE WHERE clinic_id=:'ca';
UPDATE public.clinic_settings SET notification_email='avisos@boreal.example', send_client_emails=TRUE WHERE clinic_id=:'cb';
-- Catálogo mínimo y una cita confirmada por clínica (genera correos a clínica y cliente)
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','Ana','A'),(:'cb','Bea','B');
SELECT id AS pa FROM public.professionals WHERE clinic_id=:'ca' \gset
SELECT id AS pb FROM public.professionals WHERE clinic_id=:'cb' \gset
SELECT id AS sa FROM public.services WHERE clinic_id=:'ca' ORDER BY name LIMIT 1 \gset
SELECT id AS sb FROM public.services WHERE clinic_id=:'cb' ORDER BY name LIMIT 1 \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (:'ca',:'pa',:'sa'),(:'cb',:'pb',:'sb');
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute)
  SELECT :'ca'::uuid,:'pa'::uuid,d,0,1440 FROM generate_series(1,7) d UNION ALL SELECT :'cb'::uuid,:'pb'::uuid,d,0,1440 FROM generate_series(1,7) d;
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'ca','Carla','Aurora','carla@cliente.example') RETURNING id AS cla \gset
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'cb','Bruno','Boreal','bruno@cliente.example') RETURNING id AS clb \gset
SELECT t.as_user(:U1);
SELECT public.create_appointment(:'ca',:'cla',:'pa',:'sa',((:'d0'::date + time '10:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS apa \gset
RESET ROLE;
SELECT t.as_user(:U2);
SELECT public.create_appointment(:'cb',:'clb',:'pb',:'sb',((:'d0'::date + time '10:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS apb \gset
RESET ROLE;
-- Los recordatorios (a días vista) no entran en las reclamaciones de esta prueba
UPDATE public.email_outbox SET send_after = now() + interval '30 days' WHERE kind='client_reminder';

-- =====================================================================
-- M-07 · URL pública
-- =====================================================================
SELECT t.chk('M-07: URL válida https', private.normalize_public_base_url('https://citas.aurora.example') = 'https://citas.aurora.example');
SELECT t.chk('M-07: barra final y ruta se normalizan', private.normalize_public_base_url('https://citas.aurora.example/app/') = 'https://citas.aurora.example/app');
SELECT t.chk('M-07: http solo para localhost', private.normalize_public_base_url('http://localhost:5180') = 'http://localhost:5180');
CREATE TEMP TABLE bad_urls(u text);
INSERT INTO bad_urls VALUES ('javascript:alert(1)'), ('http://evil.example'), ('https://user@evil.example'), ('https://evil.example?x=1'),
  ('https://evil.example#a'), ('https://EVIL.example'), ('https://evil.example/../x'), ('https://evil.example:99999'),
  ('https://evil .example'), ('https://evil.example/%2e%2e'), ('https://evil.example\@good.example'), ('https://evil.example/<b>'),
  ('https://localhost'), ('https://evil.example/a b'), ('ftp://evil.example'), ('https://-evil.example'), ('//evil.example'),
  ('https://evil.example"onmouseover="x'), ('http://127.0.0.1.evil.example');
SELECT t.chk('M-07: 19 URL maliciosas o raras rechazadas (22023)',
  (SELECT bool_and(t.err(format('SELECT private.normalize_public_base_url(%L)', u)) LIKE '22023|%') FROM bad_urls),
  (SELECT string_agg(u, ' ') FROM bad_urls WHERE t.err(format('SELECT private.normalize_public_base_url(%L)', u)) IS NULL));
SELECT private.platform_set_public_base_url('https://citas.bizflow.example') \g /dev/null
SELECT t.as_user(:U1);
SELECT t.chk('M-07: un administrador no puede cambiar la URL pública', t.err($$SELECT private.platform_set_public_base_url('https://evil.example')$$) LIKE '42501|%');
SELECT t.as_service();
SELECT t.chk('M-07: service_role no puede cambiar la URL pública', t.err($$SELECT private.platform_set_public_base_url('https://evil.example')$$) LIKE '42501|%');
SELECT t.as_n8n();
SELECT t.chk('M-07: n8n no puede cambiar la URL pública', t.err($$SELECT private.platform_set_public_base_url('https://evil.example')$$) LIKE '42501|%');
SELECT t.chk('M-07: n8n no lee la configuración de plataforma', t.err($$SELECT * FROM private.platform_settings$$) LIKE '42501|%');
RESET ROLE;

SELECT count(*) AS pending0 FROM public.email_outbox WHERE status='pending' AND send_after <= now() \gset
SELECT count(*) AS tok0 FROM public.appointment_cancel_tokens \gset
SELECT t.as_n8n();
SELECT t.chk('M-07: una URL distinta de la configurada hace fallar la reclamación', t.err($$SELECT * FROM public.claim_email_outbox(50, 'https://evil.example')$$) LIKE '42501|%');
SELECT t.chk('M-07: una URL maliciosa también', t.err($$SELECT * FROM public.claim_email_outbox(50, 'javascript:alert(1)')$$) IS NOT NULL);
RESET ROLE;
SELECT t.chk('M-07: tras el rechazo no se ha reclamado nada ni creado enlaces',
  (SELECT count(*) FROM public.email_outbox WHERE status='pending' AND send_after <= now()) = :pending0
  AND (SELECT count(*) FROM public.appointment_cancel_tokens) = :tok0
  AND (SELECT count(*) FROM public.email_outbox WHERE status='sending') = 0);

-- =====================================================================
-- M-07 · permisos de la cola
-- =====================================================================
SELECT t.as_service();
SELECT t.chk('M-07: service_role ya no puede reclamar la cola', t.err($$SELECT * FROM public.claim_email_outbox(1, NULL)$$) LIKE '42501|%');
SELECT t.chk('M-07: service_role ya no puede marcar envíos', t.err($$SELECT public.mark_email_outbox(1, true, NULL)$$) LIKE '42501|%');
SELECT t.as_user(:U1);
SELECT t.chk('M-07: un usuario no puede reclamar la cola', t.err($$SELECT * FROM public.claim_email_outbox(1, NULL)$$) LIKE '42501|%');
SELECT t.as_anon();
SELECT t.chk('M-07: anon no puede reclamar la cola', t.err($$SELECT * FROM public.claim_email_outbox(1, NULL)$$) LIKE '42501|%');
SELECT t.as_n8n();
SELECT t.chk('M-07: n8n no lee tablas (cola, citas, clientes, tokens)',
  t.err($$SELECT 1 FROM public.email_outbox$$) LIKE '42501|%' AND t.err($$SELECT 1 FROM public.appointments$$) LIKE '42501|%'
  AND t.err($$SELECT 1 FROM public.clients$$) LIKE '42501|%' AND t.err($$SELECT 1 FROM public.appointment_cancel_tokens$$) LIKE '42501|%');
SELECT t.chk('M-07: n8n no puede crear correos ni enlaces a su antojo',
  t.err(format($$INSERT INTO public.email_outbox(clinic_id,kind,to_email) VALUES (%L,'clinic_requested','x@evil.example')$$, :'ca')) LIKE '42501|%'
  AND t.err(format($$INSERT INTO public.appointment_cancel_tokens(token_hash,clinic_id,appointment_id,expires_at) VALUES ('x',%L,%L,now()+interval '1 day')$$, :'ca', :'apa')) LIKE '42501|%');
SELECT t.chk('M-07: n8n no puede ejecutar funciones de reserva, IA ni de administración',
  t.err($$SELECT public.consume_ai_quota()$$) LIKE '42501|%'
  AND t.err(format($$SELECT public.set_appointment_status(%L,'cancelled','x')$$, :'apa')) LIKE '42501|%'
  AND t.err($$SELECT private.platform_register_email_worker('bizflow_n8n_x')$$) LIKE '42501|%');
RESET ROLE;
SELECT t.chk('M-07: una fila de la cola no puede apuntar a la cita de otra clínica (FK compuesta)',
  t.err(format($$INSERT INTO public.email_outbox(clinic_id,appointment_id,kind,to_email) VALUES (%L,%L,'client_confirmed','x@y.example')$$, :'ca', :'apb')) LIKE '23503|%');

-- =====================================================================
-- M-07 · trabajadores: alcance por clínica, interruptor y rotación
-- =====================================================================
SELECT t.chk('M-07: no se puede registrar como trabajador un rol de la API',
  t.err($$SELECT private.platform_register_email_worker('authenticated')$$) LIKE '22023|%'
  AND t.err($$SELECT private.platform_register_email_worker('service_role')$$) LIKE '22023|%'
  AND t.err($$SELECT private.platform_register_email_worker('postgres')$$) LIKE '22023|%');
CREATE ROLE bizflow_n8n_su SUPERUSER NOLOGIN;
SELECT t.chk('M-07: ni un rol con privilegios elevados', t.err($$SELECT private.platform_register_email_worker('bizflow_n8n_su')$$) LIKE '42501|%');
DROP ROLE bizflow_n8n_su;
SELECT t.chk('M-07: clínicas inexistentes rechazadas', t.err($$SELECT private.platform_register_email_worker('bizflow_n8n_z', ARRAY['00000000-0000-0000-0000-00000000dead']::uuid[])$$) LIKE '22023|%');
SELECT private.platform_register_email_worker('bizflow_n8n_aurora', ARRAY[:'ca']::uuid[], 'n8n propio de Aurora') \g /dev/null
GRANT USAGE ON SCHEMA t TO bizflow_n8n_aurora;
SELECT t.chk('M-07: el trabajador nuevo nace sin login ni privilegios',
  (SELECT NOT rolcanlogin AND NOT rolsuper AND NOT rolbypassrls AND NOT rolinherit FROM pg_roles WHERE rolname='bizflow_n8n_aurora'));

-- n8n global: solo ve la clínica B (la A tiene su propio trabajador)
SELECT t.as_n8n();
CREATE TEMP TABLE got_global AS SELECT * FROM public.claim_email_outbox(50, NULL);
RESET ROLE;
SELECT t.chk('M-07: el trabajador global no reclama correos de una clínica con trabajador propio',
  NOT EXISTS (SELECT 1 FROM got_global g JOIN public.email_outbox o ON o.id=g.id WHERE o.clinic_id=:'ca')
  AND EXISTS (SELECT 1 FROM got_global g JOIN public.email_outbox o ON o.id=g.id WHERE o.clinic_id=:'cb'),
  (SELECT string_agg(o.clinic_id::text,',') FROM got_global g JOIN public.email_outbox o ON o.id=g.id));
SELECT t.chk('M-07: sin URL en la llamada se usa la de la plataforma',
  (SELECT bool_and(payload->>'cancel_url' LIKE 'https://citas.bizflow.example/cancelar/%') FROM got_global WHERE payload ? 'cancel_url')
  AND EXISTS (SELECT 1 FROM got_global WHERE payload ? 'cancel_url'));
SELECT t.chk('M-07: los enlaces de cancelación generados son de citas de la clínica del correo',
  NOT EXISTS (SELECT 1 FROM public.appointment_cancel_tokens k JOIN public.appointments a ON a.id=k.appointment_id WHERE k.clinic_id <> a.clinic_id));
SET ROLE bizflow_n8n_aurora;
CREATE TEMP TABLE got_a AS SELECT * FROM public.claim_email_outbox(50, 'https://citas.bizflow.example/');
RESET ROLE;
SELECT t.chk('M-07: el trabajador de Aurora solo reclama correos de Aurora',
  EXISTS (SELECT 1 FROM got_a) AND NOT EXISTS (SELECT 1 FROM got_a g JOIN public.email_outbox o ON o.id=g.id WHERE o.clinic_id<>:'ca'));
SELECT min(id) AS gid_b FROM got_global \gset
SET ROLE bizflow_n8n_aurora;
SELECT public.mark_email_outbox(:gid_b, true, NULL);
RESET ROLE;
SELECT t.chk('M-07: el trabajador de Aurora no puede marcar un correo de otra clínica', (SELECT status FROM public.email_outbox WHERE id=:gid_b)='sending');
SELECT t.as_n8n();
SELECT public.mark_email_outbox(:gid_b, true, NULL);
RESET ROLE;
SELECT t.chk('M-07: el global sí marca los suyos', (SELECT status FROM public.email_outbox WHERE id=:gid_b)='sent');
SELECT t.chk('M-07: registro de reclamaciones sin datos personales',
  (SELECT count(*) FROM private.email_worker_log WHERE worker IN ('bizflow_n8n','bizflow_n8n_aurora')) >= 2
  AND (SELECT array_agg(column_name::text ORDER BY column_name) FROM information_schema.columns WHERE table_schema='private' AND table_name='email_worker_log')
      = ARRAY['at','claimed','clinics','id','worker']);

-- Interruptor inmediato
SELECT private.platform_set_email_worker_enabled('bizflow_n8n_aurora', FALSE) \g /dev/null
SET ROLE bizflow_n8n_aurora;
SELECT t.chk('M-07: trabajador deshabilitado → no puede reclamar', t.err($$SELECT * FROM public.claim_email_outbox(5, NULL)$$) LIKE '42501|%');
SELECT t.chk('M-07: ni marcar', t.err($$SELECT public.mark_email_outbox(1, true, NULL)$$) LIKE '42501|%');
RESET ROLE;
SELECT private.platform_set_email_worker_enabled('bizflow_n8n_aurora', TRUE) \g /dev/null
-- Rol con permiso pero sin registrar (p. ej. concedido a mano): no basta
CREATE ROLE bizflow_n8n_manual NOLOGIN;
GRANT USAGE ON SCHEMA public, t TO bizflow_n8n_manual;
GRANT EXECUTE ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) TO bizflow_n8n_manual;
SET ROLE bizflow_n8n_manual;
SELECT t.chk('M-07: un rol con EXECUTE pero no registrado no puede reclamar', t.err($$SELECT * FROM public.claim_email_outbox(5, NULL)$$) LIKE '42501|%');
RESET ROLE;
REVOKE ALL ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) FROM bizflow_n8n_manual;
REVOKE USAGE ON SCHEMA public, t FROM bizflow_n8n_manual;
DROP ROLE bizflow_n8n_manual;

-- Rotación: segundo rol global en paralelo, cambio, retirada del antiguo
SELECT private.platform_register_email_worker('bizflow_n8n_2', NULL, 'rotación') \g /dev/null
GRANT USAGE ON SCHEMA t TO bizflow_n8n_2;
SELECT t.as_user(:U2);
SELECT public.set_appointment_status(:'apb','pending') \g /dev/null
SELECT public.set_appointment_status(:'apb','confirmed') \g /dev/null
RESET ROLE;
UPDATE public.email_outbox SET send_after = now() + interval '30 days' WHERE kind='client_reminder';
SET ROLE bizflow_n8n_2;
CREATE TEMP TABLE got_r1 AS SELECT * FROM public.claim_email_outbox(1, NULL);
RESET ROLE;
SELECT t.as_n8n();
CREATE TEMP TABLE got_r2 AS SELECT * FROM public.claim_email_outbox(50, NULL);
RESET ROLE;
SELECT t.chk('M-07: durante la rotación los dos roles trabajan sin duplicar envíos',
  (SELECT count(*) FROM got_r1) = 1 AND NOT EXISTS (SELECT 1 FROM got_r1 JOIN got_r2 USING (id)) AND (SELECT count(*) FROM got_r2) >= 1);
SELECT private.platform_retire_email_worker('bizflow_n8n_2') \g /dev/null
SELECT t.chk('M-07: el rol retirado pierde permisos, login y registro',
  NOT has_function_privilege('bizflow_n8n_2', 'public.claim_email_outbox(integer,text)', 'EXECUTE')
  AND NOT (SELECT rolcanlogin FROM pg_roles WHERE rolname='bizflow_n8n_2')
  AND NOT EXISTS (SELECT 1 FROM private.email_workers WHERE worker_role='bizflow_n8n_2'));
SET ROLE bizflow_n8n_2;
SELECT t.chk('M-07: y ya no puede reclamar', t.err($$SELECT * FROM public.claim_email_outbox(5, NULL)$$) LIKE '42501|%');
RESET ROLE;

-- =====================================================================
-- M-07 · avisos de nueva solicitud por la cola (sin workflow privilegiado)
-- =====================================================================
SELECT t.as_user(:U1);
INSERT INTO public.requests(user_id, clinic_id, first_name, last_name, email, phone, service, message)
VALUES (:U1, :'ca', 'Elena', 'Solicitud', 'elena@cliente.example', '611222333', 'Fisioterapia', 'Me duele la rodilla desde la operación') RETURNING id AS rq1 \gset
RESET ROLE;
SELECT t.chk('M-07: nueva solicitud → aviso en la cola al correo de avisos de SU clínica',
  (SELECT count(*) FROM public.email_outbox WHERE dedupe_key='request:'||:'rq1' AND kind='clinic_new_request' AND to_email='avisos@aurora.example' AND clinic_id=:'ca')=1);
SELECT t.chk('M-07/M-08: el aviso no lleva el mensaje, el correo ni el teléfono del solicitante',
  (SELECT NOT (payload::text ~* 'rodilla|elena@|611222333') AND payload->>'client_name'='Elena Solicitud' FROM public.email_outbox WHERE dedupe_key='request:'||:'rq1'));
SELECT t.chk('M-07: la solicitud queda marcada como notificada', (SELECT notified_at IS NOT NULL FROM public.requests WHERE id=:'rq1'));
SELECT private.platform_set_clinic_email(:'cb', FALSE, NULL, NULL, 'pruebas') \g /dev/null
SELECT t.as_user(:U2);
INSERT INTO public.requests(user_id, clinic_id, first_name, last_name, email, service, message)
VALUES (:U2, :'cb', 'Berta', 'Sin', 'berta@cliente.example', 'Masaje', 'Hola') RETURNING id AS rq2 \gset
RESET ROLE;
SELECT t.chk('M-07: clínica sin correo habilitado → sin aviso por correo (A-01)',
  NOT EXISTS (SELECT 1 FROM public.email_outbox WHERE dedupe_key='request:'||:'rq2') AND (SELECT notified_at IS NULL FROM public.requests WHERE id=:'rq2'));
SELECT private.platform_set_clinic_email(:'cb', TRUE, 100, 500, 'pruebas') \g /dev/null
SET ROLE bizflow_n8n_aurora;
SELECT t.chk('M-07: el trabajador de Aurora recibe el aviso de la solicitud',
  EXISTS (SELECT 1 FROM public.claim_email_outbox(50, NULL) WHERE kind='clinic_new_request'));
RESET ROLE;
-- Anonimizar al cliente borra también el contenido del aviso
SELECT t.as_user(:U1);
INSERT INTO public.requests(user_id, clinic_id, first_name, last_name, email, service, message)
VALUES (:U1, :'ca', 'Carla', 'Aurora', 'carla@cliente.example', 'Fisioterapia', 'Otra consulta') RETURNING id AS rq3 \gset
SELECT public.set_appointment_status(:'apa','cancelled','prueba') \g /dev/null
SELECT public.anonymize_client(:'cla','Solicitud del interesado') \g /dev/null
RESET ROLE;
SELECT t.chk('M-06/M-07: al anonimizar, el aviso pendiente de su solicitud se vacía y no sale',
  (SELECT status='cancelled' AND payload='{}'::jsonb FROM public.email_outbox WHERE dedupe_key='request:'||:'rq3'));

-- =====================================================================
-- M-08 · IA: cuota por clínica, por usuario, interruptor y aislamiento
-- =====================================================================
INSERT INTO public.requests(user_id, clinic_id, first_name, last_name, email, service, message)
SELECT :U1, :'ca', 'R'||g, 'A', 'r'||g||'@a.example', 'Fisio', 'mensaje '||g FROM generate_series(1,8) g;
INSERT INTO public.requests(user_id, clinic_id, first_name, last_name, email, service, message)
SELECT :U2, :'cb', 'R'||g, 'B', 'r'||g||'@b.example', 'Fisio', 'mensaje '||g FROM generate_series(1,8) g;
CREATE TEMP TABLE ra AS SELECT id, row_number() OVER (ORDER BY first_name) n FROM public.requests WHERE clinic_id=:'ca' AND last_name='A';
CREATE TEMP TABLE rb AS SELECT id, row_number() OVER (ORDER BY first_name) n FROM public.requests WHERE clinic_id=:'cb' AND last_name='B';
GRANT SELECT ON ra, rb TO authenticated;
SELECT private.platform_set_clinic_ai(:'ca', 3, 10) \g /dev/null
SELECT t.chk('M-08: valores por defecto de la clínica B (100/día, 10/min, activada)',
  (SELECT ai_enabled AND ai_max_per_day=100 AND ai_max_per_minute=10 FROM public.clinic_settings WHERE clinic_id=:'cb'));

SELECT t.as_user(:U1);
SELECT public.consume_ai_quota_for_request((SELECT id FROM ra WHERE n=1))->>'code' AS q1 \gset
SELECT public.consume_ai_quota_for_request((SELECT id FROM ra WHERE n=2))->>'code' AS q2 \gset
SELECT t.as_user(:UR);
SELECT public.consume_ai_quota_for_request((SELECT id FROM ra WHERE n=3))->>'code' AS q3 \gset
SELECT public.consume_ai_quota_for_request((SELECT id FROM ra WHERE n=4))->>'code' AS q4 \gset
SELECT t.as_user(:U1);
SELECT public.consume_ai_quota_for_request((SELECT id FROM ra WHERE n=5))->>'code' AS q5 \gset
RESET ROLE;
SELECT t.chk('M-08: dos usuarios de la misma clínica comparten la cuota (3/día): 2 + 1 permitidos, el resto no',
  :'q1'='ok' AND :'q2'='ok' AND :'q3'='ok' AND :'q4'='clinic_limit' AND :'q5'='clinic_limit', :'q1'||:'q2'||:'q3'||:'q4'||:'q5');
SELECT t.chk('M-08: el consumo queda asociado a la clínica y a la solicitud',
  (SELECT count(*) FROM public.ai_usage WHERE clinic_id=:'ca' AND request_id IS NOT NULL)=3);

SELECT t.as_user(:U2);
SELECT public.consume_ai_quota_for_request((SELECT id FROM rb WHERE n=1))->>'code' AS b1 \gset
SELECT public.consume_ai_quota_for_request((SELECT id FROM ra WHERE n=6))->>'code' AS bx \gset
RESET ROLE;
SELECT t.chk('M-08: la cuota agotada de A no afecta a B', :'b1'='ok', :'b1');
SELECT t.chk('M-08: un usuario de B no puede consumir sobre una solicitud de A (no encontrada) ni gastar su cuota',
  :'bx'='not_found' AND (SELECT count(*) FROM public.ai_usage WHERE clinic_id=:'ca')=3);
SELECT t.chk('M-08: el uso de B no cuenta para A', (SELECT count(*) FROM public.ai_usage WHERE clinic_id=:'cb')=1);

SELECT t.as_user(:U2);
SELECT public.consume_ai_quota_for_request((SELECT id FROM rb WHERE n=2))->>'code' AS d1 \gset
SELECT public.consume_ai_quota_for_request((SELECT id FROM rb WHERE n=2))->>'code' AS d2 \gset
RESET ROLE;
SELECT t.chk('M-08: el mismo análisis pedido dos veces a la vez no se paga dos veces', :'d1'='ok' AND :'d2'='in_progress', :'d1'||'/'||:'d2');
SELECT t.as_user(:U2);
SELECT string_agg(public.consume_ai_quota_for_request(id)->>'code', ',' ORDER BY n) AS seq FROM rb WHERE n BETWEEN 3 AND 6 \gset
RESET ROLE;
SELECT t.chk('M-08: segunda barrera por usuario (5 por minuto) aunque la clínica tenga margen', :'seq'='ok,ok,ok,user_limit', :'seq');

-- Interruptor por clínica
SELECT t.as_user(:UR);
SELECT t.chk('M-08: recepción no puede desactivar la IA (RLS de configuración: solo admin)',
  t.cnt(format($$UPDATE public.clinic_settings SET ai_enabled=false WHERE clinic_id=%L$$, :'ca')) = 0);
SELECT t.as_user(:U1);
SELECT t.chk('M-08: el administrador no puede subir sus límites de IA (coste)',
  t.err(format($$UPDATE public.clinic_settings SET ai_max_per_day=10000 WHERE clinic_id=%L$$, :'ca')) LIKE '42501|%');
UPDATE public.clinic_settings SET ai_enabled=false WHERE clinic_id=:'cb';
UPDATE public.clinic_settings SET ai_enabled=false WHERE clinic_id=:'ca';
RESET ROLE;
SELECT t.chk('M-08: el administrador de otra clínica no puede desactivarle la IA', (SELECT ai_enabled FROM public.clinic_settings WHERE clinic_id=:'cb'));
SELECT t.as_service();
SELECT t.chk('M-08: service_role tampoco cambia los límites (guardia)',
  t.err(format($$UPDATE public.clinic_settings SET ai_max_per_minute=100 WHERE clinic_id=%L$$, :'ca')) LIKE '42501|%');
RESET ROLE;
SELECT private.platform_set_clinic_ai(:'ca', 100, 10) \g /dev/null
SELECT t.as_user(:U1);
SELECT public.consume_ai_quota_for_request((SELECT id FROM ra WHERE n=7))->>'code' AS dis \gset
SELECT t.chk('M-08: la función antigua también respeta el interruptor de la clínica', public.consume_ai_quota() = false);
RESET ROLE;
SELECT t.chk('M-08: IA desactivada en la clínica → no se consume', :'dis'='disabled', :'dis');
SELECT t.as_user(:U1);
UPDATE public.clinic_settings SET ai_enabled=true WHERE clinic_id=:'ca';
SELECT t.chk('M-08: reactivada → la función antigua también cuenta en la cuota de la clínica',
  public.consume_ai_quota() = true);
SELECT (public.ai_usage_status(:'ca')) AS st \gset
SELECT t.chk('M-08: estado de uso para la configuración', (:'st'::jsonb->>'clinic_used_today')::int = 4 AND (:'st'::jsonb->>'enabled')::boolean, :'st');
SELECT t.chk('M-08: el estado de otra clínica no es visible', t.err(format($$SELECT public.ai_usage_status(%L)$$, :'cb')) IS NOT NULL);
RESET ROLE;
SELECT t.as_anon();
SELECT t.chk('M-08: anon no puede consumir cuota', t.err(format($$SELECT public.consume_ai_quota_for_request(%L)$$, :'rq1')) LIKE '42501|%');
RESET ROLE;
SELECT t.chk('M-08: authenticated no lee ai_usage directamente', has_table_privilege('authenticated','public.ai_usage','SELECT') = false);

\o
SELECT count(*) FILTER (WHERE ok) AS pass, count(*) FILTER (WHERE NOT ok) AS fail FROM t.results;
SELECT name, detail FROM t.results WHERE NOT ok;
