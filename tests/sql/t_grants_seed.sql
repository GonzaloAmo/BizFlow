-- Datos para t_grants.sh: dos clínicas con solicitudes y análisis, creados ANTES de la migración 18
\i t_helpers.sql
\o
INSERT INTO auth.users(id,email) VALUES
 ('00000000-0000-4000-8000-000000000001','admin@a.example'),('00000000-0000-4000-8000-000000000002','admin@b.example'),
 ('00000000-0000-4000-8000-000000000003','recep@a.example');
SELECT t.as_user('00000000-0000-4000-8000-000000000001') \g /dev/null
SELECT public.create_clinic('Clínica A','permisos-a') \g /dev/null
RESET ROLE;
SELECT t.as_user('00000000-0000-4000-8000-000000000002') \g /dev/null
SELECT public.create_clinic('Clínica B','permisos-b') \g /dev/null
RESET ROLE;
INSERT INTO public.clinic_members(clinic_id,user_id,role)
SELECT id,'00000000-0000-4000-8000-000000000003','receptionist' FROM public.clinics WHERE slug='permisos-a';
INSERT INTO public.requests(user_id,clinic_id,first_name,last_name,email,service,message)
SELECT '00000000-0000-4000-8000-000000000001', c.id, 'Antigua', 'A'||g, 'a'||g||'@x.example', 'Fisio', 'mensaje '||g
FROM public.clinics c, generate_series(1,2) g WHERE c.slug='permisos-a';
INSERT INTO public.requests(user_id,clinic_id,first_name,last_name,email,service,message)
SELECT '00000000-0000-4000-8000-000000000002', c.id, 'Antigua', 'B1', 'b1@x.example', 'Fisio', 'mensaje B'
FROM public.clinics c WHERE c.slug='permisos-b';
INSERT INTO public.request_analyses(request_id,user_id,summary,priority,category,reason,suggested_reply)
SELECT r.id, r.user_id, 'Resumen', 'Media', 'Consulta', 'Motivo', 'Respuesta' FROM public.requests r WHERE r.last_name IN ('A1','B1');
