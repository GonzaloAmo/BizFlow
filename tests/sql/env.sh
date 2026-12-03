# Variables comunes de las pruebas SQL. Ajusta PGHOST/PGPORT/PGUSER a tu PostgreSQL LOCAL DE PRUEBAS.
# NUNCA apuntes estas pruebas a tu proyecto de Supabase: crean y borran bases de datos.
export PGHOST="${PGHOST:-/tmp/pgt}"
export PGPORT="${PGPORT:-5499}"
export PGUSER="${PGUSER:-postgres}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SQLDIR="$HERE/../../docs/sql"
export TESTDIR="$HERE"
