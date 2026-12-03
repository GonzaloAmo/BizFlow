# Pruebas de BizFlow (calendario y clínicas)

Estas pruebas se ejecutan en **local**, contra una base PostgreSQL de pruebas. No usan tu Supabase ni necesitan claves. Qué cubren y qué no: `docs/tests.md`.

## Requisitos

- PostgreSQL 16 (binarios `initdb`, `pg_ctl`, `psql`), con las extensiones `btree_gist` y `pgcrypto`.
- Binario de [PostgREST](https://postgrest.org) accesible (en el PATH o en la variable `POSTGREST_BIN`).
- Para E2E: Node 22+, Python 3 con `playwright` y Chromium instalado.
- No ejecutes esto contra una base de datos con datos reales: `mkdb.sh` y `reset.sh` **recrean la base**.

## SQL

```
bash tests/sql/run_all.sh
```
Valores por defecto en `tests/sql/env.sh` (`PGHOST=/tmp/pgt`, `PGPORT=5499`, base temporal). Crea bases temporales, aplica `docs/sql/01`–`15` y ejecuta los `t_*.sql` (incluidos `t_security.sql` `t_block2.sql`, `t_block3.sql` y `t_block4.sql`, regresión de la auditoría), `t_concurrency.sh` (recordatorios en paralelo), `t_migrate.sh` (datos antiguos e idempotencia) `t_migrate15.sh` (migración 15 sobre datos de 01–14), `t_m07_login.sh` (conexiones reales con los roles de n8n; necesita que el PostgreSQL local acepte conexiones locales sin contraseña, como el de pruebas) `t_migrate16.sh` (migración 16 sobre datos de 01–15), `t_block4_conc.sh` y `t_block4_bucket.sh` (hallazgos bajos), `t_migrate17.sh` (migración 17 sobre datos de 01–16) `t_grants.sh` (migración 18: permisos con los privilegios por defecto de Supabase, que `pre.sql` simula para todas las pruebas) y `t_grants_casos.sh` (casos límite de la 18: `PUBLIC`, columnas, herencia, otro concedente y reversión).

## Unitarias (Node)

```
bash tests/unit/run.sh
```
Prueban la validación de correo en sus cuatro implementaciones (incluida la SQL: necesita la base `z_t_security` que crea `run_all.sh`), el manejador de `public-booking` con un `rpc` y verificadores de CAPTCHA simulados, el código del nodo «Preparar correo» de n8n la lectura paginada del calendario (`src/lib/pagination.ts`, M-05) y el manejador de `analyze-request` con Supabase y Gemini simulados (M-08).

## E2E

1. Reinicia base y PostgREST: `bash tests/e2e/reset.sh`.
2. Arranca la pasarela (`node --experimental-transform-types tests/e2e/server.mjs`) y la app con `VITE_SUPABASE_URL=http://localhost:3200`, una clave publishable ficticia y `VITE_TURNSTILE_SITE_KEY=e2e-site-key`: `npm run dev -- --port 5180`. El test sustituye en el navegador el script de Turnstile por uno falso; la pasarela solo acepta su token `e2e-pass` y usa la cabecera `x-e2e-client-ip` como IP de confianza (nada de esto existe en producción).
3. Ejecuta los guiones **en orden y sobre la misma base** (cada uno usa datos creados por el anterior; no reinicies entre ellos): `cd tests/e2e && python3 t1.py && python3 t2.py … t9.py` (t7 crea 1176 citas de carga y t8 prueba la IA con un Gemini simulado en la pasarela; ambas pueden repetirse solas). `reset.sh` fija además la URL pública de pruebas (`http://localhost:5180`). Los mensajes `errors: [...]` de t2 y t4 son los errores de duplicado provocados a propósito por la prueba.

Los puertos y rutas pueden requerir ajustes en tu máquina (están en `tests/e2e/lib.py` y `common.py`). El secreto JWT que aparece es ficticio y solo vale para este entorno local.
