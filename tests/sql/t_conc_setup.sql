-- Preparación de t_concurrency.sh (M-02): 30 citas confirmadas con recordatorio listo para enviarse
\i t_helpers.sql
\o
INSERT INTO auth.users(id,email) VALUES ('00000000-0000-4000-8000-000000000001','u1@a.com');
SELECT t.as_user('00000000-0000-4000-8000-000000000001') \g /dev/null
SELECT public.create_clinic('Concurrencia','clinica-conc') AS ca \gset
UPDATE public.clinic_settings SET send_client_emails=TRUE WHERE clinic_id=:'ca';
INSERT INTO public.professionals(clinic_id,first_name,last_name) SELECT :'ca','P'||g,'X' FROM generate_series(1,3) g;
SELECT id AS sv FROM public.services WHERE clinic_id=:'ca' ORDER BY name LIMIT 1 \gset
INSERT INTO public.professional_services(clinic_id,professional_id,service_id) SELECT :'ca',id,:'sv' FROM public.professionals WHERE clinic_id=:'ca';
INSERT INTO public.professional_working_hours(clinic_id,professional_id,weekday,start_minute,end_minute)
  SELECT :'ca',p.id,d,0,1440 FROM public.professionals p, generate_series(1,7) d WHERE p.clinic_id=:'ca';
INSERT INTO public.clients(clinic_id,first_name,last_name,email) SELECT :'ca','C',g::text,'c'||g||'@conc.example' FROM generate_series(1,30) g;
RESET ROLE;
SELECT private.platform_set_clinic_email(:'ca', TRUE, 1000, 10000, 'concurrencia') \g /dev/null
SELECT t.as_user('00000000-0000-4000-8000-000000000001') \g /dev/null
SELECT count(public.create_appointment(:'ca', c.id, p.id, :'sv',
         ((date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '5 days') AT TIME ZONE 'Europe/Madrid') + (c.last_name::int) * interval '2 hours',
         NULL, NULL, NULL, 'confirmed'))
FROM public.clients c
JOIN LATERAL (SELECT id FROM public.professionals WHERE clinic_id=:'ca' ORDER BY id OFFSET (c.last_name::int % 3) LIMIT 1) p ON TRUE
WHERE c.clinic_id=:'ca' \g /dev/null
RESET ROLE;
-- Se adelanta el momento de envío para poder reclamarlos ya
UPDATE public.email_outbox SET send_after = now() - interval '1 minute' WHERE kind='client_reminder' AND status='pending';
UPDATE public.email_outbox SET status='sent', payload='{}' WHERE kind <> 'client_reminder';
SELECT count(*) FROM public.email_outbox WHERE kind='client_reminder' AND status='pending';
