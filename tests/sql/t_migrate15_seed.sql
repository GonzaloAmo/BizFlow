-- Datos «antiguos» creados con las migraciones 01–14 (antes de la 15) para t_migrate15.sh
\i t_helpers.sql
\o
INSERT INTO auth.users(id,email) VALUES ('00000000-0000-4000-8000-000000000001','u1@a.com'), ('00000000-0000-4000-8000-000000000002','u2@b.com');
SELECT t.as_user('00000000-0000-4000-8000-000000000001') \g /dev/null
SELECT public.create_clinic('Antigua A','antigua-a') AS ca \gset
UPDATE public.clinic_settings SET send_client_emails=TRUE WHERE clinic_id=:'ca';
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','P','A');
SELECT id AS pa FROM public.professionals WHERE clinic_id=:'ca' \gset
SELECT id AS sv FROM public.services WHERE clinic_id=:'ca' ORDER BY name LIMIT 1 \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) VALUES (:'ca',:'pa',:'sv');
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute)
  SELECT :'ca',:'pa',d,0,1440 FROM generate_series(1,7) d;
RESET ROLE;
SELECT private.platform_set_clinic_email(:'ca', TRUE, 1000, 10000, 'migracion') \g /dev/null
SELECT t.as_user('00000000-0000-4000-8000-000000000001') \g /dev/null
INSERT INTO public.clients(clinic_id,first_name,last_name,email,notes) VALUES (:'ca','Old','Uno','old1@a.example','nota antigua');
INSERT INTO public.clients(clinic_id,first_name,last_name,phone) VALUES (:'ca','Old','Dos','600000001');
SELECT public.create_appointment(:'ca', (SELECT id FROM public.clients WHERE last_name='Uno'), :'pa', :'sv',
       ((date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '5 days 10 hours') AT TIME ZONE 'Europe/Madrid'),
       NULL, 'nota cita', NULL, 'confirmed') \g /dev/null
SELECT public.create_appointment(:'ca', (SELECT id FROM public.clients WHERE last_name='Dos'), :'pa', :'sv',
       ((date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '6 days 10 hours') AT TIME ZONE 'Europe/Madrid'),
       NULL, NULL, NULL, 'pending') \g /dev/null
RESET ROLE;
SELECT t.as_user('00000000-0000-4000-8000-000000000002') \g /dev/null
SELECT public.create_clinic('Antigua B','antigua-b') \g /dev/null
INSERT INTO public.clients(clinic_id,first_name,last_name,email) SELECT id,'Bea','B','bea@b.example' FROM public.clinics WHERE slug='antigua-b';
RESET ROLE;
