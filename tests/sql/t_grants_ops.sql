-- Operaciones normales de solicitudes y análisis tras la migración 18 (como la aplicación y analyze-request)
\i t_helpers.sql
\set UA '''00000000-0000-4000-8000-000000000001'''
\set UB '''00000000-0000-4000-8000-000000000002'''
\set UR '''00000000-0000-4000-8000-000000000003'''
SELECT id AS ca FROM public.clinics WHERE slug='permisos-a' \gset
SELECT id AS cb FROM public.clinics WHERE slug='permisos-b' \gset
SELECT id AS ra1 FROM public.requests WHERE last_name='A1' \gset
SELECT id AS ra2 FROM public.requests WHERE last_name='A2' \gset
SELECT id AS rb1 FROM public.requests WHERE last_name='B1' \gset

-- Administración de A
SELECT t.as_user(:UA);
SELECT t.chk('admin A ve sus 2 solicitudes y no las de B', (SELECT count(*) FROM public.requests) = 2 AND NOT EXISTS (SELECT 1 FROM public.requests WHERE clinic_id=:'cb'));
SELECT t.chk('admin A crea una solicitud',
  t.err(format($$INSERT INTO public.requests(user_id,clinic_id,first_name,last_name,email,service,message) VALUES (%L,%L,'Nueva','Admin','n@x.example','Fisio','hola')$$, :UA, :'ca')) IS NULL);
SELECT t.chk('admin A cambia el estado', t.cnt(format($$UPDATE public.requests SET status='Contactado' WHERE id=%L$$, :'ra1')) = 1);
SELECT t.chk('admin A lee el análisis guardado', (SELECT count(*) FROM public.request_analyses WHERE request_id=:'ra1') = 1);
-- analyze-request guarda con upsert (INSERT … ON CONFLICT DO UPDATE) y el token del usuario
SELECT t.chk('upsert de un análisis nuevo (como analyze-request)',
  t.err(format($$INSERT INTO public.request_analyses(request_id,user_id,summary,priority,category,reason,suggested_reply) VALUES (%L,%L,'R','Alta','C','M','S') ON CONFLICT (request_id) DO UPDATE SET summary=EXCLUDED.summary$$, :'ra2', :UA)) IS NULL);
SELECT t.chk('upsert sobre un análisis existente',
  t.err(format($$INSERT INTO public.request_analyses(request_id,user_id,summary,priority,category,reason,suggested_reply) VALUES (%L,%L,'R2','Baja','C','M','S') ON CONFLICT (request_id) DO UPDATE SET summary=EXCLUDED.summary, priority=EXCLUDED.priority$$, :'ra1', :UA)) IS NULL);
SELECT t.chk('  el análisis queda actualizado', (SELECT summary||priority FROM public.request_analyses WHERE request_id=:'ra1') = 'R2Baja');
SELECT t.chk('admin A convierte una solicitud en cliente (request_to_client)', t.err(format($$SELECT public.request_to_client(%L)$$, :'ra2')) IS NULL);

-- Recepción de A
SELECT t.as_user(:UR);
SELECT t.chk('recepción A ve las solicitudes y análisis de A', (SELECT count(*) FROM public.requests) = 3 AND (SELECT count(*) FROM public.request_analyses) = 2);
SELECT t.chk('recepción A crea y actualiza solicitudes',
  t.err(format($$INSERT INTO public.requests(user_id,clinic_id,first_name,last_name,email,service) VALUES (%L,%L,'Nueva','Recep','r@x.example','Fisio')$$, :UR, :'ca')) IS NULL
  AND t.cnt(format($$UPDATE public.requests SET status='Cerrado' WHERE id=%L$$, :'ra2')) = 1);
SELECT t.chk('recepción A borra un análisis (política sin cambios)', t.cnt(format($$DELETE FROM public.request_analyses WHERE request_id=%L$$, :'ra2')) = 1);
SELECT t.chk('recepción A no borra solicitudes (B-11, política sin cambios)', t.cnt(format($$DELETE FROM public.requests WHERE id=%L$$, :'ra2')) = 0);

-- Aislamiento: administración de B
SELECT t.as_user(:UB);
SELECT t.chk('admin B solo ve su solicitud y su análisis', (SELECT count(*) FROM public.requests) = 1 AND (SELECT count(*) FROM public.request_analyses) = 1);
SELECT t.chk('admin B no modifica solicitudes de A', t.cnt(format($$UPDATE public.requests SET status='Cerrado' WHERE id=%L$$, :'ra1')) = 0);
SELECT t.chk('admin B no puede escribir un análisis en una solicitud de A',
  t.err(format($$INSERT INTO public.request_analyses(request_id,user_id,summary,priority,category,reason,suggested_reply) VALUES (%L,%L,'X','Alta','C','M','S')$$, :'ra2', :UB)) IS NOT NULL);
SELECT t.chk('admin B no borra análisis de A', t.cnt(format($$DELETE FROM public.request_analyses WHERE request_id=%L$$, :'ra1')) = 0);
SELECT t.chk('admin B no puede crear solicitudes en A',
  t.err(format($$INSERT INTO public.requests(user_id,clinic_id,first_name,last_name,email,service) VALUES (%L,%L,'X','Y','x@x.example','Fisio')$$, :UB, :'ca')) IS NOT NULL);

-- anon: sin ningún privilegio directo (migración 18)
SELECT t.as_anon();
SELECT t.chk('anon no puede leer solicitudes ni análisis (permiso denegado)',
  t.err($$SELECT 1 FROM public.requests$$) LIKE '42501%' AND t.err($$SELECT 1 FROM public.request_analyses$$) LIKE '42501%');
SELECT t.chk('anon no puede modificar ni borrar',
  t.err($$UPDATE public.requests SET status='Cerrado'$$) LIKE '42501%' AND t.err($$DELETE FROM public.request_analyses$$) LIKE '42501%');
SELECT t.chk('anon no puede insertar solicitudes',
  t.err(format($$INSERT INTO public.requests(user_id,clinic_id,first_name,last_name,email,service) VALUES (%L,%L,'X','Y','x@x.example','Fisio')$$, :UA, :'ca')) IS NOT NULL);
RESET ROLE;

-- Borrado por el administrador (con su análisis en cascada)
SELECT t.as_user(:UA);
SELECT t.chk('admin A borra una solicitud y su análisis se borra en cascada',
  t.cnt(format($$DELETE FROM public.requests WHERE id=%L$$, :'ra1')) = 1);
RESET ROLE;
SELECT t.chk('el análisis de la solicitud borrada ya no existe', NOT EXISTS (SELECT 1 FROM public.request_analyses WHERE request_id=:'ra1'));
SELECT t.chk('lo de B sigue intacto', (SELECT count(*) FROM public.requests WHERE clinic_id=:'cb') = 1 AND (SELECT count(*) FROM public.request_analyses WHERE request_id=:'rb1') = 1);

\o
\pset format unaligned
\pset tuples_only on
SELECT CASE WHEN ok THEN 'PASS ' ELSE 'FAIL ' END || name || CASE WHEN ok OR detail IS NULL THEN '' ELSE ' [' || detail || ']' END FROM t.results ORDER BY n;
