#!/bin/bash
# Migración 17 sobre datos creados con 01–16 (datos antiguos) + reaplicación (idempotencia).
source "$(dirname "$0")/env.sh"
SQL="$SQLDIR"
"$TESTDIR/mkdb.sh" z_m17 $(ls $SQL/*.sql | sort | awk -F/ '$NF < "17"') >/dev/null 2>&1 || { echo "FALLO preparando 01-16"; exit 1; }
P="psql -d z_m17 -X -q -v ON_ERROR_STOP=1"
(cd "$TESTDIR" && $P -f t_migrate15_seed.sql) >/dev/null || { echo "FALLO en los datos antiguos"; exit 1; }
Q() { $P -At -c "$1"; }
U1=00000000-0000-4000-8000-000000000001
CA=$(Q "select id from clinics where slug='antigua-a'")
Q "update clinic_settings set logo_url='https://cdn.antiguo.example/logo.png' where clinic_id='$CA'" >/dev/null
Q "insert into requests(user_id,clinic_id,first_name,last_name,email,service,message) values ('$U1','$CA','Old','Req','old@req.example','Fisio','m')" >/dev/null
for i in 1 2; do $P -f $SQL/17-low-findings.sql 2>&1 | grep -v NOTICE; echo "== 17 aplicada (vez $i)"; done
fails=0
chk() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: obtenido '$2', esperado '$3'"; fails=$((fails+1)); fi; }
AS_U1="select set_config('request.jwt.claim.sub','$U1',false); set role authenticated;"
chk "el logo antiguo (externo) no se borra ni se modifica" "$(Q "select logo_url from clinic_settings where clinic_id='$CA'")" "https://cdn.antiguo.example/logo.png"
chk "guardar la configuración sin cambiar el logo sigue funcionando" "$(Q "$AS_U1 update clinic_settings set welcome_message='Hola', logo_url='https://cdn.antiguo.example/logo.png' where clinic_id='$CA' returning welcome_message" | tail -1)" "Hola"
chk "pero no se puede poner un logo externo nuevo" "$(Q "$AS_U1 update clinic_settings set logo_url='https://otro.example/x.png' where clinic_id='$CA'" 2>&1 | grep -c 'subida desde BizFlow')" "1"
chk "las citas y solicitudes antiguas se conservan" "$(Q "select (select count(*) from appointments)||'/'||(select count(*) from requests)")" "2/1"
chk "el admin sigue pudiendo borrar solicitudes" "$(Q "$AS_U1 delete from requests where last_name='Req' returning id" | tail -1 | grep -c -)" "1"
chk "funciones redefinidas siguen solo para service_role / authenticated" "$(Q "select has_function_privilege('anon','public.public_create_booking(text,uuid,uuid,timestamptz,text,text,text,text)','EXECUTE')||'/'||has_function_privilege('service_role','public.public_create_booking(text,uuid,uuid,timestamptz,text,text,text,text)','EXECUTE')||'/'||has_function_privilege('anon','public.replace_working_hours(uuid,uuid,jsonb)','EXECUTE')")" "false/true/false"
echo "fallos: $fails"
[ $fails -eq 0 ]
