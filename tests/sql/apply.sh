#!/bin/bash
# Uso: apply.sh <base>  -> base de datos nueva con docs/sql/*.sql (01..18)
source "$(dirname "$0")/env.sh"
DB=$1
exec "$TESTDIR/mkdb.sh" "$DB" $(ls "$SQLDIR"/*.sql | sort)
