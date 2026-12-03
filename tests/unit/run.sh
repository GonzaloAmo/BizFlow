#!/bin/bash
# Pruebas unitarias (Node 22+). email.test.mjs consulta además PostgreSQL local (base z_t_security,
# la crea tests/sql/run_all.sh). Ver tests/README.md.
cd "$(dirname "$0")"
status=0
for t in email public_booking n8n_correo pagination analyze_request branding; do
  echo "== $t"
  out=$(node --experimental-transform-types --no-warnings "$t.test.mjs" 2>/dev/null) || status=1
  echo "$out" | grep -E "^FAIL|^[0-9]+ / [0-9]+"
done
exit $status
