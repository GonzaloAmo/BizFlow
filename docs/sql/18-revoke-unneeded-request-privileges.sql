-- =====================================================================
-- BIZFLOW - 18: retirar privilegios innecesarios de anon y authenticated
--               (requests, request_analyses y seis secuencias de identidad)
-- =====================================================================
-- Ejecutar DESPUÉS de 01–17. Se puede repetir (idempotente): revocar un privilegio que ya no
-- existe no hace nada. Funciona en PostgreSQL 15, 16 y 17.
--
-- Causa: en Supabase, los privilegios por defecto del esquema public conceden ALL a anon,
-- authenticated y service_role sobre toda tabla y secuencia que crea el rol postgres:
--   ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES    TO anon, authenticated, service_role;
--   ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO anon, authenticated, service_role;
-- En tablas, ALL = SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER y, desde
-- PostgreSQL 17, también MAINTAIN (VACUUM, ANALYZE, REINDEX, LOCK TABLE…), que NO aparece en
-- information_schema.role_table_grants. En secuencias, ALL = USAGE, SELECT, UPDATE.
-- Las tablas de 07–17 hacen REVOKE ALL al crearse; las de 01 (requests) y 05 (request_analyses)
-- no, y sus secuencias de identidad tampoco se revocaron.
--
-- Qué retira:
--   1. requests y request_analyses, anon: TODO. Ningún visitante anónimo accede a ellas: la
--      aplicación las usa tras iniciar sesión (authenticated), analyze-request usa el token del
--      usuario y public-booking solo llama a funciones public_* con service_role.
--   2. requests y request_analyses, authenticated: TRUNCATE, TRIGGER, REFERENCES y (PG 17) MAINTAIN.
--   3. Seis secuencias de identidad (ai_usage, appointment_history, email_outbox, notifications,
--      privacy_log, public_rate_events), anon y authenticated: USAGE, SELECT, UPDATE. Son
--      columnas GENERATED ALWAYS AS IDENTITY: insertar no exige permisos sobre la secuencia, y en
--      esas tablas solo insertan funciones SECURITY DEFINER propiedad de postgres. Nadie usa
--      nextval/currval/lastval/setval.
-- Qué NO toca:
--   * SELECT, INSERT, UPDATE, DELETE de authenticated en requests y request_analyses (los usa la
--     aplicación, filtrados por RLS);
--   * las políticas RLS ni el estado de RLS;
--   * service_role (ni en tablas ni en secuencias);
--   * ninguna otra tabla, secuencia o función.
-- =====================================================================

BEGIN;

-- 1. anon: sin ningún privilegio directo sobre las dos tablas (incluye MAINTAIN en PG 17)
REVOKE ALL ON TABLE public.requests, public.request_analyses FROM anon;

-- 2. authenticated: solo lo que no necesita (conserva SELECT, INSERT, UPDATE, DELETE)
REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLE public.requests, public.request_analyses FROM authenticated;

DO $$
DECLARE
    v_pg17   BOOLEAN := current_setting('server_version_num')::INTEGER >= 170000;
    v_tables TEXT[]  := ARRAY['public.requests', 'public.request_analyses'];
    v_seq_tables TEXT[] := ARRAY['ai_usage', 'appointment_history', 'email_outbox',
                                 'notifications', 'privacy_log', 'public_rate_events'];
    v_seq    TEXT;
    v_t      TEXT;
    v_p      TEXT;
    v_r      TEXT;
    v_bad    TEXT[] := '{}';
BEGIN
    -- 2 (PG 17). MAINTAIN no existe antes de la versión 17
    IF v_pg17 THEN
        EXECUTE 'REVOKE MAINTAIN ON TABLE public.requests, public.request_analyses FROM authenticated';
    END IF;

    -- 3. Secuencias de identidad: se localizan por su columna (no por el nombre)
    FOREACH v_t IN ARRAY v_seq_tables LOOP
        v_seq := pg_get_serial_sequence('public.' || v_t, 'id');
        IF v_seq IS NULL THEN
            RAISE EXCEPTION 'No se encuentra la secuencia de public.%.id: ¿se han ejecutado 01–17?', v_t;
        END IF;
        EXECUTE format('REVOKE ALL ON SEQUENCE %s FROM anon, authenticated', v_seq);
    END LOOP;

    -- Comprobaciones con has_*_privilege (privilegio efectivo, incluido lo heredado de PUBLIC o
    -- de otros roles y lo concedido por otros concedentes; information_schema no muestra MAINTAIN).
    -- has_table_privilege solo ve privilegios de tabla; los de columna se comprueban con
    -- has_any_column_privilege. Si algo falla, RAISE aborta la transacción y no queda nada aplicado.
    FOREACH v_t IN ARRAY v_tables LOOP
        FOREACH v_p IN ARRAY ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']
                             || CASE WHEN v_pg17 THEN ARRAY['MAINTAIN'] ELSE '{}'::TEXT[] END LOOP
            IF has_table_privilege('anon', v_t, v_p) THEN
                v_bad := v_bad || format('anon conserva %s en %s', v_p, v_t);
            END IF;
            IF v_p IN ('TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN') AND has_table_privilege('authenticated', v_t, v_p) THEN
                v_bad := v_bad || format('authenticated conserva %s en %s', v_p, v_t);
            END IF;
            -- Lo que la aplicación necesita debe seguir intacto
            IF v_p IN ('SELECT', 'INSERT', 'UPDATE', 'DELETE') AND NOT has_table_privilege('authenticated', v_t, v_p) THEN
                v_bad := v_bad || format('authenticated ha perdido %s en %s (necesario)', v_p, v_t);
            END IF;
        END LOOP;
        IF has_any_column_privilege('anon', v_t, 'SELECT, INSERT, UPDATE, REFERENCES') THEN
            v_bad := v_bad || format('anon conserva permisos de columna en %s', v_t);
        END IF;
        -- REFERENCES también existe a nivel de columna: has_table_privilege no lo ve
        IF has_any_column_privilege('authenticated', v_t, 'REFERENCES') THEN
            v_bad := v_bad || format('authenticated conserva REFERENCES (de tabla o de columna) en %s', v_t);
        END IF;
    END LOOP;
    FOREACH v_t IN ARRAY v_seq_tables LOOP
        v_seq := pg_get_serial_sequence('public.' || v_t, 'id');
        FOREACH v_r IN ARRAY ARRAY['anon', 'authenticated'] LOOP
            IF has_sequence_privilege(v_r, v_seq, 'USAGE, SELECT, UPDATE') THEN
                v_bad := v_bad || format('%s conserva permisos en la secuencia %s', v_r, v_seq);
            END IF;
        END LOOP;
    END LOOP;

    IF cardinality(v_bad) > 0 THEN
        RAISE EXCEPTION 'Migración 18 incompleta: %. Si un permiso lo concedió otro rol (grantor), revísalo con: select relname, relacl from pg_class where relname in (''requests'',''request_analyses'');',
            array_to_string(v_bad, '; ');
    END IF;
END;
$$;

COMMIT;
