-- Pruebas de 07-09 contra PostgreSQL real (roles anon/authenticated/service_role simulados)
\set ON_ERROR_STOP on
SET client_min_messages = warning;
CREATE SCHEMA IF NOT EXISTS t;
DROP TABLE IF EXISTS t.results; CREATE TABLE t.results(n serial, name text, ok boolean, detail text);
GRANT USAGE ON SCHEMA t TO PUBLIC;
CREATE OR REPLACE FUNCTION t.chk(p_name text, p_ok boolean, p_detail text DEFAULT NULL) RETURNS void
LANGUAGE sql SECURITY DEFINER AS $$ INSERT INTO t.results(name, ok, detail) VALUES (p_name, coalesce(p_ok,false), p_detail) $$;
-- Ejecuta SQL y devuelve el SQLSTATE|mensaje si falla (NULL si va bien)
CREATE OR REPLACE FUNCTION t.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLSTATE || '|' || SQLERRM; END $$;
CREATE OR REPLACE FUNCTION t.as_user(u uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('request.jwt.claim.sub', u::text, false); EXECUTE 'RESET ROLE'; EXECUTE 'SET ROLE authenticated'; END $$;
CREATE OR REPLACE FUNCTION t.as_anon() RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('request.jwt.claim.sub', '', false); EXECUTE 'RESET ROLE'; EXECUTE 'SET ROLE anon'; END $$;
CREATE OR REPLACE FUNCTION t.as_service() RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('request.jwt.claim.sub', '', false); EXECUTE 'RESET ROLE'; EXECUTE 'SET ROLE service_role'; END $$;
GRANT USAGE ON SCHEMA t TO anon, authenticated, service_role;
GRANT SELECT ON t.results TO PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA t TO PUBLIC;

CREATE OR REPLACE FUNCTION t.cnt(p_sql text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE n bigint; BEGIN EXECUTE p_sql; GET DIAGNOSTICS n = ROW_COUNT; RETURN n; END $$;
GRANT EXECUTE ON FUNCTION t.cnt(text) TO PUBLIC;
\o /dev/null
-- Usuarios
INSERT INTO auth.users(id,email) VALUES
 ('00000000-0000-4000-8000-000000000001','u1@a.com'),('00000000-0000-4000-8000-000000000002','u2@b.com'),
 ('00000000-0000-4000-8000-000000000003','u3@a.com'),('00000000-0000-4000-8000-000000000004','u4@a.com'),
 ('00000000-0000-4000-8000-000000000005','u5@x.com');
\set U1 '''00000000-0000-4000-8000-000000000001'''
\set U2 '''00000000-0000-4000-8000-000000000002'''
\set U3 '''00000000-0000-4000-8000-000000000003'''
\set U4 '''00000000-0000-4000-8000-000000000004'''
\set U5 '''00000000-0000-4000-8000-000000000005'''

-- ========== create_clinic ==========
SELECT t.as_user(:U1);
SELECT public.create_clinic('Clínica Ápice', NULL) AS ca \gset
SELECT t.chk('create_clinic crea la clínica A', :'ca' IS NOT NULL);
SELECT t.chk('slug generado sin acentos', (SELECT slug FROM public.clinics WHERE id=:'ca') = 'clinica-apice', (SELECT slug FROM public.clinics WHERE id=:'ca'));
SELECT t.chk('catálogo inicial de 3 servicios', (SELECT count(*) FROM public.services WHERE clinic_id=:'ca') = 3);
SELECT t.chk('segunda clínica del mismo usuario rechazada', t.err($$SELECT public.create_clinic('Otra')$$) LIKE '23505%');
SELECT t.as_user(:U2);
SELECT public.create_clinic('Clínica B', 'clinica-b') AS cb \gset
SELECT t.chk('slug repetido rechazado', (SELECT t.err($$SELECT public.create_clinic('X','clinica-b')$$)) IS NOT NULL);
SELECT t.as_user(:U5);
SELECT t.chk('slug con formato inválido rechazado', t.err($$SELECT public.create_clinic('Zeta','Mal Slug!')$$) LIKE '22023%');
SELECT t.as_anon();
SELECT t.chk('anon no puede ejecutar create_clinic', t.err($$SELECT public.create_clinic('Anon')$$) LIKE '42501%');
SELECT t.chk('anon no puede leer clinics', t.err($$SELECT * FROM public.clinics$$) LIKE '42501%');
SELECT t.chk('anon no puede leer appointments', t.err($$SELECT * FROM public.appointments$$) LIKE '42501%');
SELECT t.chk('anon no puede leer requests', t.err($$SELECT * FROM public.requests$$) LIKE '42501%');
RESET ROLE;
-- miembros adicionales (alta manual, como se hará hasta que exista la invitación)
INSERT INTO public.clinic_members(clinic_id,user_id,role) VALUES (:'ca',:U3,'receptionist');

-- ========== RLS de clínicas ==========
SELECT t.as_user(:U1);
SELECT t.chk('U1 solo ve su clínica', (SELECT count(*) FROM public.clinics)=1 AND (SELECT id FROM public.clinics)=:'ca');
SELECT t.chk('U1 ve sus ajustes', (SELECT count(*) FROM public.clinic_settings)=1);
SELECT t.as_user(:U2);
SELECT t.chk('U2 solo ve su clínica', (SELECT count(*) FROM public.clinics)=1 AND (SELECT id FROM public.clinics)=:'cb');
SELECT t.chk('U2 no puede actualizar la clínica A (0 filas)', t.cnt(format('UPDATE public.clinics SET name=''hack'' WHERE id=%L', :'ca'))=0);
SELECT t.chk('U2 no puede insertar clínicas directamente', t.err($$INSERT INTO public.clinics(name,slug) VALUES ('x','xxx-slug')$$) LIKE '42501%');
SELECT t.chk('U2 no puede añadirse como miembro de A', t.err(format($$INSERT INTO public.clinic_members(clinic_id,user_id,role) VALUES (%L,%L,'admin')$$, :'ca', :U2)) LIKE '42501%');
SELECT t.as_user(:U5);
SELECT t.chk('U5 sin clínica no ve nada', (SELECT count(*) FROM public.clinics)=0 AND (SELECT count(*) FROM public.clinic_members)=0);
SELECT t.as_user(:U3);
SELECT t.chk('Recepcionista no puede editar ajustes', t.cnt(format('UPDATE public.clinic_settings SET slot_buffer_minutes=15 WHERE clinic_id=%L', :'ca'))=0);
SELECT t.as_user(:U1);
SELECT t.chk('Admin cambia el nombre', t.cnt(format('UPDATE public.clinics SET name=''Clínica Ápice SL'' WHERE id=%L', :'ca'))=1);
SELECT t.chk('clinic_id inmutable en clinics.id (no editable por grant)', t.err(format($$UPDATE public.clinics SET id=%L WHERE id=%L$$, gen_random_uuid(), :'ca')) LIKE '42501%');
SELECT t.chk('zona horaria inválida rechazada', t.err(format($$UPDATE public.clinics SET timezone='Mars/Base' WHERE id=%L$$, :'ca')) IS NOT NULL);
SELECT t.chk('buffer fuera de rango rechazado', t.err(format($$UPDATE public.clinic_settings SET slot_buffer_minutes=90 WHERE clinic_id=%L$$, :'ca')) IS NOT NULL);

-- ========== Profesionales, servicios y aislamiento ==========
SELECT t.as_user(:U1);
INSERT INTO public.professionals(clinic_id,first_name,last_name,email,specialty) VALUES (:'ca','Ana','Pérez','ana@a.com','Fisio') RETURNING id AS pa1 \gset
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','Luis','Gil') RETURNING id AS pa2 \gset
SELECT id AS s45 FROM public.services WHERE clinic_id=:'ca' AND name='Fisioterapia general' \gset
SELECT id AS s60 FROM public.services WHERE clinic_id=:'ca' AND name='Rehabilitación' \gset
SELECT id AS s30 FROM public.services WHERE clinic_id=:'ca' AND name='Masaje terapéutico' \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (:'ca',:'pa1',:'s45'),(:'ca',:'pa1',:'s60'),(:'ca',:'pa2',:'s45');
SELECT t.chk('servicio duplicado por nombre rechazado', t.err(format($$INSERT INTO public.services(clinic_id,name,duration_minutes,price) VALUES (%L,'fisioterapia GENERAL',30,1)$$, :'ca')) LIKE '23505%');
SELECT t.chk('duración no múltiplo de 5 rechazada', t.err(format($$INSERT INTO public.services(clinic_id,name,duration_minutes) VALUES (%L,'Raro',32)$$, :'ca')) LIKE '23514%');
SELECT t.chk('precio negativo rechazado', t.err(format($$INSERT INTO public.services(clinic_id,name,duration_minutes,price) VALUES (%L,'Neg',30,-1)$$, :'ca')) LIKE '23514%');
SELECT t.as_user(:U2);
INSERT INTO public.services(clinic_id,name,duration_minutes,price) VALUES (:'cb','Servicio de B',30,10) RETURNING id AS sb \gset
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'cb','Bea','Ruiz') RETURNING id AS pb1 \gset
SELECT t.chk('U2 no ve profesionales de A', (SELECT count(*) FROM public.professionals WHERE clinic_id=:'ca')=0);
SELECT t.chk('U2 no puede crear profesionales en A', t.err(format($$INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (%L,'X','Y')$$, :'ca')) LIKE '42501%');
SELECT t.chk('FK compuesta: profesional de B con servicio de A rechazado', t.err(format($$INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (%L,%L,%L)$$, :'cb', :'pb1', :'s45')) IS NOT NULL);
SELECT t.as_user(:U1);
SELECT t.chk('FK compuesta: servicio de B asignado a profesional de A rechazado', t.err(format($$INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (%L,%L,%L)$$, :'ca', :'pa1', :'sb')) IS NOT NULL);
SELECT t.chk('Cambiar clinic_id de un profesional rechazado', t.err(format($$UPDATE public.professionals SET clinic_id=%L WHERE id=%L$$, :'cb', :'pa1')) IS NOT NULL);
SELECT t.as_user(:U3);
SELECT t.chk('Recepcionista ve profesionales', (SELECT count(*) FROM public.professionals)=2);
SELECT t.chk('Recepcionista no crea profesionales', t.err(format($$INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (%L,'R','R')$$, :'ca')) LIKE '42501%');

-- ========== Horarios ==========
SELECT t.as_user(:U1);
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute)
SELECT :'ca', p, d, s, e FROM (VALUES (:'pa1'::uuid),(:'pa2'::uuid)) pr(p), generate_series(1,5) d, (VALUES (540,840),(960,1200)) h(s,e);
SELECT t.chk('intervalos solapados rechazados', t.err(format($$INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute) VALUES (%L,%L,1,800,900)$$, :'ca', :'pa1')) IS NOT NULL);
SELECT t.chk('intervalo con fin <= inicio rechazado', t.err(format($$INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute) VALUES (%L,%L,6,600,600)$$, :'ca', :'pa1')) IS NOT NULL);
RESET ROLE;
-- Lunes de la semana siguiente (fecha local de la clínica)
SELECT (date_trunc('week', now() AT TIME ZONE 'Europe/Madrid') + interval '14 days')::date AS mon \gset
SELECT t.as_user(:U1);
SELECT t.chk('disponibilidad: 32 franjas de 45 min para Ana el lunes',
  (SELECT count(*) FROM public.get_availability(:'ca',:'s45',:'pa1',:'mon',:'mon'))=32,
  (SELECT count(*)::text FROM public.get_availability(:'ca',:'s45',:'pa1',:'mon',:'mon')));
