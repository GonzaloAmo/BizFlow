-- =====================================================
-- BIZFLOW - Rol de base de datos para n8n (envío de correos de citas)
-- =====================================================
--
-- El workflow de n8n "BizFlow - Correos de citas" no necesita acceder a las tablas: solo ejecuta
-- dos funciones (claim_email_outbox y mark_email_outbox). Por eso NO debe conectarse con el usuario
-- `postgres`, sino con este rol de privilegios mínimos.
--
-- El script crea el rol SIN contraseña y SIN permiso de login. La contraseña la defines tú, a mano,
-- fuera de este repositorio (paso 2). Nunca escribas una contraseña real en este archivo.
--
-- Paso 1 (este script):  se puede ejecutar varias veces.
-- Paso 2 (a mano, en el SQL Editor, cambiando el texto entre < >):
--     ALTER ROLE bizflow_n8n WITH LOGIN PASSWORD '<contraseña-larga-y-aleatoria>';
--   Después usa ese usuario en la credencial de Postgres de n8n (ver docs/n8n-citas.md).
--   Revoca el acceso en cualquier momento con:  ALTER ROLE bizflow_n8n NOLOGIN;

BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'bizflow_n8n') THEN
        CREATE ROLE bizflow_n8n NOLOGIN NOINHERIT NOBYPASSRLS NOSUPERUSER NOCREATEDB NOCREATEROLE;
    END IF;
END;
$$;

-- Solo puede ver el esquema public y ejecutar las dos funciones; no tiene acceso directo a ninguna tabla
GRANT USAGE ON SCHEMA public TO bizflow_n8n;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM bizflow_n8n;
GRANT EXECUTE ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) TO bizflow_n8n;
GRANT EXECUTE ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) TO bizflow_n8n;

COMMIT;
