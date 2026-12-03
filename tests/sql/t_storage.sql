\i t_helpers.sql
INSERT INTO auth.users(id,email) VALUES ('00000000-0000-4000-8000-000000000001','u1@a.com'),('00000000-0000-4000-8000-000000000002','u2@b.com');
\set U1 '''00000000-0000-4000-8000-000000000001'''
\set U2 '''00000000-0000-4000-8000-000000000002'''
SELECT t.as_user(:U1); SELECT public.create_clinic('A Storage','a-storage') AS ca \gset
SELECT t.as_user(:U2); SELECT public.create_clinic('B Storage','b-storage') AS cb \gset
RESET ROLE;
SELECT t.chk('bucket creado público con límite 2MB', (SELECT public AND file_size_limit=2097152 AND 'image/svg+xml' <> ALL(allowed_mime_types) FROM storage.buckets WHERE id='clinic-branding'));
SELECT t.as_user(:U1);
SELECT t.chk('admin sube a su carpeta', t.err(format($$INSERT INTO storage.objects(bucket_id,name) VALUES ('clinic-branding','%s/logo.png')$$,:'ca')) IS NULL);
SELECT t.chk('admin NO sube a la carpeta de otra clínica', t.err(format($$INSERT INTO storage.objects(bucket_id,name) VALUES ('clinic-branding','%s/logo.png')$$,:'cb')) LIKE '42501%');
SELECT t.chk('no se sube fuera de una carpeta de clínica', t.err($$INSERT INTO storage.objects(bucket_id,name) VALUES ('clinic-branding','suelto.png')$$) LIKE '42501%');
SELECT t.chk('nombre de carpeta no UUID rechazado', t.err($$INSERT INTO storage.objects(bucket_id,name) VALUES ('clinic-branding','../x/logo.png')$$) LIKE '42501%');
SELECT t.as_user(:U2);
SELECT t.chk('otra clínica no puede borrar el logo ajeno', t.cnt(format($$DELETE FROM storage.objects WHERE name='%s/logo.png'$$,:'ca'))=0);
SELECT t.chk('otra clínica no lo ve', (SELECT count(*) FROM storage.objects)=0);
SELECT t.as_user(:U1);
SELECT t.chk('el admin sí puede borrar el suyo', t.cnt(format($$DELETE FROM storage.objects WHERE name='%s/logo.png'$$,:'ca'))=1);
RESET ROLE;
\o
SELECT count(*) FILTER (WHERE ok) AS pass, count(*) FILTER (WHERE NOT ok) AS fail FROM t.results;
SELECT n,name,detail FROM t.results WHERE NOT ok;
