#!/bin/bash
# B-09: un bucket «clinic-branding» que ya existiera como PRIVADO no se vuelve público al ejecutar 12.
source "$(dirname "$0")/env.sh"
"$TESTDIR/mkdb.sh" z_b09 "$TESTDIR/storage_mock.sql" $(ls "$SQLDIR"/*.sql | sort | awk -F/ '$NF < "12"') >/dev/null 2>&1 || { echo "FALLO preparando"; exit 1; }
P="psql -d z_b09 -X -q -At"
$P -c "INSERT INTO storage.buckets(id,name,public) VALUES ('clinic-branding','clinic-branding',FALSE)" >/dev/null
for f in $(ls "$SQLDIR"/*.sql | sort | awk -F/ '$NF >= "12"'); do $P -v ON_ERROR_STOP=1 -f "$f" >/dev/null 2>&1 || { echo "FALLO aplicando $f"; exit 1; }; done
R=$($P -c "select public::text||'/'||file_size_limit from storage.buckets where id='clinic-branding'")
if [ "$R" = "false/2097152" ]; then echo "PASS B-09: el bucket privado previo sigue privado (y recibe el límite de tamaño)"; else echo "FAIL B-09: obtenido $R"; exit 1; fi
