#!/bin/bash
# Migración 18: casos límite del bloque de comprobación, con PostgreSQL real (15, 16 o 17).
#   - base equivalente a Supabase TEST: privilegios por defecto de Supabase (pre.sql) + 01–17 + datos
#     + el REVOKE manual del 3 de diciembre;
#   - permisos concedidos a PUBLIC (tabla, columna, secuencia y MAINTAIN), heredados de otros roles,
#     concedidos por otro concedente, de columna explícitos y la falta de un permiso necesario;
#   - que un fallo no deja nada aplicado: con ON_ERROR_STOP, sin él y con todo el script en una sola
#     petición (como un editor SQL).
# Crea y borra roles z_heredado*/z_otro de prueba en el PostgreSQL LOCAL (nunca contra Supabase).
source "$(dirname "$0")/env.sh"
ROOT="$TESTDIR/../.."
M18="$SQLDIR/18-revoke-unneeded-request-privileges.sql"
T=$TESTDIR
VER=$(psql -d postgres -X -At -c "show server_version_num")
PG17=$([ "$VER" -ge 170000 ] && echo t || echo f)
# Plantilla equivalente a Supabase TEST: privilegios por defecto + 01–17 + datos + REVOKE manual del 3 de diciembre
bash $T/mkdb.sh z_tpl18 $(ls $SQLDIR/*.sql | sort | awk -F/ '$NF < "18"') >/dev/null 2>&1 || { echo "FALLO plantilla"; exit 1; }
(cd $T && psql -d z_tpl18 -X -q -v ON_ERROR_STOP=1 -f t_grants_seed.sql) >/dev/null || { echo "FALLO datos"; exit 1; }
psql -d z_tpl18 -X -q -c "REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLE public.requests, public.request_analyses FROM anon, authenticated;"
FP="select md5(string_agg(x, '|' order by x)) from (
  select c.relname||':'||coalesce(c.relacl::text,'') x from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in ('r','S')
  union all select c.relname||'.'||a.attname||':'||a.attacl::text from pg_attribute a join pg_class c on c.oid=a.attrelid
   where c.relnamespace='public'::regnamespace and a.attacl is not null) s"
PRIVS="array['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER']$([ $PG17 = t ] && echo "||array['MAINTAIN']")"
STATE="select 'anon_tabla='||coalesce((select string_agg(t||':'||p, ',' order by t,p) from unnest(array['requests','request_analyses']) t, unnest($PRIVS) p where has_table_privilege('anon','public.'||t,p)),'-')
  ||' anon_col='||coalesce((select string_agg(t||':'||p, ',' order by t,p) from unnest(array['requests','request_analyses']) t, unnest(array['SELECT','INSERT','UPDATE','REFERENCES']) p where has_any_column_privilege('anon','public.'||t,p)),'-')
  ||' auth_extra='||coalesce((select string_agg(t||':'||p, ',' order by t,p) from unnest(array['requests','request_analyses']) t, unnest($PRIVS) p where p not in ('SELECT','INSERT','UPDATE','DELETE') and has_table_privilege('authenticated','public.'||t,p)),'-')
  ||' auth_col_ref='||coalesce((select string_agg(t, ',' order by t) from unnest(array['requests','request_analyses']) t where has_any_column_privilege('authenticated','public.'||t,'REFERENCES')),'-')
  ||' auth_crud='||(select bool_and(has_table_privilege('authenticated','public.'||t,p)) from unnest(array['requests','request_analyses']) t, unnest(array['SELECT','INSERT','UPDATE','DELETE']) p)
  ||' seqs='||(select count(*) from pg_class c, unnest(array['anon','authenticated']) r where c.relkind='S' and c.relnamespace='public'::regnamespace and has_sequence_privilege(r,c.oid,'USAGE,SELECT,UPDATE'))"
pass=0; fail=0
res() { if [ "$2" = "$3" ]; then echo "  PASS $1"; pass=$((pass+1)); else echo "  FAIL $1: obtenido «$2», esperado «$3»"; fail=$((fail+1)); fi; }
# run <nombre> <esperado: ok|aborta> <SQL de preparación> [modo: stop|nostop|single]
run() {
  local name=$1 expect=$2 setup=$3 mode=${4:-stop} db=z_case18
  psql -d postgres -X -q -c "DROP DATABASE IF EXISTS $db" -c "CREATE DATABASE $db TEMPLATE z_tpl18" || exit 1
  [ -n "$setup" ] && { psql -d $db -X -q -v ON_ERROR_STOP=1 -c "$setup" >/dev/null || { echo "  FALLO preparando $name"; fail=$((fail+1)); return; }; }
  local before; before=$(psql -d $db -X -At -c "$FP")
  local out rc
  case $mode in
    stop)   out=$(psql -d $db -X -q -v ON_ERROR_STOP=1 -f $M18 2>&1); rc=$? ;;
    nostop) out=$(psql -d $db -X -q -f $M18 2>&1); rc=$? ;;                       # sin ON_ERROR_STOP: sigue tras el error
    single) out=$(psql -d $db -X -q -c "$(cat $M18)" 2>&1); rc=$? ;;              # todo el script en una sola petición (como un editor SQL)
  esac
  local after; after=$(psql -d $db -X -At -c "$FP")
  local st; st=$(psql -d $db -X -At -c "$STATE")
  if [ $expect = ok ]; then
    res "$name → se aplica" "$(echo "$out" | grep -c ERROR)" "0"
    LAST_STATE=$st
  else
    res "$name → aborta con mensaje" "$(echo "$out" | grep -c 'Migración 18 incompleta')" "1"
    res "$name → no deja nada aplicado (permisos idénticos a antes)" "$after" "$before"
  fi
  echo "     estado: $st"
  [ -n "$SHOW" ] && echo "$out" | grep -E "ERROR" | cut -c1-230 | sed 's/^/     /'
}
echo "######## PostgreSQL $(psql -d postgres -X -At -c 'show server_version' | cut -d' ' -f1)"
OKSTATE="anon_tabla=- anon_col=- auth_extra=- auth_col_ref=- auth_crud=true seqs=0"
SHOW=1
run "S0 base equivalente a TEST (01–17 + REVOKE manual)" ok ""
res "S0 estado final correcto" "$LAST_STATE" "$OKSTATE"
psql -d z_case18 -X -q -v ON_ERROR_STOP=1 -f $M18 >/dev/null 2>&1; res "S0 segunda ejecución sin errores e idéntica" "$(psql -d z_case18 -X -At -c "$STATE")" "$OKSTATE"
run "S1 SELECT de tabla concedido a PUBLIC" aborta "GRANT SELECT ON public.requests TO PUBLIC"
run "S2 SELECT de COLUMNA concedido a PUBLIC" aborta "GRANT SELECT (email) ON public.requests TO PUBLIC"
run "S3 permisos de COLUMNA explícitos a anon (SELECT, INSERT, UPDATE, REFERENCES)" ok "GRANT SELECT (email), INSERT (first_name), UPDATE (status), REFERENCES (id) ON public.requests TO anon; GRANT SELECT (summary) ON public.request_analyses TO anon"
res "S3 REVOKE ALL de tabla elimina también los de columna" "$LAST_STATE|$(psql -d z_case18 -X -At -c "select count(*) from pg_attribute a, aclexplode(a.attacl) x where a.attrelid in ('public.requests'::regclass,'public.request_analyses'::regclass) and x.grantee='anon'::regrole")" "$OKSTATE|0"
run "S4 REFERENCES de COLUMNA explícito a authenticated" ok "GRANT REFERENCES (id) ON public.requests TO authenticated; GRANT REFERENCES (request_id) ON public.request_analyses TO authenticated"
res "S4 el REVOKE REFERENCES de tabla elimina también el de columna" "$LAST_STATE" "$OKSTATE"
run "S5 REFERENCES de COLUMNA a PUBLIC" aborta "GRANT REFERENCES (id) ON public.requests TO PUBLIC"
run "S6 privilegio de tabla heredado por anon de otro rol" aborta "CREATE ROLE z_heredado NOLOGIN; GRANT SELECT ON public.request_analyses TO z_heredado; GRANT z_heredado TO anon"
run "S7 TRUNCATE heredado por authenticated de otro rol" aborta "CREATE ROLE z_heredado2 NOLOGIN; GRANT TRUNCATE ON public.requests TO z_heredado2; GRANT z_heredado2 TO authenticated"
run "S8 REFERENCES de COLUMNA heredado SOLO por authenticated de otro rol" aborta "CREATE ROLE z_heredado3 NOLOGIN; GRANT REFERENCES (id) ON public.requests TO z_heredado3; GRANT z_heredado3 TO authenticated"
run "S9 secuencia concedida a PUBLIC" aborta "GRANT USAGE ON SEQUENCE public.email_outbox_id_seq TO PUBLIC"
run "S10 secuencia heredada por authenticated de otro rol" aborta "CREATE ROLE z_heredado4 NOLOGIN; GRANT UPDATE ON SEQUENCE public.notifications_id_seq TO z_heredado4; GRANT z_heredado4 TO authenticated"
run "S11 TRUNCATE concedido a anon por OTRO concedente (grantor ≠ postgres)" aborta "CREATE ROLE z_otro NOLOGIN; GRANT ALL ON public.requests TO z_otro WITH GRANT OPTION; SET ROLE z_otro; GRANT TRUNCATE ON public.requests TO anon; RESET ROLE"
run "S12 authenticated sin un permiso necesario" aborta "REVOKE INSERT ON public.request_analyses FROM authenticated"
if [ $PG17 = t ]; then
  run "S13 (PG17) MAINTAIN concedido a PUBLIC" aborta "GRANT MAINTAIN ON public.request_analyses TO PUBLIC"
fi
run "S14 sin ON_ERROR_STOP (sigue tras el error: COMMIT pasa a ROLLBACK)" aborta "GRANT SELECT ON public.requests TO PUBLIC" nostop
run "S15 todo el script en una sola petición, como un editor SQL" aborta "GRANT SELECT ON public.requests TO PUBLIC" single
run "S16 una sola petición, caso correcto" ok "" single
res "S16 estado final correcto" "$LAST_STATE" "$OKSTATE"
echo "  → $pass correctas, $fail fallidas"
echo "fallos: $fail"
psql -d postgres -X -q -c "DROP DATABASE IF EXISTS z_case18" -c "DROP DATABASE IF EXISTS z_tpl18"
for r in z_heredado z_heredado2 z_heredado3 z_heredado4 z_otro; do psql -d postgres -X -q -c "DROP ROLE IF EXISTS $r" 2>/dev/null; done
[ $fail -eq 0 ]
