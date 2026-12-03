#!/bin/bash
# Ejecuta todas las pruebas SQL (cada una sobre una base nueva y desechable) y muestra el recuento.
source "$(dirname "$0")/env.sh"
for t in t_core t_notify t_public t_hours t_storage t_security t_block2 t_block3 t_block4; do
  if [ "$t" = "t_storage" ]; then   # esta prueba simula además el esquema `storage` de Supabase
    "$TESTDIR/mkdb.sh" "z_$t" "$TESTDIR/storage_mock.sql" $(ls "$SQLDIR"/*.sql | sort) > /dev/null 2>&1
  else
    "$TESTDIR/apply.sh" "z_$t" > /dev/null 2>&1
  fi || { echo "No se pudo preparar la base para $t"; exit 1; }
  echo "== $t"
  (cd "$TESTDIR" && psql -d "z_$t" -X -q -f "$t.sql") 2>&1 | grep -A2 -E "^ *pass|ERROR" | grep -v "^--"; echo "   (más abajo: lista de fallos; vacía = todo correcto)"
done

echo "== t_concurrency (recordatorios en paralelo, M-02)"; "$TESTDIR/t_concurrency.sh"
echo "== t_migrate (datos antiguos e idempotencia)"; "$TESTDIR/t_migrate.sh"
echo "== t_migrate15 (migración 15 sobre datos antiguos, idempotencia y aislamiento)"; "$TESTDIR/t_migrate15.sh"
echo "== t_m07_login (conexión real de los roles de n8n, M-07)"; "$TESTDIR/t_m07_login.sh"
echo "== t_migrate16 (migración 16 sobre datos antiguos e idempotencia)"; "$TESTDIR/t_migrate16.sh"
echo "== t_block4_conc (B-06 y B-10: concurrencia real)"; "$TESTDIR/t_block4_conc.sh"
echo "== t_block4_bucket (B-09: bucket privado previo)"; "$TESTDIR/t_block4_bucket.sh"
echo "== t_migrate17 (migración 17 sobre datos antiguos e idempotencia)"; "$TESTDIR/t_migrate17.sh"
echo "== t_grants (migración 18: permisos de requests/request_analyses con los privilegios por defecto de Supabase)"; "$TESTDIR/t_grants.sh"
echo "== t_grants_casos (migración 18: PUBLIC, columnas, herencia, otro concedente y reversión)"; "$TESTDIR/t_grants_casos.sh"
