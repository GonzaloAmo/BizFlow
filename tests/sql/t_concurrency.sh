#!/bin/bash
# M-02 (5): ejecución concurrente del proceso de recordatorios.
#  a) 6 sesiones reclaman correos a la vez: cada recordatorio se entrega una sola vez.
#  b) Mientras otras sesiones cambian el estado/hora de las citas: al final cada cita confirmada tiene
#     como mucho un recordatorio vivo, el de su revisión actual, y nunca se entregaron dos para la misma
#     revisión.
source "$(dirname "$0")/env.sh"
DB=z_t_conc
"$TESTDIR/apply.sh" "$DB" > /dev/null 2>&1 || { echo "No se pudo preparar la base"; exit 1; }
TOTAL=$(cd "$TESTDIR" && psql -d "$DB" -X -q -At -f t_conc_setup.sql 2>/dev/null | tail -1)
OUT=$(mktemp -d)
claim() { for _ in 1 2 3 4 5; do psql -d "$DB" -X -q -At -c "SET ROLE bizflow_n8n; SELECT id||'|'||kind||'|' FROM public.claim_email_outbox(10, 'https://bizflow.example')" 2>&1; done; }
for i in 1 2 3 4 5 6; do claim > "$OUT/claim_$i.txt" & done
wait
CLAIMED=$(cat "$OUT"/claim_*.txt | grep -c '|client_reminder|')
UNIQUE=$(cat "$OUT"/claim_*.txt | grep '|client_reminder|' | cut -d'|' -f1 | sort -u | wc -l)
pass=0; fail=0
chk() { if [ "$2" = "1" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FALLO: $1 ($3)"; fi; }
chk "a) todos los recordatorios reclamados ($TOTAL)" $([ "$CLAIMED" = "$TOTAL" ] && echo 1) "reclamados=$CLAIMED"
chk "a) ninguno entregado dos veces" $([ "$CLAIMED" = "$UNIQUE" ] && echo 1) "reclamados=$CLAIMED únicos=$UNIQUE"
# Se marcan como enviados y se prepara la segunda ronda (nuevas revisiones)
psql -d "$DB" -X -q -c "UPDATE public.email_outbox SET status='sent' WHERE status='sending'" > /dev/null
toggle() {
  for _ in 1 2 3 4; do
    psql -d "$DB" -X -q -At -c "
      SELECT set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000001',false);
      SET ROLE authenticated;
      SELECT count(*) FROM (SELECT public.set_appointment_status(a.id, CASE WHEN a.status='confirmed' THEN 'pending' ELSE 'confirmed' END)
        FROM public.appointments a WHERE a.status IN ('pending','confirmed') ORDER BY random() LIMIT 8) x;" > /dev/null 2>&1
    psql -d "$DB" -X -q -c "UPDATE public.email_outbox SET send_after = now() - interval '1 minute' WHERE kind='client_reminder' AND status='pending'" > /dev/null 2>&1
  done
}
for i in 1 2 3; do toggle & done
for i in 1 2 3; do claim > "$OUT/claim2_$i.txt" & done
wait
# Termina: todas confirmadas, se adelantan los envíos y se reclama lo pendiente
psql -d "$DB" -X -q -At -c "
  SELECT set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000001',false);
  SET ROLE authenticated;
  SELECT count(public.set_appointment_status(id,'confirmed')) FROM public.appointments WHERE status='pending';" > /dev/null
psql -d "$DB" -X -q -c "UPDATE public.email_outbox SET send_after = now() - interval '1 minute' WHERE kind='client_reminder' AND status='pending'" > /dev/null
claim > "$OUT/claim3.txt"; claim >> "$OUT/claim3.txt"; claim >> "$OUT/claim3.txt"
R=$(psql -d "$DB" -X -q -At -c "
  SELECT
   (SELECT count(*) FROM public.appointments a WHERE a.status='confirmed' AND (SELECT count(*) FROM public.email_outbox o WHERE o.appointment_id=a.id AND o.kind='client_reminder' AND o.status IN ('pending','sending'))>1),
   (SELECT count(*) FROM (SELECT appointment_id, payload->>'reminder_rev' AS rev FROM public.email_outbox WHERE kind='client_reminder' AND status IN ('sending','sent') AND payload ? 'reminder_rev' GROUP BY 1,2 HAVING count(*)>1) d),
   (SELECT count(*) FROM public.email_outbox WHERE kind='client_reminder' AND status='sending' AND (payload->>'reminder_rev')::int <> (SELECT reminder_rev FROM public.appointments a WHERE a.id=appointment_id)),
   (SELECT count(*) FROM public.appointments a WHERE a.status='confirmed' AND NOT EXISTS (SELECT 1 FROM public.email_outbox o WHERE o.appointment_id=a.id AND o.kind='client_reminder' AND o.status IN ('sending','sent') AND (o.payload->>'reminder_rev')::int = a.reminder_rev))")
IFS='|' read -r MULTI DUPREV STALE MISSING <<< "$R"
chk "b) ninguna cita con más de un recordatorio vivo" $([ "$MULTI" = "0" ] && echo 1) "$MULTI"
chk "b) nunca dos entregas para la misma revisión" $([ "$DUPREV" = "0" ] && echo 1) "$DUPREV"
chk "b) en la última ronda solo salen recordatorios de la revisión vigente" $([ "$STALE" = "0" ] && echo 1) "$STALE"
chk "b) cada cita confirmada tiene entregado el recordatorio de su revisión final (las no tocadas, el de la primera ronda)" $([ "$MISSING" = "0" ] && echo 1) "$MISSING"
rm -rf "$OUT"
echo "   $pass | $fail"
[ "$fail" = "0" ]
