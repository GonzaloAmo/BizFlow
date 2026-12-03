#!/bin/bash
# Recrea la base de datos de prueba «e2e» y reinicia PostgREST (necesita el binario `postgrest` en el PATH
# o en $POSTGREST_BIN). Ver tests/README.md.
E2E="$(cd "$(dirname "$0")" && pwd)"
source "$E2E/../sql/env.sh"
PGREST="${POSTGREST_BIN:-postgrest}"
pkill -f "$PGREST $E2E/pgrest.conf" 2>/dev/null; sleep 0.5
"$E2E/../sql/apply.sh" e2e > /dev/null 2>&1 || { echo "No se pudo preparar la base e2e"; exit 1; }
# M-07: la URL pública de los enlaces la fija la plataforma (en pruebas, la app local)
psql -d e2e -X -q -c "SELECT private.platform_set_public_base_url('http://localhost:5180')" > /dev/null || exit 1
("$PGREST" "$E2E/pgrest.conf" > "$E2E/pgrest.log" 2>&1 &)
sleep 1.5
