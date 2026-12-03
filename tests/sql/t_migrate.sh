#!/bin/bash
# Migración de datos existentes: aplica 01-06, inserta datos "antiguos", aplica el resto de SQL (07+) y comprueba
source "$(dirname "$0")/env.sh"; SQL="$SQLDIR"
"$TESTDIR/mkdb.sh" z_migrate $SQL/0[1-6]*.sql >/dev/null 2>&1
P="psql -d z_migrate -X -q"
$P <<'SQLX'
INSERT INTO auth.users(id,email) VALUES ('00000000-0000-4000-8000-0000000000a1','a@x.com'),('00000000-0000-4000-8000-0000000000b2','b@x.com'),('00000000-0000-4000-8000-0000000000c3','nuevo@x.com');
INSERT INTO public.requests(user_id,first_name,last_name,email,phone,service,message,status,notified_at) VALUES
 ('00000000-0000-4000-8000-0000000000a1','Ana','Uno','a1@m.com','','Fisioterapia','m1','Pendiente',now()),
 ('00000000-0000-4000-8000-0000000000a1','Ana','Dos','a2@m.com','','Consulta general','m2','Contactado',NULL),
 ('00000000-0000-4000-8000-0000000000b2','Beto','Tres','b1@m.com','','Otros','m3','Cerrado',NULL);
INSERT INTO public.request_analyses(request_id,user_id,summary,priority,category,reason,suggested_reply)
 SELECT id,user_id,'s','Alta','c','r','x' FROM public.requests WHERE last_name='Uno';
SQLX
for f in $(ls $SQL/*.sql | sort | awk -F/ '{n=$NF; if (n >= "07") print $0}'); do $P -v ON_ERROR_STOP=1 -f $f 2>&1 | grep -v NOTICE; done
$P -At <<'SQLX'
select 'requests='||count(*)||' sin_clinic_id='||count(*) filter (where clinic_id is null) from public.requests;
select 'clinicas='||count(*)||' (esperado 2)' from public.clinics;
select 'admins='||count(*)||' (esperado 2)' from public.clinic_members where role='admin';
select 'clinicas_con_servicios='||count(distinct clinic_id)||' (esperado 2)' from public.services;
select 'solicitudes de a1 en 1 clinica='||(count(distinct clinic_id)=1) from public.requests where user_id='00000000-0000-4000-8000-0000000000a1';
select 'a1 y b2 en clinicas distintas='||((select clinic_id from public.requests where last_name='Uno')<>(select clinic_id from public.requests where last_name='Tres'));
select 'notified_at conservado='||(notified_at is not null) from public.requests where last_name='Uno';
select 'analisis intacto='||count(*) from public.request_analyses;
select 'usuario sin solicitudes sin clinica='||(count(*)=0) from public.clinic_members where user_id='00000000-0000-4000-8000-0000000000c3';
SQLX
echo "== reaplicar (idempotencia)"; for f in $(ls $SQL/*.sql | sort | awk -F/ '{n=$NF; if (n >= "07") print $0}'); do $P -v ON_ERROR_STOP=1 -f $f 2>&1 | grep -v NOTICE; done; $P -At -c "select 'clinicas tras reaplicar='||count(*) from public.clinics"
echo "== a1 ve solo lo suyo (esperado 2 solicitudes y 1 analisis)"; $P -At -c "select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-0000000000a1',false) \gset" 2>/dev/null
$P -At -c "set request.jwt.claim.sub='00000000-0000-4000-8000-0000000000a1'; set role authenticated; select (select count(*) from public.requests)||' '||(select count(*) from public.request_analyses)"
