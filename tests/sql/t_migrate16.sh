#!/bin/bash
# Migración 16 sobre datos creados con 01–15 (datos antiguos) + reaplicación (idempotencia).
source "$(dirname "$0")/env.sh"
SQL="$SQLDIR"
"$TESTDIR/mkdb.sh" z_m16 $(ls $SQL/*.sql | sort | awk -F/ '$NF < "16"') >/dev/null 2>&1 || { echo "FALLO preparando 01-15"; exit 1; }
P="psql -d z_m16 -X -q -v ON_ERROR_STOP=1"
(cd "$TESTDIR" && $P -f t_migrate15_seed.sql) >/dev/null || { echo "FALLO en los datos antiguos"; exit 1; }
Q() { $P -At -c "$1"; }
U1=00000000-0000-4000-8000-000000000001
CA=$(Q "select id from clinics where slug='antigua-a'")
# Datos antiguos de IA (solo user_id) y una solicitud sin notificar
Q "insert into ai_usage(user_id) select '$U1' from generate_series(1,2)" >/dev/null
Q "insert into requests(user_id,clinic_id,first_name,last_name,email,service,message) values ('$U1','$CA','Old','Req','old@req.example','Fisio','mensaje antiguo')" >/dev/null
Q "update email_outbox set send_after = now() - interval '1 minute' where status='pending'" >/dev/null
for i in 1 2; do $P -f $SQL/16-n8n-and-ai-hardening.sql 2>&1 | grep -v NOTICE; echo "== 16 aplicada (vez $i)"; done
fails=0
chk() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: obtenido '$2', esperado '$3'"; fails=$((fails+1)); fi; }
chk "uso de IA antiguo conservado (sin clínica)" "$(Q "select count(*) from ai_usage where clinic_id is null")" "2"
chk "IA activada por defecto en clínicas existentes con límites 100/10" "$(Q "select string_agg(ai_enabled||'/'||ai_max_per_day||'/'||ai_max_per_minute, ',') from clinic_settings")" "true/100/10,true/100/10"
chk "bizflow_n8n registrado como trabajador global" "$(Q "select count(*) from private.email_workers where worker_role='bizflow_n8n' and clinic_ids is null and enabled")" "1"
chk "bizflow_n8n conserva sus permisos; service_role los pierde" "$(Q "select has_function_privilege('bizflow_n8n','public.claim_email_outbox(integer,text)','EXECUTE')||'/'||has_function_privilege('service_role','public.claim_email_outbox(integer,text)','EXECUTE')")" "true/false"
chk "sin URL configurada" "$(Q "select coalesce(public_base_url,'null') from private.platform_settings")" "null"
chk "la solicitud antigua no se toca" "$(Q "select count(*) from requests where notified_at is null and last_name='Req'")" "1"
chk "sin URL: una URL pasada por n8n se rechaza (hay que configurarla en la plataforma)" "$(Q "select count(*) from claim_email_outbox(10,'https://citas.example')" 2>&1 | grep -c 'no coincide')" "1"
DUE=$(Q "select count(*) from email_outbox where status='pending' and send_after <= now()")
R=$(Q "select count(*)||'/'||count(*) filter (where payload ? 'cancel_url' or payload ? 'verify_url') from claim_email_outbox(10, null)")
chk "sin URL: los correos vencidos siguen saliendo ($DUE), sin enlaces" "$R" "$DUE/0"
[ "$DUE" -gt 0 ] || { echo "FAIL no había correos vencidos"; fails=$((fails+1)); }
Q "select private.platform_set_public_base_url('https://citas.example')" >/dev/null
Q "update email_outbox set status='pending', send_after=now()-interval '1 minute' where status='sending'" >/dev/null
chk "con URL configurada: enlaces con esa URL" "$(Q "select bool_and(payload->>'cancel_url' like 'https://citas.example/cancelar/%') from claim_email_outbox(10,'https://citas.example/') where payload ? 'cancel_url'")" "t"
chk "la función de cuota antigua sigue funcionando (usuario de una sola clínica)" "$(Q "select set_config('request.jwt.claim.sub','$U1',false); set role authenticated; select public.consume_ai_quota();" | tail -1)" "t"
chk "y cuenta para su clínica" "$(Q "select count(*) from ai_usage where clinic_id='$CA'")" "1"
echo "fallos: $fails"
[ $fails -eq 0 ]
