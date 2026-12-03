\i t_helpers.sql
INSERT INTO auth.users(id,email) VALUES ('00000000-0000-4000-8000-000000000001','u1@a.com'),('00000000-0000-4000-8000-000000000002','u2@b.com');
\set U1 '''00000000-0000-4000-8000-000000000001'''
\set U2 '''00000000-0000-4000-8000-000000000002'''
SELECT t.as_user(:U1); SELECT public.create_clinic('H A','h-a') AS ca \gset
INSERT INTO public.professionals(clinic_id,first_name,last_name) VALUES (:'ca','P','Uno') RETURNING id AS p1 \gset
SELECT t.as_user(:U2); SELECT public.create_clinic('H B','h-b') AS cb \gset
SELECT t.as_user(:U1);
SELECT public.replace_working_hours(:'ca',:'p1','[{"weekday":1,"start_minute":540,"end_minute":840},{"weekday":1,"start_minute":960,"end_minute":1200}]'::jsonb);
SELECT t.chk('horario guardado (2 intervalos el lunes)', (SELECT count(*) FROM public.professional_working_hours WHERE professional_id=:'p1')=2);
SELECT public.replace_working_hours(:'ca',:'p1','[{"weekday":2,"start_minute":600,"end_minute":660}]'::jsonb);
SELECT t.chk('reemplaza todo el horario anterior', (SELECT count(*) FROM public.professional_working_hours WHERE professional_id=:'p1')=1);
SELECT t.chk('solapados rechazados y no cambian nada', t.err(format($$SELECT public.replace_working_hours(%L,%L,'[{"weekday":3,"start_minute":540,"end_minute":720},{"weekday":3,"start_minute":660,"end_minute":780}]'::jsonb)$$,:'ca',:'p1')) LIKE 'BZ001%' AND (SELECT count(*) FROM public.professional_working_hours WHERE professional_id=:'p1')=1);
SELECT t.chk('minutos no múltiplos de 15 rechazados', t.err(format($$SELECT public.replace_working_hours(%L,%L,'[{"weekday":3,"start_minute":545,"end_minute":720}]'::jsonb)$$,:'ca',:'p1')) LIKE 'BZ001%');
SELECT t.chk('fin antes del inicio rechazado', t.err(format($$SELECT public.replace_working_hours(%L,%L,'[{"weekday":3,"start_minute":720,"end_minute":600}]'::jsonb)$$,:'ca',:'p1')) LIKE 'BZ001%');
SELECT t.chk('JSON no array rechazado', t.err(format($$SELECT public.replace_working_hours(%L,%L,'{"a":1}'::jsonb)$$,:'ca',:'p1')) LIKE 'BZ001%');
SELECT t.chk('día 8 rechazado', t.err(format($$SELECT public.replace_working_hours(%L,%L,'[{"weekday":8,"start_minute":0,"end_minute":60}]'::jsonb)$$,:'ca',:'p1')) LIKE 'BZ001%');
SELECT public.replace_working_hours(:'ca',NULL,'[{"weekday":1,"start_minute":480,"end_minute":1200}]'::jsonb);
SELECT t.chk('horario general guardado', (SELECT count(*) FROM public.clinic_working_hours WHERE clinic_id=:'ca')=1);
SELECT t.as_user(:U2);
SELECT t.chk('otra clínica no puede cambiar mi horario', t.err(format($$SELECT public.replace_working_hours(%L,%L,'[]'::jsonb)$$,:'ca',:'p1')) IS NOT NULL);
SELECT t.chk('ni usando su propia clínica con mi profesional', t.err(format($$SELECT public.replace_working_hours(%L,%L,'[]'::jsonb)$$,:'cb',:'p1')) LIKE 'BZ001%');
SELECT t.as_anon();
SELECT t.chk('anon no puede', t.err(format($$SELECT public.replace_working_hours(%L,%L,'[]'::jsonb)$$,:'ca',:'p1')) LIKE '42501%');
RESET ROLE;
\o
SELECT count(*) FILTER (WHERE ok) AS pass, count(*) FILTER (WHERE NOT ok) AS fail FROM t.results;
SELECT n,name,left(detail,200) FROM t.results WHERE NOT ok;
