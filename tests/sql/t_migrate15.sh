#!/bin/bash
# Migración 15 sobre datos creados con 01–14 (datos antiguos) + reaplicación (idempotencia) + aislamiento.
source "$(dirname "$0")/env.sh"
SQL="$SQLDIR"
"$TESTDIR/mkdb.sh" z_m15 $(ls $SQL/*.sql | sort | awk -F/ '$NF < "15"') >/dev/null 2>&1 || { echo "FALLO preparando 01-14"; exit 1; }
P="psql -d z_m15 -X -q -v ON_ERROR_STOP=1"
(cd "$TESTDIR" && $P -f t_migrate15_seed.sql) >/dev/null || { echo "FALLO en los datos antiguos"; exit 1; }
Q() { $P -At -c "$1"; }
echo "recordatorios antes de la 15: $(Q "select count(*)||' dedupe='||max(dedupe_key) from email_outbox where kind='client_reminder'")"
for i in 1 2; do $P -f $SQL/15-retention-and-appointments.sql 2>&1 | grep -v NOTICE; echo "== 15 aplicada (vez $i)"; done
fails=0
chk() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: obtenido '$2', esperado '$3'"; fails=$((fails+1)); fi; }
chk "citas antiguas con reminder_rev=0" "$(Q "select count(*) from appointments where reminder_rev<>0")" "0"
chk "clientes antiguos conservados" "$(Q "select count(*) from clients")" "3"
chk "nadie anonimizado ni retenido por la migración" "$(Q "select count(*) from clients where anonymized_at is not null or retention_hold")" "0"
chk "notas antiguas intactas" "$(Q "select notes from clients where last_name='Uno'")" "nota antigua"
chk "ajustes de conservación por defecto en clínicas existentes" "$(Q "select string_agg(email_log_retention_days||'/'||notification_retention_days||'/'||coalesce(client_inactivity_anonymize_days::text,'off'),',') from clinic_settings")" "30/90/off,30/90/off"
chk "privacy_log vacío" "$(Q "select count(*) from privacy_log")" "0"
chk "el recordatorio antiguo sigue pendiente (no se pierde)" "$(Q "select count(*) from email_outbox where kind='client_reminder' and status='pending'")" "1"
# Cambio de estado sobre la cita antigua: debe invalidar el recordatorio viejo y crear uno con revisión
A1=$(Q "select a.id from appointments a join clients c on c.id=a.client_id where c.last_name='Uno'")
Q "update appointments set status='pending' where id='$A1'" >/dev/null
Q "update appointments set status='confirmed' where id='$A1'" >/dev/null
chk "tras pending→confirmed: 1 recordatorio vivo con revisión 2" "$(Q "select count(*)||':'||max(payload->>'reminder_rev') from email_outbox where appointment_id='$A1' and kind='client_reminder' and status='pending'")" "1:2"
chk "el recordatorio antiguo queda cancelado" "$(Q "select count(*) from email_outbox where appointment_id='$A1' and kind='client_reminder' and dedupe_key not like '%:r%' and status='cancelled'")" "1"
# Aislamiento: la retención de una clínica no toca a la otra
CA=$(Q "select id from clinics where slug='antigua-a'")
Q "select private.run_retention('$CA')" >/dev/null
chk "run_retention no toca la clínica B" "$(Q "select count(*) from clients c join clinics k on k.id=c.clinic_id where k.slug='antigua-b' and c.email='bea@b.example' and c.anonymized_at is null")" "1"
echo "fallos: $fails"
[ $fails -eq 0 ]
