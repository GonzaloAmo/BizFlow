#!/bin/bash
# B-06 y B-10: concurrencia real con varias sesiones de PostgreSQL. Usa la base que deja t_block4.sql.
source "$(dirname "$0")/env.sh"
DB=z_t_block4
P="psql -d $DB -X -q -At"
fails=0
chk() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: obtenido '$2', esperado '$3'"; fails=$((fails+1)); fi; }
U1=00000000-0000-4000-8000-000000000001
CA=$($P -c "select id from clinics where slug='clinica-baja'")
P1=$($P -c "select min(id::text) from professionals where clinic_id='$CA'")
SV=$($P -c "select id from services where clinic_id='$CA' order by name limit 1")
CL=$($P -c "select id from clients where clinic_id='$CA' limit 1")
DAY=$($P -c "select (date_trunc('day', now() AT TIME ZONE 'Europe/Madrid') + interval '20 days')::date")
AS_U1="select set_config('request.jwt.claim.sub','$U1',false); set role authenticated;"

# --- B-10: una sesión cambia el horario (sin confirmar) y otra crea una cita en la franja que desaparece
SLOT="(('$DAY'::date + time '18:00') AT TIME ZONE 'Europe/Madrid')"
# Nuevo horario del profesional: solo mañanas (la cita de las 18:00 queda fuera)
HOURS='[{"weekday":1,"start_minute":480,"end_minute":840},{"weekday":2,"start_minute":480,"end_minute":840},{"weekday":3,"start_minute":480,"end_minute":840},{"weekday":4,"start_minute":480,"end_minute":840},{"weekday":5,"start_minute":480,"end_minute":840},{"weekday":6,"start_minute":480,"end_minute":840},{"weekday":7,"start_minute":480,"end_minute":840}]'
( $P -c "BEGIN; $AS_U1 SELECT public.replace_working_hours('$CA','$P1','$HOURS'::jsonb); SELECT pg_sleep(2); COMMIT;" >/dev/null 2>&1 ) &
sleep 0.7
R=$($P -c "$AS_U1 SELECT public.create_appointment('$CA','$CL','$P1','$SV',$SLOT,NULL,NULL,NULL,'pending')" 2>&1 | grep -m1 ERROR)
wait
chk "B-10: una cita creada mientras se guarda un horario que la excluye se rechaza (no queda fuera de horario)" \
  "$($P -c "select count(*) from appointments where professional_id='$P1' and starts_at=$SLOT and status<>'cancelled'")" "0"
echo "   (respuesta de la reserva concurrente: $(echo "$R" | head -1 | cut -c1-110))"
# Restaura el horario completo
$P -c "$AS_U1 SELECT public.replace_working_hours('$CA','$P1','[{\"weekday\":1,\"start_minute\":0,\"end_minute\":1440},{\"weekday\":2,\"start_minute\":0,\"end_minute\":1440},{\"weekday\":3,\"start_minute\":0,\"end_minute\":1440},{\"weekday\":4,\"start_minute\":0,\"end_minute\":1440},{\"weekday\":5,\"start_minute\":0,\"end_minute\":1440},{\"weekday\":6,\"start_minute\":0,\"end_minute\":1440},{\"weekday\":7,\"start_minute\":0,\"end_minute\":1440}]'::jsonb)" >/dev/null

# --- B-10 (horario general de la clínica): misma carrera
( $P -c "BEGIN; $AS_U1 SELECT public.replace_working_hours('$CA',NULL,'$HOURS'::jsonb); SELECT pg_sleep(2); COMMIT;" >/dev/null 2>&1 ) &
sleep 0.7
SLOT2="(('$DAY'::date + time '19:00') AT TIME ZONE 'Europe/Madrid')"
$P -c "$AS_U1 SELECT public.create_appointment('$CA','$CL','$P1','$SV',$SLOT2,NULL,NULL,NULL,'pending')" >/dev/null 2>&1
wait
chk "B-10: también con el horario general de la clínica" \
  "$($P -c "select count(*) from appointments where professional_id='$P1' and starts_at=$SLOT2 and status<>'cancelled'")" "0"
$P -c "DELETE FROM clinic_working_hours WHERE clinic_id='$CA'" >/dev/null

# --- B-06: 24 reservas públicas simultáneas en modo «cualquiera» para 2 horas distintas
$P -c "UPDATE email_outbox SET status='sent' WHERE status='pending'" >/dev/null
book() { $P -c "SET ROLE service_role; SELECT public.public_create_booking('clinica-baja','$SV',NULL,(('$DAY'::date + time '$1') AT TIME ZONE 'Europe/Madrid'),'Cli','$2','600000$2','c$2@conc.example')->>'code'" 2>&1 | tail -1; }
OUT=$(for i in $(seq 1 24); do if [ $((i % 2)) -eq 0 ]; then book 10:00 $((100+i)) & else book 11:00 $((100+i)) & fi; done; wait)
chk "B-06: sin interbloqueos (40P01) ni errores" "$(echo "$OUT" | grep -ciE 'deadlock|ERROR')" "0"
chk "B-06: como mucho un cita por profesional y hora (3 profesionales × 2 horas)" \
  "$($P -c "select count(*) from appointments where clinic_id='$CA' and source='public' and status<>'cancelled' and starts_at in ((('$DAY'::date + time '10:00') AT TIME ZONE 'Europe/Madrid'),(('$DAY'::date + time '11:00') AT TIME ZONE 'Europe/Madrid'))")" "6"
chk "B-06: sin dobles reservas del mismo profesional" \
  "$($P -c "select count(*) from (select professional_id, starts_at from appointments where clinic_id='$CA' and status<>'cancelled' group by 1,2 having count(*)>1) x")" "0"
echo "fallos: $fails"
[ $fails -eq 0 ]
