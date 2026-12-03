-- Pruebas de 07-09 contra PostgreSQL real (roles anon/authenticated/service_role simulados)
\set ON_ERROR_STOP on
SET client_min_messages = warning;
CREATE SCHEMA IF NOT EXISTS t;
DROP TABLE IF EXISTS t.results; CREATE TABLE t.results(n serial, name text, ok boolean, detail text);
GRANT USAGE ON SCHEMA t TO PUBLIC;
CREATE OR REPLACE FUNCTION t.chk(p_name text, p_ok boolean, p_detail text DEFAULT NULL) RETURNS void
LANGUAGE sql SECURITY DEFINER AS $$ INSERT INTO t.results(name, ok, detail) VALUES (p_name, coalesce(p_ok,false), p_detail) $$;
-- Ejecuta SQL y devuelve el SQLSTATE|mensaje si falla (NULL si va bien)
CREATE OR REPLACE FUNCTION t.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN EXECUTE p_sql; RETURN NULL; EXCEPTION WHEN OTHERS THEN RETURN SQLSTATE || '|' || SQLERRM; END $$;
CREATE OR REPLACE FUNCTION t.as_user(u uuid) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('request.jwt.claim.sub', u::text, false); EXECUTE 'RESET ROLE'; EXECUTE 'SET ROLE authenticated'; END $$;
CREATE OR REPLACE FUNCTION t.as_anon() RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('request.jwt.claim.sub', '', false); EXECUTE 'RESET ROLE'; EXECUTE 'SET ROLE anon'; END $$;
CREATE OR REPLACE FUNCTION t.as_service() RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('request.jwt.claim.sub', '', false); EXECUTE 'RESET ROLE'; EXECUTE 'SET ROLE service_role'; END $$;
-- M-07: rol de n8n (único que reclama la cola junto con el propietario)
CREATE OR REPLACE FUNCTION t.as_n8n() RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM set_config('request.jwt.claim.sub', '', false); EXECUTE 'RESET ROLE'; EXECUTE 'SET ROLE bizflow_n8n'; END $$;
GRANT USAGE ON SCHEMA t TO anon, authenticated, service_role;
GRANT SELECT ON t.results TO PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA t TO PUBLIC;
DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='bizflow_n8n') THEN GRANT USAGE ON SCHEMA t TO bizflow_n8n; GRANT SELECT ON t.results TO bizflow_n8n; END IF; END $$;

CREATE OR REPLACE FUNCTION t.cnt(p_sql text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE n bigint; BEGIN EXECUTE p_sql; GET DIAGNOSTICS n = ROW_COUNT; RETURN n; END $$;
GRANT EXECUTE ON FUNCTION t.cnt(text) TO PUBLIC;
-- M-07 (SQL 16): la URL de los enlaces la fija la plataforma; las pruebas usan esta por defecto
DO $$ BEGIN
  IF to_regprocedure('private.platform_set_public_base_url(text)') IS NOT NULL THEN
    PERFORM private.platform_set_public_base_url('https://bizflow.example');
  END IF;
END $$;
\o /dev/null
