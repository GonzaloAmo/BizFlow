\i t_helpers.sql
INSERT INTO auth.users(id,email) VALUES ('00000000-0000-4000-8000-000000000001','u1@a.com'),('00000000-0000-4000-8000-000000000002','u2@b.com');
\set U1 '''00000000-0000-4000-8000-000000000001'''
\set U2 '''00000000-0000-4000-8000-000000000002'''
SELECT t.as_user(:U1);
SELECT public.create_clinic('Clínica Pública','clinica-publica') AS ca \gset
SELECT t.as_user(:U2);
SELECT public.create_clinic('Clínica Ajena','clinica-ajena') AS cb \gset
SELECT id AS sb FROM public.services WHERE clinic_id=:'cb' LIMIT 1 \gset
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'cb','Zoe','Ajena') RETURNING id AS pzb \gset
SELECT t.as_user(:U1);
INSERT INTO public.professionals(clinic_id,first_name,last_name,email,phone,specialty) VALUES (:'ca','Ana','Pérez','ana-secreto@clinica.com','600000001','Fisioterapia deportiva') RETURNING id AS pa1 \gset
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','Luis','Gómez') RETURNING id AS pa2 \gset
SELECT id AS s45 FROM public.services WHERE clinic_id=:'ca' AND name='Fisioterapia general' \gset
SELECT id AS s60 FROM public.services WHERE clinic_id=:'ca' AND name='Rehabilitación' \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (:'ca',:'pa1',:'s45'),(:'ca',:'pa2',:'s45'),(:'ca',:'pa1',:'s60');
-- Ana: 09-14 y 16-20 (descanso 14-16). Luis: 09-14
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute) SELECT :'ca',:'pa1',d,540,840 FROM generate_series(1,7) d;
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute) SELECT :'ca',:'pa1',d,960,1200 FROM generate_series(1,7) d;
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute) SELECT :'ca',:'pa2',d,540,840 FROM generate_series(1,7) d;
RESET ROLE;
SELECT (date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '10 days')::date AS d0 \gset
SELECT ((:'d0'::date + time '09:00') AT TIME ZONE 'Europe/Madrid') AS t9 \gset
SELECT ((:'d0'::date + time '14:15') AT TIME ZONE 'Europe/Madrid') AS t1415 \gset
SELECT ((:'d0'::date + time '16:00') AT TIME ZONE 'Europe/Madrid') AS t16 \gset
SELECT ((:'d0'::date + time '10:07') AT TIME ZONE 'Europe/Madrid') AS t1007 \gset

-- ===== permisos =====
SELECT t.as_anon();
SELECT t.chk('anon no ejecuta public_clinic_info', t.err($$SELECT public.public_clinic_info('clinica-publica')$$) LIKE '42501%');
SELECT t.chk('anon no ejecuta public_create_booking', t.err(format($$SELECT public.public_create_booking('clinica-publica',%L,NULL,now(),'A','B','600111222','a@b.com')$$,:'s45')) LIKE '42501%');
SELECT t.chk('anon no ejecuta public_rate_limit', t.err($$SELECT public.public_rate_limit('k',1,60)$$) LIKE '42501%');
SELECT t.chk('anon no lee public_rate_events', t.err($$SELECT * FROM public.public_rate_events$$) LIKE '42501%');
SELECT t.as_user(:U1);
SELECT t.chk('authenticated no ejecuta public_create_booking', t.err(format($$SELECT public.public_create_booking('clinica-publica',%L,NULL,now(),'A','B','600111222','a@b.com')$$,:'s45')) LIKE '42501%');
SELECT t.chk('authenticated no ejecuta public_availability', t.err(format($$SELECT public.public_availability('clinica-publica',%L,NULL,current_date,current_date)$$,:'s45')) LIKE '42501%');
SELECT t.chk('authenticated no lee public_rate_events', t.err($$SELECT * FROM public.public_rate_events$$) LIKE '42501%');
RESET ROLE;

