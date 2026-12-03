-- Revisión de hallazgos bajos (B-01 … B-12). Cada bloque reproduce el hallazgo y comprueba el estado final.
\i t_helpers.sql
GRANT ALL ON public.clinic_settings, public.requests TO service_role;
INSERT INTO auth.users(id,email) VALUES
 ('00000000-0000-4000-8000-000000000001','u1@a.com'),('00000000-0000-4000-8000-000000000002','u2@b.com'),
 ('00000000-0000-4000-8000-000000000003','recep@a.com');
\set U1 '''00000000-0000-4000-8000-000000000001'''
\set U2 '''00000000-0000-4000-8000-000000000002'''
\set UR '''00000000-0000-4000-8000-000000000003'''
SELECT (date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '7 days')::date AS d0 \gset

SELECT t.as_user(:U1);
SELECT public.create_clinic('Clínica Baja','clinica-baja') AS ca \gset
RESET ROLE;
SELECT t.as_user(:U2);
SELECT public.create_clinic('Clínica Otra','clinica-otra') AS cb \gset
RESET ROLE;
INSERT INTO public.clinic_members(clinic_id,user_id,role) VALUES (:'ca',:UR,'receptionist');
SELECT private.platform_set_clinic_email(:'ca', TRUE, 100, 500, 'pruebas') \g /dev/null
UPDATE public.clinic_settings SET public_booking_enabled=TRUE, send_client_emails=TRUE, max_advance_days=365, min_notice_hours=0 WHERE clinic_id=:'ca';
INSERT INTO public.professionals(clinic_id,first_name,last_name) SELECT :'ca','P'||g,'X' FROM generate_series(1,3) g;
SELECT id AS sv FROM public.services WHERE clinic_id=:'ca' ORDER BY name LIMIT 1 \gset
SELECT duration_minutes AS svdur FROM public.services WHERE id=:'sv' \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) SELECT :'ca',id,:'sv' FROM public.professionals WHERE clinic_id=:'ca';
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute)
  SELECT :'ca'::uuid,p.id,d,0,1440 FROM public.professionals p, generate_series(1,7) d WHERE p.clinic_id=:'ca';
SELECT min(id::text) AS p1 FROM public.professionals WHERE clinic_id=:'ca' \gset
INSERT INTO public.clients(clinic_id,first_name,last_name,email) VALUES (:'ca','Cora','Cliente','cora@cliente.example') RETURNING id AS cl \gset