SELECT t.chk('no hay franjas en el descanso (14:00-16:00)',
  (SELECT count(*) FROM public.get_availability(:'ca',:'s45',:'pa1',:'mon',:'mon') g
   WHERE (g.slot_start AT TIME ZONE 'Europe/Madrid')::time >= '13:30' AND (g.slot_start AT TIME ZONE 'Europe/Madrid')::time < '16:00')=0);
SELECT t.chk('sin franjas en fin de semana',
  (SELECT count(*) FROM public.get_availability(:'ca',:'s45',NULL,:'mon'::date+5,:'mon'::date+6))=0);
SELECT t.chk('servicio que Ana no ofrece (30 min) sin franjas',
  (SELECT count(*) FROM public.get_availability(:'ca',:'s30',:'pa1',:'mon',:'mon'))=0);
SELECT t.chk('rango > 62 días rechazado', t.err(format($$SELECT * FROM public.get_availability(%L,%L,NULL,%L,%L::date+100)$$, :'ca', :'s45', :'mon', :'mon')) LIKE '22023%');

-- ========== Citas ==========
INSERT INTO public.clients(clinic_id,first_name,last_name,email,phone) VALUES (:'ca','Carla','Soto','carla@mail.com','+34 600 111 222') RETURNING id AS c1 \gset
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'ca','Dani','Mora','dani@mail.com') RETURNING id AS c2 \gset
SELECT t.chk('email de cliente duplicado rechazado (sin distinguir mayúsculas)', t.err(format($$INSERT INTO public.clients(clinic_id,first_name,email) VALUES (%L,'Otra','CARLA@mail.com')$$, :'ca')) LIKE '23505%');
SELECT ((:'mon'::date + time '10:00') AT TIME ZONE 'Europe/Madrid') AS t10 \gset
SELECT ((:'mon'::date + time '10:45') AT TIME ZONE 'Europe/Madrid') AS t1045 \gset
SELECT ((:'mon'::date + time '14:00') AT TIME ZONE 'Europe/Madrid') AS t14 \gset
SELECT ((:'mon'::date + time '13:30') AT TIME ZONE 'Europe/Madrid') AS t1330 \gset
SELECT ((:'mon'::date + time '08:45') AT TIME ZONE 'Europe/Madrid') AS t0845 \gset
SELECT ((:'mon'::date + time '10:10') AT TIME ZONE 'Europe/Madrid') AS t1010 \gset
SELECT public.create_appointment(:'ca',:'c1',:'pa1',:'s45',:'t10') AS ap1 \gset
SELECT t.chk('cita creada en estado pendiente con copia del servicio', (SELECT status='pending' AND service_name='Fisioterapia general' AND service_duration_minutes=45 AND duration_minutes=45 FROM public.appointments WHERE id=:'ap1'));
SELECT t.chk('cita genera historial "created"', (SELECT count(*) FROM public.appointment_history WHERE appointment_id=:'ap1' AND action='created')=1);
SELECT t.chk('solapamiento rechazado', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c2', :'pa1', :'s45', :'t10'::timestamptz + interval '30 minutes')) LIKE 'BZ001%');
SELECT t.chk('misma hora con otro profesional permitida', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c2', :'pa2', :'s45', :'t10')) IS NULL);
SELECT t.chk('el mismo cliente no puede tener dos citas a la misma hora', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c2', :'pa1', :'s60', :'t10')) IS NOT NULL);
SELECT t.chk('cita en descanso rechazada', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c1', :'pa1', :'s45', :'t14')) LIKE 'BZ001%');
SELECT t.chk('cita que invade el descanso rechazada', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c1', :'pa1', :'s45', :'t1330')) LIKE 'BZ001%');
SELECT t.chk('cita antes de abrir rechazada', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c1', :'pa1', :'s45', :'t0845')) LIKE 'BZ001%');
SELECT t.chk('inicio fuera de intervalos de 15 min rechazado', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c1', :'pa1', :'s45', :'t1010')) LIKE 'BZ001%');
SELECT t.chk('profesional que no ofrece el servicio rechazado', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c1', :'pa2', :'s60', :'t1045')) LIKE 'BZ001%');
SELECT t.chk('duración personalizada de 20 min aceptada y servicio sin cambios', (SELECT t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L,20)$$, :'ca', :'c1', :'pa1', :'s45', :'t1045')) IS NULL) AND (SELECT duration_minutes FROM public.services WHERE id=:'s45')=45);
SELECT t.chk('duración 33 rechazada', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L,33)$$, :'ca', :'c1', :'pa1', :'s45', :'t1045'::timestamptz + interval '1 hour')) LIKE 'BZ001%');
SELECT t.chk('INSERT directo en appointments bloqueado', t.err(format($$INSERT INTO public.appointments(clinic_id,client_id,professional_id,service_name,service_duration_minutes,starts_at,duration_minutes) VALUES (%L,%L,%L,'x',30,now(),30)$$, :'ca', :'c1', :'pa1')) LIKE '42501%');
SELECT t.chk('UPDATE directo en appointments bloqueado', t.err(format($$UPDATE public.appointments SET status='completed' WHERE id=%L$$, :'ap1')) LIKE '42501%');
SELECT t.chk('DELETE directo en appointments bloqueado', t.err(format($$DELETE FROM public.appointments WHERE id=%L$$, :'ap1')) LIKE '42501%');

-- Cancelación libera el horario
SELECT public.set_appointment_status(:'ap1','cancelled','Cliente avisa');
SELECT t.chk('cancelada conserva el registro con motivo', (SELECT status='cancelled' AND cancel_reason='Cliente avisa' AND cancelled_by='clinic' AND cancelled_at IS NOT NULL FROM public.appointments WHERE id=:'ap1'));
SELECT t.chk('el horario cancelado vuelve a estar libre', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c1', :'pa1', :'s45', :'t10')) IS NULL);
SELECT t.chk('reabrir una cita cuyo hueco se ocupó se rechaza', t.err(format($$SELECT public.set_appointment_status(%L,'confirmed')$$, :'ap1')) LIKE 'BZ001%');
SELECT t.chk('cancelación queda en el historial', (SELECT count(*) FROM public.appointment_history WHERE appointment_id=:'ap1' AND action='cancelled')=1);
SELECT t.chk('realizada no permitida antes de que empiece', t.err(format($$SELECT public.set_appointment_status((SELECT id FROM public.appointments WHERE client_id=%L AND status='pending' LIMIT 1),'completed')$$, :'c2')) LIKE 'BZ002%');
SELECT t.chk('estado inválido rechazado', t.err(format($$SELECT public.set_appointment_status(%L,'borrada')$$, :'ap1')) LIKE 'BZ002%');

-- Modificar / conflicto / reasignar
SELECT id AS apx FROM public.appointments WHERE client_id=:'c1' AND professional_id=:'pa1' AND status='pending' AND starts_at=:'t10' \gset
SELECT t.chk('modificación conflictiva rechazada y sin cambios', t.err(format($$SELECT public.update_appointment(%L,%L,%L,%L,%L,45,NULL)$$, :'apx', :'c2', :'pa1', :'s45', :'t1045'::timestamptz - interval '15 minutes')) LIKE 'BZ001%' AND (SELECT starts_at FROM public.appointments WHERE id=:'apx')=:'t10');
SELECT public.update_appointment(:'apx',:'c2',:'pa1',:'s45', ((:'mon'::date + time '11:30') AT TIME ZONE 'Europe/Madrid'), 45, 'Nota admin');
SELECT t.chk('modificación válida cambia la hora y registra historial', (SELECT starts_at=((:'mon'::date + time '11:30') AT TIME ZONE 'Europe/Madrid') AND notes='Nota admin' FROM public.appointments WHERE id=:'apx') AND (SELECT count(*) FROM public.appointment_history WHERE appointment_id=:'apx' AND action='updated')=1);
SELECT public.set_appointment_status(:'apx','confirmed');
SELECT t.chk('confirmada tiene confirmed_at', (SELECT confirmed_at IS NOT NULL FROM public.appointments WHERE id=:'apx'));
SELECT coalesce(t.err(format($$SELECT public.reassign_appointment(%L,%L)$$, :'apx', :'pa2')),'OK') AS e1 \gset
SELECT t.chk('reasignación a profesional que ofrece el servicio y está libre', :'e1' = 'OK' AND (SELECT professional_id=:'pa2' FROM public.appointments WHERE id=:'apx'), :'e1');
SELECT t.chk('reasignación genera historial "reassigned"', (SELECT count(*) FROM public.appointment_history WHERE appointment_id=:'apx' AND action='reassigned')=1);
SELECT t.chk('reasignar de vuelta al profesional original (libre de nuevo)', t.err(format($$SELECT public.reassign_appointment(%L,%L)$$, :'apx', :'pa1')) IS NULL);
SELECT t.chk('reasignar a profesional de otra clínica falla', t.err(format($$SELECT public.reassign_appointment(%L,%L)$$, :'apx', :'pb1')) IS NOT NULL);
SELECT t.chk('find_available_professionals incluye a quien está libre', EXISTS (SELECT 1 FROM public.find_available_professionals(:'ca',:'s45', ((:'mon'::date + time '17:00') AT TIME ZONE 'Europe/Madrid'), 45, NULL) WHERE professional_id=:'pa2'));

-- ========== Ausencias ==========
SELECT ((:'mon'::date + 1 + time '09:00') AT TIME ZONE 'Europe/Madrid') AS tue9 \gset
SELECT public.create_appointment(:'ca',:'c1',:'pa1',:'s45',:'tue9') AS aptue \gset
INSERT INTO public.time_off(clinic_id,professional_id,kind,starts_at,ends_at,note) VALUES (:'ca',:'pa1','vacation', :'tue9'::timestamptz - interval '1 hour', :'tue9'::timestamptz + interval '8 hours','Vacaciones');
SELECT t.chk('ausencia: appointments_outside_schedule lista la cita afectada', EXISTS (SELECT 1 FROM public.appointments_outside_schedule(:'ca',:'pa1') WHERE id=:'aptue'));
SELECT t.chk('ausencia: no se puede reservar durante la ausencia', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c2', :'pa1', :'s45', :'tue9'::timestamptz + interval '1 hour')) LIKE 'BZ001%');
SELECT t.chk('ausencia: desaparecen sus franjas de la disponibilidad', (SELECT count(*) FROM public.get_availability(:'ca',:'s45',:'pa1',:'mon'::date+1,:'mon'::date+1) g WHERE g.slot_start < :'tue9'::timestamptz + interval '8 hours')=0);
SELECT t.chk('ausencia con fin <= inicio rechazada', t.err(format($$INSERT INTO public.time_off(clinic_id,professional_id,kind,starts_at,ends_at) VALUES (%L,%L,'sick_leave',now(),now())$$, :'ca', :'pa1')) IS NOT NULL);
SELECT t.chk('ausencia con profesional de otra clínica rechazada', t.err(format($$INSERT INTO public.time_off(clinic_id,professional_id,kind,starts_at,ends_at) VALUES (%L,%L,'sick_leave',now(),now()+interval '1 day')$$, :'ca', :'pb1')) IS NOT NULL);
SELECT ((:'mon'::date + 2 + time '00:00') AT TIME ZONE 'Europe/Madrid') AS wed0 \gset
INSERT INTO public.time_off(clinic_id,professional_id,kind,starts_at,ends_at,note) VALUES (:'ca',NULL,'holiday', :'wed0', :'wed0'::timestamptz + interval '1 day','Festivo local');
SELECT t.chk('cierre general: nadie tiene franjas ese día', (SELECT count(*) FROM public.get_availability(:'ca',:'s45',NULL,:'mon'::date+2,:'mon'::date+2))=0);

-- ========== Margen entre citas ==========
UPDATE public.clinic_settings SET slot_buffer_minutes=10 WHERE clinic_id=:'ca';
SELECT ((:'mon'::date + 3 + time '09:00') AT TIME ZONE 'Europe/Madrid') AS thu9 \gset
SELECT public.create_appointment(:'ca',:'c1',:'pa1',:'s45',:'thu9') AS apb \gset
SELECT t.chk('buffer: blocked_until = fin + 10 min y la duración real no cambia', (SELECT blocked_until=ends_at + interval '10 minutes' AND duration_minutes=45 FROM public.appointments WHERE id=:'apb'));
SELECT t.chk('buffer: la franja inmediata (09:45) queda bloqueada', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c2', :'pa1', :'s45', :'thu9'::timestamptz + interval '45 minutes')) LIKE 'BZ001%');
SELECT t.chk('buffer: 10:00 queda libre', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c2', :'pa1', :'s45', :'thu9'::timestamptz + interval '60 minutes')) IS NULL);
SELECT t.chk('buffer: la disponibilidad no ofrece 09:45', NOT EXISTS (SELECT 1 FROM public.get_availability(:'ca',:'s45',:'pa1',:'mon'::date+3,:'mon'::date+3) WHERE slot_start=:'thu9'::timestamptz + interval '45 minutes'));

-- ========== Permisos por rol y entre clínicas ==========
SELECT t.as_user(:U3);
SELECT t.chk('Recepcionista puede crear cita', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c1', :'pa2', :'s45', :'thu9'::timestamptz + interval '4 hours')) IS NULL);
SELECT t.chk('Recepcionista ve las citas de la clínica', (SELECT count(*) FROM public.appointments) >= 4);
SELECT t.as_user(:U2);
SELECT t.chk('U2 no ve citas ni clientes de A', (SELECT count(*) FROM public.appointments)=0 AND (SELECT count(*) FROM public.clients)=0 AND (SELECT count(*) FROM public.appointment_history)=0);
SELECT t.chk('U2 no puede crear cita en la clínica A', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c1', :'pa1', :'s45', :'thu9'::timestamptz + interval '5 hours')) LIKE '42501%');
SELECT t.chk('U2 no puede consultar la disponibilidad de A', t.err(format($$SELECT * FROM public.get_availability(%L,%L,NULL,%L,%L)$$, :'ca', :'s45', :'mon', :'mon')) LIKE '42501%');
SELECT t.chk('U2 no puede cambiar el estado de una cita de A', t.err(format($$SELECT public.set_appointment_status(%L,'cancelled')$$, :'apx')) LIKE '42501%');
SELECT t.chk('U2 no puede reasignar una cita de A', t.err(format($$SELECT public.reassign_appointment(%L,%L)$$, :'apx', :'pb1')) LIKE '42501%');
SELECT t.chk('U2 no puede usar un cliente de A en su clínica', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'cb', :'c1', :'pb1', :'sb', :'thu9')) IS NOT NULL);
SELECT t.chk('U2 no puede buscar clientes de A', (SELECT count(*) FROM public.search_clients(:'ca','carla'))=0);

-- Profesional con acceso limitado
RESET ROLE;
INSERT INTO public.clinic_members(clinic_id,user_id,role,professional_id) VALUES (:'ca',:U4,'professional',:'pa2');
SELECT t.as_user(:U4);
SELECT t.chk('Profesional solo ve sus citas', (SELECT count(*) FROM public.appointments WHERE professional_id<>:'pa2')=0 AND (SELECT count(*) FROM public.appointments)>=1);
SELECT t.chk('Profesional solo ve a sus clientes', (SELECT count(*) FROM public.clients)>=1 AND NOT EXISTS (SELECT 1 FROM public.clients c WHERE NOT EXISTS (SELECT 1 FROM public.appointments a WHERE a.client_id=c.id AND a.professional_id=:'pa2')));
SELECT t.chk('Profesional no puede crear citas', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L)$$, :'ca', :'c1', :'pa2', :'s45', :'thu9'::timestamptz + interval '6 hours')) LIKE '42501%');
SELECT t.chk('Profesional no puede crear clientes', t.err(format($$INSERT INTO public.clients(clinic_id,first_name) VALUES (%L,'Z')$$, :'ca')) LIKE '42501%');
SELECT t.chk('Profesional no ve solicitudes', (SELECT count(*) FROM public.requests)=0);
SELECT t.chk('Profesional no puede ver al otro profesional', (SELECT count(*) FROM public.professionals)=1);

-- ========== Solicitudes existentes (RLS por clínica) ==========
SELECT t.as_user(:U1);
INSERT INTO public.requests(user_id,first_name,last_name,email,phone,service,message,status) VALUES (:U1,'Pepe','Gil','pepe@x.com','','Fisioterapia','Dolor de espalda','Pendiente') RETURNING id AS rq1 \gset
SELECT t.chk('solicitud nueva recibe clinic_id de la clínica del usuario', (SELECT clinic_id=:'ca' FROM public.requests WHERE id=:'rq1'));
SELECT t.as_user(:U3);
SELECT t.chk('Recepcionista ve las solicitudes de su clínica', (SELECT count(*) FROM public.requests WHERE id=:'rq1')=1);
SELECT t.chk('Recepcionista actualiza el estado', t.cnt(format('UPDATE public.requests SET status=''Contactado'' WHERE id=%L', :'rq1'))=1);
SELECT t.as_user(:U2);
SELECT t.chk('U2 no ve solicitudes de A', (SELECT count(*) FROM public.requests)=0);
SELECT t.chk('U2 no puede actualizar solicitudes de A', t.cnt(format('UPDATE public.requests SET status=''Cerrado'' WHERE id=%L', :'rq1'))=0);
SELECT t.chk('U2 no puede insertar una solicitud en la clínica A', t.err(format($$INSERT INTO public.requests(user_id,clinic_id,first_name,last_name,email,phone,service,message,status) VALUES (%L,%L,'a','b','c@d.com','','x','','Pendiente')$$, :U2, :'ca')) LIKE '42501%');
SELECT t.chk('U2 no puede suplantar user_id al insertar', t.err(format($$INSERT INTO public.requests(user_id,first_name,last_name,email,phone,service,message,status) VALUES (%L,'a','b','c@d.com','','x','','Pendiente')$$, :U1)) LIKE '42501%');
SELECT t.as_user(:U1);
SELECT t.chk('Admin no puede mover una solicitud a otra clínica', t.err(format($$UPDATE public.requests SET clinic_id=%L WHERE id=%L$$, :'cb', :'rq1')) IS NOT NULL);
SELECT coalesce(t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,%L,NULL,NULL,%L)$$, :'ca', :'c2', :'pa1', :'s45', :'thu9'::timestamptz + interval '7 hours', :'rq1')),'OK') AS e2 \gset
SELECT t.chk('create_appointment desde solicitud vincula cliente', :'e2' = 'OK' AND (SELECT client_id=:'c2' FROM public.requests WHERE id=:'rq1'), :'e2');
SELECT t.chk('cita desde solicitud tiene source=request', EXISTS (SELECT 1 FROM public.appointments WHERE request_id=:'rq1' AND source='request'));
-- análisis
INSERT INTO public.request_analyses(request_id,user_id,summary,priority,category,reason,suggested_reply) VALUES (:'rq1',:U1,'s','Alta','c','r','x');
SELECT t.as_user(:U3);
SELECT t.chk('Recepcionista ve el análisis de la clínica', (SELECT count(*) FROM public.request_analyses)=1);
SELECT t.as_user(:U2);
SELECT t.chk('U2 no ve análisis de A', (SELECT count(*) FROM public.request_analyses)=0);
SELECT t.chk('U2 no puede insertar análisis sobre una solicitud de A', t.err(format($$INSERT INTO public.request_analyses(request_id,user_id,summary,priority,category,reason,suggested_reply) VALUES (%L,%L,'s','Alta','c','r','x')$$, :'rq1', :U2)) IS NOT NULL);

-- ========== Ocupa el rol service_role / anon ==========
SELECT t.as_anon();
SELECT t.chk('anon no puede ejecutar get_availability', t.err(format($$SELECT * FROM public.get_availability(%L,%L,NULL,%L,%L)$$, :'ca', :'s45', :'mon', :'mon')) LIKE '42501%');
SELECT t.chk('anon no puede ejecutar create_appointment', t.err(format($$SELECT public.create_appointment(%L,%L,%L,%L,now())$$, :'ca', :'c1', :'pa1', :'s45')) LIKE '42501%');
SELECT t.chk('anon no puede llamar a las funciones privadas', t.err($$SELECT private.is_member(gen_random_uuid())$$) LIKE '42501%');
RESET ROLE;

\o
SELECT count(*) FILTER (WHERE ok) AS pass, count(*) FILTER (WHERE NOT ok) AS fail FROM t.results;
SELECT n, name, detail FROM t.results WHERE NOT ok ORDER BY n;
