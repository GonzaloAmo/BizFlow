#!/bin/bash
# M-07: conexión REAL (login) con los roles de n8n, como hace n8n (sin SET ROLE): el alcance por
# clínica se aplica según el usuario de la conexión. Usa la base que deja t_block3.sql.
source "$(dirname "$0")/env.sh"
DB=z_t_block3
P="psql -d $DB -X -q -At"
fails=0
chk() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: obtenido '$2', esperado '$3'"; fails=$((fails+1)); fi; }
CA=$($P -c "select id from clinics where slug='clinica-aurora'"); CB=$($P -c "select id from clinics where slug='clinica-boreal'")
$P -c "ALTER ROLE bizflow_n8n LOGIN; ALTER ROLE bizflow_n8n_aurora LOGIN;
  UPDATE public.email_outbox SET status='sent' WHERE status IN ('pending','sending');
  INSERT INTO public.email_outbox(clinic_id,kind,to_email,payload) SELECT c,'clinic_requested','login'||g||'@x.example','{\"a\":1}'
    FROM unnest(ARRAY['$CA','$CB']::uuid[]) c, generate_series(1,3) g;" >/dev/null
# El usuario de la conexión es el rol de n8n y no hay SET ROLE
chk "sesión directa: session_user = bizflow_n8n_aurora, sin SET ROLE" "$(psql -d $DB -U bizflow_n8n_aurora -X -q -At -c "select session_user||'/'||current_setting('role')")" "bizflow_n8n_aurora/none"
A=$(psql -d $DB -U bizflow_n8n_aurora -X -q -At -c "select count(*) from public.claim_email_outbox(50, null)")
chk "login de Aurora: reclama solo los 3 de Aurora" "$A" "3"
chk "y en la base solo están en «sending» los de Aurora" "$($P -c "select count(*) filter (where clinic_id='$CA')||'/'||count(*) from email_outbox where status='sending'")" "3/3"
G=$(psql -d $DB -U bizflow_n8n -X -q -At -c "select count(*) from public.claim_email_outbox(50, null)")
chk "login global: reclama solo los 3 de Boreal" "$G" "3"
chk "login global: no puede pasar otra URL" "$(psql -d $DB -U bizflow_n8n -X -q -At -c "select count(*) from public.claim_email_outbox(5, 'https://evil.example')" 2>&1 | grep -c 'no coincide')" "1"
chk "login global: no puede hacerse pasar por otro rol (SET ROLE)" "$(psql -d $DB -U bizflow_n8n -X -q -At -c "SET ROLE bizflow_n8n_aurora" 2>&1 | grep -c 'permission denied')" "1"
chk "login global: no lee tablas" "$(psql -d $DB -U bizflow_n8n -X -q -At -c "select count(*) from public.clients" 2>&1 | grep -c 'permission denied')" "1"
$P -c "SELECT private.platform_set_email_worker_enabled('bizflow_n8n', false)" >/dev/null
chk "interruptor: el global deshabilitado no reclama aunque tenga login" "$(psql -d $DB -U bizflow_n8n -X -q -At -c "select count(*) from public.claim_email_outbox(5, null)" 2>&1 | grep -c 'no está autorizado')" "1"
$P -c "SELECT private.platform_set_email_worker_enabled('bizflow_n8n', true); ALTER ROLE bizflow_n8n NOLOGIN; ALTER ROLE bizflow_n8n_aurora NOLOGIN;" >/dev/null
echo "fallos: $fails"
[ $fails -eq 0 ]