-- ===== info pública =====
SELECT t.as_service();
SELECT t.chk('reservas desactivadas: found=false', (public.public_clinic_info('clinica-publica')->>'found')='false');
SELECT t.chk('slug inexistente: mismo resultado', public.public_clinic_info('no-existe') = public.public_clinic_info('clinica-publica'));
SELECT t.chk('slug con formato inválido: found=false', (public.public_clinic_info('X; DROP')->>'found')='false');
SELECT t.chk('reservas desactivadas: disponibilidad rechazada', (public.public_availability('clinica-publica',:'s45',NULL,:'d0'::date,:'d0'::date)->>'ok')='false');
SELECT t.chk('reservas desactivadas: reserva rechazada', (public.public_create_booking('clinica-publica',:'s45',NULL,:'t9','A','B','600111222','a@b.com')->>'code')='not_found');
RESET ROLE;
UPDATE public.clinic_settings SET public_booking_enabled=true WHERE clinic_id=:'ca';
SELECT t.as_service();
SELECT t.chk('A-01/A-02: reserva activada pero correo sin habilitar: found=false', (public.public_clinic_info('clinica-publica')->>'found')='false');
SELECT t.chk('A-02: sin correo habilitado no se puede reservar', (public.public_create_booking('clinica-publica',:'s45',NULL,:'t9','A','B','600111222','a@b.com')->>'code')='not_found');
RESET ROLE;
SELECT private.platform_set_clinic_email(:'ca', TRUE, 200, 1000, 'pruebas');
SELECT t.as_service();
SELECT public.public_clinic_info('clinica-publica') AS info \gset
SELECT t.chk('activadas: found=true y nombre', (:'info'::jsonb->>'found')='true' AND (:'info'::jsonb->'clinic'->>'name')='Clínica Pública');
SELECT t.chk('lista los 2 servicios con profesional (Masaje sin profesional no sale)', jsonb_array_length(:'info'::jsonb->'services')=2, :'info'::jsonb->>'services');
SELECT t.chk('lista 2 profesionales', jsonb_array_length(:'info'::jsonb->'professionals')=2);
SELECT t.chk('no expone email ni teléfono del profesional', position('ana-secreto' in :'info') = 0 AND position('600000001' in :'info') = 0);
SELECT t.chk('no expone clinic_id ni created_by', position(:'ca' in :'info') = 0);
RESET ROLE;

-- ===== disponibilidad =====
SELECT t.as_service();
SELECT public.public_availability('clinica-publica',:'s45',NULL,:'d0'::date,:'d0'::date) AS av \gset
SELECT t.chk('disponibilidad ok', (:'av'::jsonb->>'ok')='true');
SELECT t.chk('incluye 09:00 y 16:00 (Ana)', (:'av'::jsonb->'slots') @> to_jsonb(:'t9'::timestamptz) AND (:'av'::jsonb->'slots') @> to_jsonb(:'t16'::timestamptz));
SELECT t.chk('no incluye 14:15 (descanso de Ana y fuera de Luis)', NOT ((:'av'::jsonb->'slots') @> to_jsonb(:'t1415'::timestamptz)));
SELECT t.chk('no incluye minutos fuera de rejilla de 15', NOT ((:'av'::jsonb->'slots') @> to_jsonb(:'t1007'::timestamptz)));
SELECT t.chk('rango de más de 14 días rechazado', (public.public_availability('clinica-publica',:'s45',NULL,:'d0'::date,:'d0'::date+14)->>'ok')='false');
SELECT t.chk('servicio de otra clínica rechazado', (public.public_availability('clinica-publica',:'sb',NULL,:'d0'::date,:'d0'::date)->>'ok')='false');
SELECT t.chk('profesional de otra clínica rechazado', (public.public_availability('clinica-publica',:'s45',:'pzb',:'d0'::date,:'d0'::date)->>'ok')='false');
SELECT public.public_availability('clinica-publica',:'s45',:'pa2',:'d0'::date,:'d0'::date) AS avl \gset
SELECT t.chk('Luis solo trabaja de mañana: sin franja a las 16:00', NOT ((:'avl'::jsonb->'slots') @> to_jsonb(:'t16'::timestamptz)) AND (:'avl'::jsonb->'slots') @> to_jsonb(:'t9'::timestamptz));
SELECT t.chk('hoy no hay franjas por la antelación mínima', jsonb_array_length(public.public_availability('clinica-publica',:'s45',NULL,current_date,current_date)->'slots') < 40);
RESET ROLE;

