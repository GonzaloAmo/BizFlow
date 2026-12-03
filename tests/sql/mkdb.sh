#!/bin/bash
# Uso: mkdb.sh <base> <fichero.sql>...  -> crea la base de datos de prueba desde cero y aplica los SQL en orden
set -eo pipefail
source "$(dirname "$0")/env.sh"
DB=$1; shift
P="psql -v ON_ERROR_STOP=1 -q"
$P -d postgres -c "DROP DATABASE IF EXISTS $DB" -c "CREATE DATABASE $DB"
$P -d "$DB" -f "$TESTDIR/pre.sql"   # simula el esquema auth y los roles de Supabase
for f in "$@"; do echo "-- aplicando $f"; $P -d "$DB" -f "$f" 2>&1 | { grep -v NOTICE || true; }; done
