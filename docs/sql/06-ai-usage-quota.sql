-- =====================================================
-- BIZFLOW - Cuota de análisis con IA por usuario
-- =====================================================

-- PROPUESTA (la solución más sencilla y segura para un MVP)
--
-- La Edge Function analyze-request llama a consume_ai_quota() antes de
-- contactar con Gemini. La función registra el uso del usuario autenticado
-- y devuelve FALSE si ha superado el límite:
--
--   * 5 análisis por minuto.
--   * 30 análisis cada 24 horas.
--
-- Para cambiar los límites, modifica las constantes v_per_minute y
-- v_per_day y vuelve a ejecutar este script.
--
-- Por qué una tabla + RPC y no contar filas de request_analyses:
-- el usuario puede borrar sus propios análisis (policy ALL), así que
-- contarlos permitiría saltarse el límite. La tabla ai_usage no tiene
-- ninguna policy ni GRANT para los roles de la API: solo la escribe la
-- función SECURITY DEFINER, y el usuario no puede leerla ni modificarla.
--
-- La función usa auth.uid(): el usuario sale del token, nunca de un
-- parámetro. Si alguien la llama a mano, solo consume su propia cuota.
--
-- Este script es idempotente. NO se ha ejecutado en ningún proyecto:
-- ejecútalo tú en el SQL Editor de Supabase ANTES de desplegar la
-- nueva versión de la Edge Function.

CREATE TABLE IF NOT EXISTS public.ai_usage (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    user_id UUID NOT NULL
        REFERENCES auth.users(id)
        ON DELETE CASCADE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS ai_usage_user_id_created_at_idx
ON public.ai_usage(user_id, created_at DESC);

-- RLS activado y SIN policies: ningún rol de la API puede acceder.
ALTER TABLE public.ai_usage ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.ai_usage FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.consume_ai_quota()
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user       UUID := auth.uid();
    v_per_minute CONSTANT INTEGER := 5;
    v_per_day    CONSTANT INTEGER := 30;
    v_minute     INTEGER;
    v_day        INTEGER;
BEGIN
    -- Sin usuario autenticado no hay cuota.
    IF v_user IS NULL THEN
        RETURN FALSE;
    END IF;

    -- Serializa las llamadas simultáneas del mismo usuario
    -- para que no puedan superar el límite en paralelo.
    PERFORM pg_advisory_xact_lock(hashtextextended(v_user::text, 0));

    -- Limpieza: el histórico solo se necesita 24 horas.
    DELETE FROM public.ai_usage
    WHERE user_id = v_user
      AND created_at < NOW() - INTERVAL '7 days';

    SELECT
        COUNT(*) FILTER (WHERE created_at > NOW() - INTERVAL '1 minute'),
        COUNT(*)
    INTO v_minute, v_day
    FROM public.ai_usage
    WHERE user_id = v_user
      AND created_at > NOW() - INTERVAL '24 hours';

    IF v_minute >= v_per_minute OR v_day >= v_per_day THEN
        RETURN FALSE;
    END IF;

    INSERT INTO public.ai_usage (user_id) VALUES (v_user);
    RETURN TRUE;
END;
$$;

-- Solo los usuarios autenticados pueden ejecutarla (nunca anon).
REVOKE ALL ON FUNCTION public.consume_ai_quota() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_ai_quota() TO authenticated;