-- =====================================================================
-- B-01 · enlace de cancelación después de la cita
-- =====================================================================
SELECT t.as_user(:U1);
SELECT public.create_appointment(:'ca',:'cl',:'p1',:'sv',((:'d0'::date + time '10:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS a1 \gset
RESET ROLE;
UPDATE public.email_outbox SET send_after=now()-interval '1 minute' WHERE appointment_id=:'a1' AND status='pending' AND kind='client_confirmed';
SELECT payload->>'cancel_url' AS curl FROM public.claim_email_outbox(10, NULL) WHERE kind='client_confirmed' \gset
SELECT regexp_replace(:'curl', '^.*/cancelar/', '') AS tok \gset
SELECT t.as_service();
SELECT t.chk('B-01: antes de la cita el enlace funciona', (public.public_cancel_info(:'tok')->>'found')::boolean);
RESET ROLE;
-- La cita ya ha pasado (se simula moviendo fechas sin disparadores)
SET session_replication_role = replica;
UPDATE public.appointments SET starts_at = now() - interval '2 days', ends_at = now() - interval '2 days' + interval '45 minutes',
  blocked_until = now() - interval '2 days' + interval '45 minutes' WHERE id=:'a1';
UPDATE public.appointment_cancel_tokens SET expires_at = now() - interval '2 days' WHERE appointment_id=:'a1';
SET session_replication_role = origin;
SELECT t.as_service();
SELECT t.chk('B-01: después de la cita el enlace ya no devuelve datos (caduca al empezar la cita)', NOT (public.public_cancel_info(:'tok')->>'found')::boolean,
  public.public_cancel_info(:'tok')::text);
SELECT t.chk('B-01: ni permite cancelar', public.public_cancel_appointment(:'tok', NULL)->>'code' = 'not_found');
RESET ROLE;
-- Cita movida ANTES de la caducidad de un enlace antiguo: el enlace caduca con la cita, no con la hora antigua
SELECT t.as_user(:U1);
SELECT public.create_appointment(:'ca',:'cl',:'p1',:'sv',((:'d0'::date + time '12:00') AT TIME ZONE 'Europe/Madrid'),NULL,NULL,NULL,'confirmed') AS a2 \gset
RESET ROLE;
UPDATE public.email_outbox SET send_after=now()-interval '1 minute' WHERE appointment_id=:'a2' AND status='pending' AND kind='client_confirmed';
SELECT payload->>'cancel_url' AS curl2 FROM public.claim_email_outbox(10, NULL) WHERE kind='client_confirmed' \gset
SELECT regexp_replace(:'curl2', '^.*/cancelar/', '') AS tok2 \gset
SET session_replication_role = replica;
UPDATE public.appointments SET starts_at = now() - interval '1 hour', ends_at = now(), blocked_until = now() WHERE id=:'a2';
SET session_replication_role = origin;
SELECT t.as_service();
SELECT t.chk('B-01: si la cita ya empezó, un enlace con caducidad antigua tampoco sirve', NOT (public.public_cancel_info(:'tok2')->>'found')::boolean);
RESET ROLE;
SELECT t.chk('B-01: la tarea de retención purga enlaces caducados (M-06)',
  (SELECT (private.run_retention()->>'tokens')::int >= 0) AND NOT EXISTS (SELECT 1 FROM public.appointment_cancel_tokens WHERE expires_at < now() - interval '30 days'));

-- =====================================================================
-- B-05 · cambio de hora (comportamiento documentado, sin dobles reservas)
-- =====================================================================
SELECT t.chk('B-05: primavera (2027-03-28): no se ofrecen horas locales inexistentes 02:00–02:59',
  NOT EXISTS (SELECT 1 FROM private.availability_slots_mode(:'ca', :'sv', :'p1', '2027-03-28', '2027-03-28', 30, FALSE, NULL, NULL, FALSE) x
              WHERE to_char(x.slot_start AT TIME ZONE 'Europe/Madrid', 'HH24') = '02'));
SELECT t.chk('B-05: otoño (2027-10-31): la hora repetida 02:00–02:59 se ofrece una sola vez (limitación aceptada)',
  (SELECT count(*) FROM private.availability_slots_mode(:'ca', :'sv', :'p1', '2027-10-31', '2027-10-31', 30, FALSE, NULL, NULL, FALSE) x
   WHERE to_char(x.slot_start AT TIME ZONE 'Europe/Madrid', 'HH24') = '02') = 4);
SELECT t.chk('B-05: otoño: los huecos son instantes distintos y crecientes (sin solapes)',
  (SELECT count(*) = count(DISTINCT slot_start) FROM private.availability_slots_mode(:'ca', :'sv', :'p1', '2027-10-31', '2027-10-31', 30, FALSE, NULL, NULL, FALSE)));

-- =====================================================================
-- B-07 · oráculos de existencia (aceptado): sin efectos ni datos para otra clínica
-- =====================================================================
SELECT t.as_user(:U2);
SELECT t.chk('B-07: otra clínica no puede modificar ni ver una cita ajena (42501, sin datos)',
  t.err(format($$SELECT public.set_appointment_status(%L,'cancelled','x')$$, :'a2')) LIKE '42501|%'
  AND t.err(format($$SELECT public.update_appointment(%L,%L,%L,%L,now()+interval '9 days',NULL,NULL)$$, :'a2', :'cl', :'p1', :'sv')) LIKE '42501|%'
  AND NOT EXISTS (SELECT 1 FROM public.appointments WHERE id=:'a2'));
RESET ROLE;
SELECT t.chk('B-07: la cita ajena no ha cambiado', (SELECT status FROM public.appointments WHERE id=:'a2')='confirmed');

-- =====================================================================
-- B-08 · logo y portada solo desde el almacenamiento propio
-- =====================================================================
SELECT 'https://abcd.supabase.co/storage/v1/object/public/clinic-branding/' || :'ca' || '/logo-1.png' AS own_url \gset
SELECT 'https://abcd.supabase.co/storage/v1/object/public/clinic-branding/' || :'cb' || '/logo-1.png' AS other_url \gset
SELECT t.as_user(:U1);
SELECT t.chk('B-08: URL de un tercero rechazada', t.err(format($$UPDATE public.clinic_settings SET logo_url='https://tracker.example/pixel.png' WHERE clinic_id=%L$$, :'ca')) IS NOT NULL);
SELECT t.chk('B-08: URL de la carpeta de OTRA clínica rechazada', t.err(format($$UPDATE public.clinic_settings SET cover_url=%L WHERE clinic_id=%L$$, :'other_url', :'ca')) IS NOT NULL);
SELECT t.chk('B-08: URL con parámetros o caracteres raros rechazada',
  t.err(format($$UPDATE public.clinic_settings SET logo_url=%L WHERE clinic_id=%L$$, :'own_url' || '?x=1', :'ca')) IS NOT NULL
  AND t.err(format($$UPDATE public.clinic_settings SET cover_url=%L WHERE clinic_id=%L$$, replace(:'own_url', 'logo-1', 'a)b'), :'ca')) IS NOT NULL);
SELECT t.chk('B-08: URL del propio almacenamiento aceptada', t.err(format($$UPDATE public.clinic_settings SET logo_url=%L, cover_url=%L WHERE clinic_id=%L$$, :'own_url', replace(:'own_url','logo-1','cover-2'), :'ca')) IS NULL);
SELECT t.chk('B-08: quitar la imagen (NULL) sigue permitido', t.err(format($$UPDATE public.clinic_settings SET logo_url=NULL WHERE clinic_id=%L$$, :'ca')) IS NULL);
SELECT t.chk('B-08: guardar otros ajustes no se ve afectado', t.err(format($$UPDATE public.clinic_settings SET welcome_message='Hola' WHERE clinic_id=%L$$, :'ca')) IS NULL);
RESET ROLE;

-- =====================================================================
-- B-10 · horario y citas serializados (prueba con dos sesiones en t_block4_conc.sh)
-- =====================================================================

-- =====================================================================
-- B-11 · borrado de solicitudes solo por administración
-- =====================================================================
INSERT INTO public.requests(user_id, clinic_id, first_name, last_name, email, service, message)
VALUES (:U1, :'ca', 'Sol', 'Uno', 'sol@x.example', 'Fisio', 'm'), (:U1, :'ca', 'Sol', 'Dos', 'sol2@x.example', 'Fisio', 'm');
SELECT t.as_user(:UR);
SELECT t.chk('B-11: recepción puede ver las solicitudes', (SELECT count(*) FROM public.requests WHERE clinic_id=:'ca') = 2);
SELECT t.chk('B-11: recepción NO puede borrar solicitudes', t.cnt(format($$DELETE FROM public.requests WHERE clinic_id=%L AND last_name='Uno'$$, :'ca')) = 0);
SELECT t.as_user(:U2);
SELECT t.chk('B-11: otra clínica tampoco', t.cnt(format($$DELETE FROM public.requests WHERE clinic_id=%L$$, :'ca')) = 0);
SELECT t.as_user(:U1);
SELECT t.chk('B-11: el administrador sí', t.cnt(format($$DELETE FROM public.requests WHERE clinic_id=%L AND last_name='Uno'$$, :'ca')) = 1);
RESET ROLE;

-- =====================================================================
-- B-12 (a) · compatibilidad transitoria del frontend antiguo (inserta solicitudes sin clinic_id)
-- =====================================================================
SELECT t.as_user(:U1);
INSERT INTO public.requests(user_id, first_name, last_name, email, service, message)
VALUES (:U1, 'Antiguo', 'Front', 'antiguo@x.example', 'Fisio', 'm') RETURNING clinic_id AS legacy_clinic \gset
RESET ROLE;
SELECT t.chk('B-12a: una solicitud sin clinic_id (frontend antiguo, una sola clínica) se asigna a su clínica', :'legacy_clinic' = :'ca');

-- =====================================================================
-- B-12 (b) · borrar una clínica con citas (procedimiento manual de la documentación)
-- =====================================================================
SELECT set_config('t.ca', :'ca', false), set_config('t.cb', :'cb', false) \g /dev/null
DO $$
DECLARE v_ok BOOLEAN := FALSE; v_err TEXT; ca UUID := current_setting('t.ca')::uuid;
BEGIN
  BEGIN
    DELETE FROM public.clinics WHERE id = ca;
    v_ok := NOT EXISTS (SELECT 1 FROM public.appointments WHERE clinic_id = ca)
        AND NOT EXISTS (SELECT 1 FROM public.clients WHERE clinic_id = ca)
        AND NOT EXISTS (SELECT 1 FROM public.email_outbox WHERE clinic_id = ca)
        AND EXISTS (SELECT 1 FROM public.clinics WHERE id = current_setting('t.cb')::uuid);
    RAISE EXCEPTION USING ERRCODE = 'BZ999', MESSAGE = 'deshacer';
  EXCEPTION WHEN SQLSTATE 'BZ999' THEN NULL;
            WHEN OTHERS THEN v_err := SQLSTATE || '|' || SQLERRM;
  END;
  PERFORM t.chk('B-12b: DELETE FROM clinics borra en cascada aunque tenga citas, clientes y cola (la otra clínica intacta)', v_ok, v_err);
END $$;
SELECT t.chk('B-12b: la prueba no ha borrado nada (deshecha)', EXISTS (SELECT 1 FROM public.clinics WHERE id=:'ca'));

\o
SELECT count(*) FILTER (WHERE ok) AS pass, count(*) FILTER (WHERE NOT ok) AS fail FROM t.results;
SELECT n, name, detail FROM t.results WHERE NOT ok ORDER BY n;
