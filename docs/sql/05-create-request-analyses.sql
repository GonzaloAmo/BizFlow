-- =====================================================
-- BIZFLOW - Tabla de análisis de solicitudes con IA
-- =====================================================

-- Requiere haber ejecutado antes 01-create-requests-table.sql,
-- porque request_analyses referencia a public.requests.
--
-- Este script documenta la configuración que ya existe en el
-- proyecto de Supabase. Se puede ejecutar varias veces sin
-- duplicar objetos.

-- Cada solicitud tiene como máximo un análisis, porque
-- request_id es la clave primaria.
CREATE TABLE IF NOT EXISTS public.request_analyses (
    request_id UUID PRIMARY KEY
        REFERENCES public.requests(id)
        ON DELETE CASCADE,

    user_id UUID NOT NULL
        REFERENCES auth.users(id)
        ON DELETE CASCADE,

    summary TEXT NOT NULL,

    priority TEXT NOT NULL
        CHECK (priority IN ('Baja', 'Media', 'Alta')),

    category TEXT NOT NULL,
    reason TEXT NOT NULL,
    suggested_reply TEXT NOT NULL,

    analyzed_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Índice para facilitar las consultas por usuario.
CREATE INDEX IF NOT EXISTS request_analyses_user_id_idx
ON public.request_analyses(user_id);

-- Activar Row Level Security.
ALTER TABLE public.request_analyses ENABLE ROW LEVEL SECURITY;

-- Eliminar la política anterior para permitir
-- ejecutar este script nuevamente.
DROP POLICY IF EXISTS "Users manage their own request analyses"
ON public.request_analyses;

-- ALL: consultar, crear, modificar y eliminar únicamente
-- análisis propios. Tanto USING como WITH CHECK exigen que:
--   1. El análisis pertenezca al usuario autenticado.
--   2. Exista una solicitud asociada que también sea suya.
CREATE POLICY "Users manage their own request analyses"
ON public.request_analyses
FOR ALL
TO authenticated
USING (
    (auth.uid() = user_id)
    AND EXISTS (
        SELECT 1
        FROM requests r
        WHERE r.id = request_analyses.request_id
          AND r.user_id = auth.uid()
    )
)
WITH CHECK (
    (auth.uid() = user_id)
    AND EXISTS (
        SELECT 1
        FROM requests r
        WHERE r.id = request_analyses.request_id
          AND r.user_id = auth.uid()
    )
);

-- Permitir consultar, crear, modificar y eliminar análisis
-- a usuarios autenticados.
--
-- El acceso continúa protegido por la política RLS.
GRANT SELECT, INSERT, UPDATE, DELETE
ON public.request_analyses
TO authenticated;
