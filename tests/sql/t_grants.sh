#!/bin/bash
# Migración 18: privilegios sobrantes de anon/authenticated (requests, request_analyses y seis
# secuencias de identidad), con los privilegios por defecto de Supabase simulados (pre.sql).
#   1) Reproduce el hallazgo con 01–17.
#   2) Aplica 18 dos veces sobre datos existentes, y también sobre el estado de TEST corregido a mano.
#   3) Comprueba lo retirado, lo conservado (authenticated, service_role), RLS sin cambios y los
#      invariantes globales del esquema public.
#   4) Prueba las operaciones normales de solicitudes y análisis con dos clínicas.
# Funciona con PostgreSQL 15, 16 y 17 (MAINTAIN solo existe desde 17).
source "$(dirname "$0")/env.sh"
SQL="$SQLDIR"
M18="$SQL/18-revoke-unneeded-request-privileges.sql"
fails=0
chk() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: obtenido '$2', esperado '$3'"; fails=$((fails+1)); fi; }

build() {  # base nueva con 01–17 y datos
  "$TESTDIR/mkdb.sh" "$1" $(ls $SQL/*.sql | sort | awk -F/ '$NF < "18"') >/dev/null 2>&1 || { echo "FALLO preparando 01-17"; exit 1; }
  (cd "$TESTDIR" && psql -d "$1" -X -q -v ON_ERROR_STOP=1 -f t_grants_seed.sql) >/dev/null || { echo "FALLO en los datos"; exit 1; }
}
build z_grants
P="psql -d z_grants -X -q -v ON_ERROR_STOP=1"
Q() { $P -At -c "$1"; }
PG17=$(Q "select current_setting('server_version_num')::int >= 170000")
echo "PostgreSQL $(Q "show server_version")"

TABLE_PRIVS="'SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER'"
[ "$PG17" = "t" ] && TABLE_PRIVS="$TABLE_PRIVS,'MAINTAIN'"
# Privilegios efectivos (has_*_privilege: incluye MAINTAIN y lo heredado de PUBLIC)
EFFECTIVE="select coalesce(string_agg(r||':'||t||':'||p, ',' order by r, t, p), '')
  from unnest(array['anon','authenticated']) r, unnest(array['public.requests','public.request_analyses']) t, unnest(array[$TABLE_PRIVS]) p
  where has_table_privilege(r, t, p)"
SEQS="select coalesce(string_agg(r||':'||c.relname, ',' order by r, c.relname), '') from pg_class c, unnest(array['anon','authenticated']) r
  where c.relkind='S' and c.relnamespace='public'::regnamespace and has_sequence_privilege(r, c.oid, 'USAGE, SELECT, UPDATE')"
SERVICE_ACL="select string_agg(c.relname||'='||a.privilege_type, ',' order by c.relname, a.privilege_type)
  from pg_class c, aclexplode(c.relacl) a where c.relnamespace='public'::regnamespace and a.grantee='service_role'::regrole"
POLICIES="select md5(string_agg(tablename||policyname||roles::text||cmd||coalesce(qual,'')||coalesce(with_check,''), '|' order by tablename, policyname)) from pg_policies where schemaname='public'"
AUTH_CRUD="select string_agg(t||'.'||p||'='||has_table_privilege('authenticated', t, p), ',' order by t, p)
  from unnest(array['public.requests','public.request_analyses']) t, unnest(array['SELECT','INSERT','UPDATE','DELETE']) p"

# --- 1) Reproducción
EXP_AUTH="authenticated:public.request_analyses:DELETE,authenticated:public.request_analyses:INSERT"
chk "reproducción: anon tiene los 7 privilegios de tabla en las dos tablas$([ "$PG17" = t ] && echo ' (+ MAINTAIN en PG 17)')" \
  "$(Q "$EFFECTIVE" | tr ',' '\n' | grep -c '^anon:')" "$([ "$PG17" = t ] && echo 16 || echo 14)"
chk "reproducción: authenticated tiene TRUNCATE/TRIGGER/REFERENCES$([ "$PG17" = t ] && echo '/MAINTAIN') en las dos tablas" \
  "$(Q "$EFFECTIVE" | tr ',' '\n' | grep '^authenticated:' | grep -cE ':(TRUNCATE|TRIGGER|REFERENCES|MAINTAIN)$')" "$([ "$PG17" = t ] && echo 8 || echo 6)"
chk "reproducción: anon y authenticated tienen USAGE/SELECT/UPDATE en las 6 secuencias" "$(Q "$SEQS" | tr ',' '\n' | grep -c .)" "12"
chk "reproducción: information_schema muestra 12 (TRUNCATE/TRIGGER/REFERENCES) y nunca MAINTAIN" \
  "$(Q "select count(*) filter (where privilege_type in ('TRUNCATE','TRIGGER','REFERENCES'))||'/'||count(*) filter (where privilege_type='MAINTAIN') from information_schema.role_table_grants where table_schema='public' and grantee in ('anon','authenticated')")" "12/0"

POL_BEFORE=$(Q "$POLICIES"); CRUD_BEFORE=$(Q "$AUTH_CRUD"); SVC_BEFORE=$(Q "$SERVICE_ACL")
ROWS_BEFORE=$(Q "select (select count(*) from requests)||'/'||(select count(*) from request_analyses)")
RLS_BEFORE=$(Q "select string_agg(relname||'='||relrowsecurity, ',' order by relname) from pg_class where relnamespace='public'::regnamespace and relkind='r'")
OTHER_BEFORE=$(Q "select md5(string_agg(c.relname||coalesce(c.relacl::text,''), '|' order by c.relname)) from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in ('r','S') and c.relname not in ('requests','request_analyses','ai_usage_id_seq','appointment_history_id_seq','email_outbox_id_seq','notifications_id_seq','privacy_log_id_seq','public_rate_events_id_seq')")
FUNCS_BEFORE=$(Q "select md5(string_agg(p.oid::regprocedure::text||coalesce(p.proacl::text,''), '|' order by p.oid::regprocedure::text)) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)")

# --- 2) Migración 18, dos veces
for i in 1 2; do OUT=$($P -f $M18 2>&1 | grep -v NOTICE); [ -n "$OUT" ] && { echo "$OUT"; fails=$((fails+1)); }; echo "== 18 aplicada (vez $i)"; done

# --- 3) Resultado
chk "anon: ningún privilegio en requests ni request_analyses; authenticated: sin TRUNCATE/TRIGGER/REFERENCES/MAINTAIN" \
  "$(Q "$EFFECTIVE")" "authenticated:public.request_analyses:DELETE,authenticated:public.request_analyses:INSERT,authenticated:public.request_analyses:SELECT,authenticated:public.request_analyses:UPDATE,authenticated:public.requests:DELETE,authenticated:public.requests:INSERT,authenticated:public.requests:SELECT,authenticated:public.requests:UPDATE"
chk "authenticated conserva SELECT, INSERT, UPDATE y DELETE en las dos tablas" "$(Q "$AUTH_CRUD")" "$CRUD_BEFORE"
chk "  (y son todos true)" "$(Q "$AUTH_CRUD" | grep -c false)" "0"
chk "anon y authenticated sin permisos en ninguna secuencia de public" "$(Q "$SEQS")" ""
chk "service_role: privilegios idénticos en todas las tablas y secuencias" "$(Q "$SERVICE_ACL")" "$SVC_BEFORE"
chk "las políticas RLS no cambian" "$(Q "$POLICIES")" "$POL_BEFORE"
chk "RLS activado igual que antes en todas las tablas" "$(Q "select string_agg(relname||'='||relrowsecurity, ',' order by relname) from pg_class where relnamespace='public'::regnamespace and relkind='r'")" "$RLS_BEFORE"
chk "el resto de tablas y secuencias no cambia" "$(Q "select md5(string_agg(c.relname||coalesce(c.relacl::text,''), '|' order by c.relname)) from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in ('r','S') and c.relname not in ('requests','request_analyses','ai_usage_id_seq','appointment_history_id_seq','email_outbox_id_seq','notifications_id_seq','privacy_log_id_seq','public_rate_events_id_seq')")" "$OTHER_BEFORE"
chk "las funciones y sus permisos no cambian" "$(Q "select md5(string_agg(p.oid::regprocedure::text||coalesce(p.proacl::text,''), '|' order by p.oid::regprocedure::text)) from pg_proc p where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)")" "$FUNCS_BEFORE"
chk "los datos existentes se conservan" "$(Q "select (select count(*) from requests)||'/'||(select count(*) from request_analyses)")" "$ROWS_BEFORE"
chk "invariante: anon no tiene ningún privilegio en ninguna tabla de public" \
  "$(Q "select count(*) from pg_class c, unnest(array[$TABLE_PRIVS]) p where c.relnamespace='public'::regnamespace and c.relkind='r' and has_table_privilege('anon', c.oid, p)")" "0"
chk "invariante: ninguna tabla de public da TRUNCATE/TRIGGER/REFERENCES$([ "$PG17" = t ] && echo '/MAINTAIN') a authenticated" \
  "$(Q "select coalesce(string_agg(c.relname||':'||p, ','), '') from pg_class c, unnest(array['TRUNCATE','TRIGGER','REFERENCES'$([ "$PG17" = t ] && echo ",'MAINTAIN'")]) p where c.relnamespace='public'::regnamespace and c.relkind='r' and has_table_privilege('authenticated', c.oid, p)")" ""
chk "anon: TRUNCATE, SELECT y DELETE rechazados" \
  "$(Q "set role anon; truncate public.requests" 2>&1 | grep -c 'permission denied')$(Q "set role anon; select 1 from public.requests" 2>&1 | grep -c 'permission denied')$(Q "set role anon; delete from public.request_analyses" 2>&1 | grep -c 'permission denied')" "111"
chk "authenticated: TRUNCATE rechazado" "$(Q "set role authenticated; truncate public.request_analyses" 2>&1 | grep -c 'permission denied')" "1"
if [ "$PG17" = "t" ]; then
  # ANALYZE/VACUUM exigen MAINTAIN (o ser propietario). LOCK TABLE sigue permitido con UPDATE/DELETE, que se conservan.
  chk "PG 17: authenticated ya no puede ANALYZE/VACUUM las dos tablas (MAINTAIN)" \
    "$(Q "set role authenticated; analyze public.requests; analyze public.request_analyses" 2>&1 | grep -c 'permission denied')" "2"
fi

# --- 2 bis) Sobre el estado de TEST corregido a mano (REVOKE manual del 3 de diciembre)
build z_grants_manual
PM="psql -d z_grants_manual -X -q -v ON_ERROR_STOP=1"
$PM -c "REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLE public.requests, public.request_analyses FROM anon, authenticated;" >/dev/null
OUT=$($PM -f $M18 2>&1 | grep -v NOTICE)
chk "18 sobre una base ya corregida a mano: se aplica sin errores" "$OUT" ""
chk "  y deja el mismo resultado" "$(psql -d z_grants_manual -X -At -c "$EFFECTIVE")|$(psql -d z_grants_manual -X -At -c "$SEQS")" "$(Q "$EFFECTIVE")|$(Q "$SEQS")"

# --- 2 ter) El bloque de comprobación detecta un permiso que quede (p. ej. vía PUBLIC)
$PM -c "GRANT SELECT ON public.requests TO PUBLIC" >/dev/null
chk "el bloque DO falla si anon conserva un permiso (aquí heredado de PUBLIC)" "$($PM -f $M18 2>&1 | grep -c 'anon conserva SELECT en public.requests')" "1"
$PM -c "REVOKE SELECT ON public.requests FROM PUBLIC" >/dev/null
$PM -c "REVOKE INSERT ON public.request_analyses FROM authenticated" >/dev/null
chk "el bloque DO falla si authenticated pierde un permiso necesario" "$($PM -f $M18 2>&1 | grep -c 'authenticated ha perdido INSERT en public.request_analyses')" "1"
chk "  y en ese caso no aplica nada (transacción deshecha)" "$(psql -d z_grants_manual -X -At -c "select has_table_privilege('authenticated','public.request_analyses','INSERT')")" "f"

# --- 4) Operaciones normales (como en la aplicación y en analyze-request) con dos clínicas
OPS=$(cd "$TESTDIR" && $P -f t_grants_ops.sql 2>&1)
echo "$OPS" | grep -E "^ *(PASS|FAIL)" | sed 's/^ *//'
fails=$((fails + $(echo "$OPS" | grep -cE "^ *FAIL") + $(echo "$OPS" | grep -c ERROR)))
[ "$(echo "$OPS" | grep -cE "^ *PASS")" -gt 0 ] || { echo "FAIL no se ejecutaron las operaciones"; fails=$((fails+1)); }
echo "fallos: $fails"
[ $fails -eq 0 ]