-- ===== reservar =====
SELECT t.as_service();
SELECT public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t9','Carla','Soto Ruiz','+34 600 111 222','Carla@Mail.com') AS b1 \gset
SELECT t.chk('reserva pública ok', (:'b1'::jsonb->>'ok')='true', :'b1');
SELECT t.chk('la respuesta no contiene ids internos', position('"id"' in :'b1') = 0 AND position(:'ca' in :'b1') = 0 AND position(:'pa1' in :'b1') = 0);
RESET ROLE;
SELECT t.chk('queda pendiente, origen public y profesional asignado', (SELECT count(*) FROM public.appointments WHERE clinic_id=:'ca' AND status='pending' AND source='public' AND professional_id=:'pa1')=1);
SELECT t.chk('copia del servicio guardada', (SELECT service_name='Fisioterapia general' AND duration_minutes=45 FROM public.appointments WHERE clinic_id=:'ca' LIMIT 1));
SELECT t.chk('cliente creado con correo en minúsculas', (SELECT count(*) FROM public.clients WHERE clinic_id=:'ca' AND email='carla@mail.com')=1);
SELECT t.chk('A-02: reserva sin verificar: solo el correo de verificación, sin avisos a la clínica', (SELECT count(*) FROM public.notifications WHERE clinic_id=:'ca')=0 AND (SELECT string_agg(kind,',') FROM public.email_outbox WHERE clinic_id=:'ca')='client_verify', (SELECT string_agg(kind,',') FROM public.email_outbox WHERE clinic_id=:'ca'));
SELECT t.chk('A-02: la respuesta indica verificación pendiente', (:'b1'::jsonb->>'needs_verification')='true' AND (:'b1'::jsonb->>'verify_minutes')='30');
-- Simula que Carla verifica su reserva para poder seguir reservando con el mismo correo
UPDATE public.appointments SET client_verified_at=now() WHERE client_id=(SELECT id FROM public.clients WHERE clinic_id=:'ca' AND email='carla@mail.com');
SELECT t.chk('A-02: al verificar se avisa a la clínica', (SELECT count(*) FROM public.notifications WHERE clinic_id=:'ca' AND kind='appointment_requested')=1);
SELECT t.as_service();
SELECT t.chk('mismo hueco con el mismo profesional: slot_unavailable', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t9','Otro','Cliente','600333444','otro@mail.com')->>'code')='slot_unavailable');
SELECT public.public_create_booking('clinica-publica',:'s45',NULL,:'t9','Dani','Lopez','600555666','dani@mail.com') AS b2 \gset
SELECT t.chk('"cualquiera" asigna otro profesional libre', (:'b2'::jsonb->>'ok')='true' AND (:'b2'::jsonb->>'professional_name')='Luis Gómez', :'b2');
SELECT t.chk('tercero a la misma hora: no queda nadie', (public.public_create_booking('clinica-publica',:'s45',NULL,:'t9','Eva','Ruiz','600777888','eva@mail.com')->>'code')='slot_unavailable');
SELECT t.chk('hora fuera de la rejilla de 15 min rechazada', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t1007','Eva','Ruiz','600777888','eva@mail.com')->>'ok')='false');
SELECT t.chk('durante el descanso rechazada', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t1415','Eva','Ruiz','600777888','eva@mail.com')->>'ok')='false');
SELECT t.chk('en el pasado rechazada', (public.public_create_booking('clinica-publica',:'s45',:'pa1',now()-interval '1 day','Eva','Ruiz','600777888','eva@mail.com')->>'ok')='false');
SELECT t.chk('servicio que el profesional no ofrece rechazado', (public.public_create_booking('clinica-publica',:'s60',:'pa2',:'t16','Eva','Ruiz','600777888','eva@mail.com')->>'ok')='false');
SELECT t.chk('profesional de otra clínica rechazado', (public.public_create_booking('clinica-publica',:'s45',:'pzb',:'t16','Eva','Ruiz','600777888','eva@mail.com')->>'ok')='false');
SELECT t.chk('servicio de otra clínica rechazado', (public.public_create_booking('clinica-publica',:'sb',:'pa1',:'t16','Eva','Ruiz','600777888','eva@mail.com')->>'ok')='false');
SELECT t.chk('correo inválido', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t16','Eva','Ruiz','600777888','no-es-correo')->>'code')='invalid');
SELECT t.chk('teléfono inválido', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t16','Eva','Ruiz','abc','eva@mail.com')->>'code')='invalid');
SELECT t.chk('nombre vacío', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t16','  ','Ruiz','600777888','eva@mail.com')->>'code')='invalid');
SELECT t.chk('nombre demasiado largo', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t16',repeat('a',81),'Ruiz','600777888','eva@mail.com')->>'code')='invalid');
SELECT t.chk('inyección SQL en el nombre se guarda como texto', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t16',$$Robert'); DROP TABLE clients;--$$,'X','600777888','bob@mail.com')->>'ok')='true');
RESET ROLE;
SELECT t.chk('la tabla clients sigue existiendo', to_regclass('public.clients') IS NOT NULL);
SELECT t.as_service();
-- cliente existente por correo: no se sobrescriben sus datos
SELECT t.chk('mismo correo reutiliza el cliente y no cambia sus datos', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t16'::timestamptz + interval '1 hour','Nombre Distinto','Otro','600999000','carla@mail.com')->>'ok')='true');
RESET ROLE;
UPDATE public.appointments SET client_verified_at=now() WHERE client_id=(SELECT id FROM public.clients WHERE clinic_id=:'ca' AND email='carla@mail.com') AND client_verified_at IS NULL;
SELECT t.chk('sigue habiendo un solo cliente carla y con sus datos originales', (SELECT count(*) FROM public.clients WHERE clinic_id=:'ca' AND email='carla@mail.com')=1 AND (SELECT first_name='Carla' FROM public.clients WHERE clinic_id=:'ca' AND email='carla@mail.com'));
-- tope de 3 reservas activas por cliente
SELECT t.as_service();
SELECT public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t16'::timestamptz + interval '2 hour','x','y','600999000','carla@mail.com') ->>'ok' AS ok3 \gset
SELECT t.chk('tercera reserva activa de Carla permitida', :'ok3'='true');
RESET ROLE;
UPDATE public.appointments SET client_verified_at=now() WHERE client_id=(SELECT id FROM public.clients WHERE clinic_id=:'ca' AND email='carla@mail.com') AND client_verified_at IS NULL;
SELECT t.as_service();
SELECT t.chk('cuarta reserva activa de Carla rechazada (too_many)', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t16'::timestamptz + interval '3 hour','x','y','600999000','carla@mail.com')->>'code')='too_many');
RESET ROLE;

-- ===== ausencias y margen =====
SELECT ((:'d0'::date + 1 + time '10:00') AT TIME ZONE 'Europe/Madrid') AS n10 \gset
SELECT ((:'d0'::date + 1 + time '12:00') AT TIME ZONE 'Europe/Madrid') AS n12 \gset
SELECT t.as_user(:U1);
INSERT INTO public.time_off(clinic_id,professional_id,kind,starts_at,ends_at) VALUES (:'ca',:'pa1','vacation',:'n10',:'n12');
RESET ROLE;
SELECT t.as_service();
SELECT t.chk('durante una ausencia no se puede reservar con ese profesional', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'n10'::timestamptz + interval '15 minutes','Ana','Z','600123123','ausencia@mail.com')->>'ok')='false');
SELECT public.public_availability('clinica-publica',:'s45',:'pa1',(:'d0'::date+1),(:'d0'::date+1)) AS avab \gset
SELECT t.chk('la disponibilidad no ofrece franjas durante la ausencia', NOT ((:'avab'::jsonb->'slots') @> to_jsonb(:'n10'::timestamptz)));
RESET ROLE;

-- ===== antiabuso: tope por clínica =====
SELECT t.as_service();
SELECT t.chk('rate limit: 3 permitidos', public.public_rate_limit('ip:x',3,60) AND public.public_rate_limit('ip:x',3,60) AND public.public_rate_limit('ip:x',3,60));
SELECT t.chk('rate limit: el cuarto se bloquea', NOT public.public_rate_limit('ip:x',3,60));
SELECT t.chk('rate limit: otra clave es independiente', public.public_rate_limit('ip:y',3,60));
SELECT t.chk('rate limit: parámetros inválidos denegados', NOT public.public_rate_limit(NULL,3,60) AND NOT public.public_rate_limit('k',0,60));
RESET ROLE;
INSERT INTO public.clients(clinic_id,first_name,last_name,email) SELECT :'ca','Bot','N'||g,'bot'||g||'@x.com' FROM generate_series(1,45) g;
INSERT INTO public.appointments(clinic_id,client_id,professional_id,service_id,service_name,service_duration_minutes,service_price,starts_at,duration_minutes,buffer_minutes,status,source)
SELECT :'ca',c.id,:'pa2',:'s45','Fisioterapia general',45,0,:'t9'::timestamptz + (row_number() over ())*interval '1 hour' + interval '60 days',45,0,'pending','public'
FROM public.clients c WHERE c.clinic_id=:'ca' AND c.first_name='Bot';
SELECT t.as_service();
SELECT t.chk('tope de reservas públicas por hora de la clínica (busy)', (public.public_create_booking('clinica-publica',:'s45',:'pa1',:'t16'::timestamptz + interval '4 hour','Nuevo','Z','600321321','nuevo@mail.com')->>'code')='busy');
RESET ROLE;

-- ===== solicitud -> cliente =====
SELECT t.as_user(:U1);
INSERT INTO public.requests(user_id,first_name,last_name,email,phone,service,message,status) VALUES (:U1,'Rosa','Mena','rosa@mail.com','','Fisioterapia','hola','Pendiente') RETURNING id AS rq1 \gset
INSERT INTO public.requests(user_id,first_name,last_name,email,phone,service,message,status) VALUES (:U1,'Rosa','Mena','ROSA@mail.com','','Fisioterapia','otra','Pendiente') RETURNING id AS rq2 \gset
SELECT public.request_to_client(:'rq1') AS rc1 \gset
SELECT t.chk('request_to_client crea el cliente', :'rc1' IS NOT NULL AND (SELECT email FROM public.clients WHERE id=:'rc1')='rosa@mail.com');
SELECT t.chk('la solicitud queda enlazada al cliente', (SELECT client_id FROM public.requests WHERE id=:'rq1')=:'rc1'::uuid);
SELECT t.chk('segunda solicitud del mismo correo reutiliza el cliente', public.request_to_client(:'rq2')=:'rc1'::uuid);
SELECT t.chk('llamarla otra vez devuelve el mismo cliente', public.request_to_client(:'rq1')=:'rc1'::uuid);
SELECT t.as_user(:U2);
SELECT t.chk('otra clínica no puede convertir mi solicitud', t.err(format($$SELECT public.request_to_client(%L)$$,:'rq1')) LIKE '42501%' OR t.err(format($$SELECT public.request_to_client(%L)$$,:'rq1')) LIKE 'BZ%' OR t.err(format($$SELECT public.request_to_client(%L)$$,:'rq1')) LIKE '%No tienes%');
SELECT t.chk('otra clínica no ve mis solicitudes', (SELECT count(*) FROM public.requests WHERE id=:'rq1')=0);
RESET ROLE;

-- ===== estadísticas =====
SELECT t.as_user(:U1);
SELECT public.appointment_stats(:'ca',:'d0'::date,:'d0'::date+1,NULL) AS st \gset
SELECT t.chk('stats: total de citas del rango', (:'st'::jsonb->'totals'->>'all')::int = (SELECT count(*) FROM public.appointments WHERE clinic_id=:'ca' AND starts_at >= (:'d0'::date)::timestamp AT TIME ZONE 'Europe/Madrid' AND starts_at < (:'d0'::date+2)::timestamp AT TIME ZONE 'Europe/Madrid'), :'st'::jsonb->>'totals');
SELECT t.chk('stats: servicios más reservados', (:'st'::jsonb->'top_services'->0->>'name')='Fisioterapia general');
SELECT t.chk('stats: ocupación por profesional con minutos disponibles', (SELECT bool_and((x->>'available_minutes')::numeric >= 0) FROM jsonb_array_elements(:'st'::jsonb->'occupancy') x) AND jsonb_array_length(:'st'::jsonb->'occupancy')=2);
SELECT t.chk('stats: Ana tiene 9h de horario por día (2 días = 1080 min) menos 2h de vacaciones el día 2 = 960', (SELECT (x->>'available_minutes')::numeric FROM jsonb_array_elements(:'st'::jsonb->'occupancy') x WHERE x->>'name'='Ana Pérez')=1080-120, :'st'::jsonb->>'occupancy');
SELECT t.chk('stats: horas con más demanda', jsonb_array_length(:'st'::jsonb->'by_hour')>0);
SELECT t.chk('stats: rango inválido rechazado', t.err(format($$SELECT public.appointment_stats(%L,%L,%L,NULL)$$,:'ca',:'d0',(:'d0'::date-1)::text)) LIKE 'BZ001%');
SELECT t.chk('stats: rango de más de 366 días rechazado', t.err(format($$SELECT public.appointment_stats(%L,%L,%L,NULL)$$,:'ca',:'d0',(:'d0'::date+400)::text)) LIKE 'BZ001%');
SELECT t.chk('stats: filtro por profesional', jsonb_array_length(public.appointment_stats(:'ca',:'d0'::date,:'d0'::date+1,:'pa2')->'occupancy')=1);
SELECT t.chk('stats: profesional de otra clínica rechazado', t.err(format($$SELECT public.appointment_stats(%L,%L,%L,%L)$$,:'ca',:'d0',:'d0',:'pzb')) LIKE 'BZ001%');
SELECT t.as_user(:U2);
SELECT t.chk('stats: otra clínica no puede consultar', t.err(format($$SELECT public.appointment_stats(%L,%L,%L,NULL)$$,:'ca',:'d0',:'d0')) IS NOT NULL);
RESET ROLE;

-- ===== exportación y solicitudes de datos =====
SELECT t.as_user(:U1);
SELECT public.export_clinic_data(:'ca') AS ex \gset
SELECT t.chk('exportación incluye clientes, citas y solicitudes de la clínica', jsonb_array_length(:'ex'::jsonb->'clients')>=3 AND jsonb_array_length(:'ex'::jsonb->'appointments')>=3 AND jsonb_array_length(:'ex'::jsonb->'requests')=2);
SELECT t.chk('exportación no contiene datos de la otra clínica', position('Ajena' in :'ex')=0 AND position(:'cb' in :'ex')=0);
SELECT t.chk('exportación no incluye hashes de tokens', position('token_hash' in :'ex')=0);
SELECT t.as_user(:U2);
SELECT t.chk('otra clínica no puede exportar mis datos', t.err(format($$SELECT public.export_clinic_data(%L)$$,:'ca')) IS NOT NULL);
SELECT t.as_user(:U1);
SELECT t.chk('solicitar exportación', public.request_clinic_data_action(:'ca','export','Quiero mis datos') IS NOT NULL);
SELECT t.chk('segunda solicitud abierta del mismo tipo rechazada', t.err(format($$SELECT public.request_clinic_data_action(%L,'export',NULL)$$,:'ca')) LIKE 'BZ001%');
SELECT t.chk('solicitar eliminación', public.request_clinic_data_action(:'ca','erasure',NULL) IS NOT NULL);
SELECT t.chk('tipo inválido rechazado', t.err(format($$SELECT public.request_clinic_data_action(%L,'borrar-todo',NULL)$$,:'ca')) LIKE 'BZ001%');
SELECT t.chk('el admin ve sus solicitudes de datos', (SELECT count(*) FROM public.clinic_data_requests)=2);
SELECT t.chk('el admin no puede modificar el estado de una solicitud de datos', t.err($$UPDATE public.clinic_data_requests SET status='completed'$$) LIKE '42501%');
SELECT t.as_user(:U2);
SELECT t.chk('otra clínica no ve mis solicitudes de datos', (SELECT count(*) FROM public.clinic_data_requests)=0);
RESET ROLE;

-- ===== rol n8n =====
SELECT t.chk('rol bizflow_n8n existe sin login', (SELECT NOT rolcanlogin AND NOT rolbypassrls AND NOT rolsuper FROM pg_roles WHERE rolname='bizflow_n8n'));
SET ROLE bizflow_n8n;
SELECT t.chk('n8n puede ejecutar claim_email_outbox', t.err($$SELECT * FROM public.claim_email_outbox(1,NULL)$$) IS NULL);
SELECT t.chk('n8n no puede leer tablas', t.err($$SELECT * FROM public.clients$$) LIKE '42501%' AND t.err($$SELECT * FROM public.email_outbox$$) LIKE '42501%' AND t.err($$SELECT * FROM public.requests$$) LIKE '42501%');
SELECT t.chk('n8n no puede ejecutar funciones de reservas', t.err($$SELECT public.public_rate_limit('k',1,1)$$) LIKE '42501%');
RESET ROLE;

\o
SELECT count(*) FILTER (WHERE ok) AS pass, count(*) FILTER (WHERE NOT ok) AS fail FROM t.results;
SELECT n, name, left(detail,300) FROM t.results WHERE NOT ok ORDER BY n;
