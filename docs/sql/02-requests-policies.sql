-- =====================================================
-- BIZFLOW - Políticas de seguridad RLS
-- =====================================================

-- Activar Row Level Security.
ALTER TABLE public.requests ENABLE ROW LEVEL SECURITY;

-- Eliminar políticas anteriores para permitir
-- ejecutar este script nuevamente.
DROP POLICY IF EXISTS "Users can view their own requests"
ON public.requests;

DROP POLICY IF EXISTS "Users can insert their own requests"
ON public.requests;

DROP POLICY IF EXISTS "Users can update their own requests"
ON public.requests;

DROP POLICY IF EXISTS "Users can delete their own requests"
ON public.requests;

-- SELECT: consultar únicamente solicitudes propias.
CREATE POLICY "Users can view their own requests"
ON public.requests
FOR SELECT
TO authenticated
USING (auth.uid() = user_id);

-- INSERT: crear solicitudes asociadas al usuario autenticado.
CREATE POLICY "Users can insert their own requests"
ON public.requests
FOR INSERT
TO authenticated
WITH CHECK (auth.uid() = user_id);

-- UPDATE: modificar únicamente solicitudes propias.
CREATE POLICY "Users can update their own requests"
ON public.requests
FOR UPDATE
TO authenticated
USING (auth.uid() = user_id)
WITH CHECK (auth.uid() = user_id);

-- DELETE: eliminar únicamente solicitudes propias.
CREATE POLICY "Users can delete their own requests"
ON public.requests
FOR DELETE
TO authenticated
USING (auth.uid() = user_id);