-- =====================================================
-- BIZFLOW - Permisos SQL para usuarios autenticados
-- =====================================================

-- Permitir consultar, crear, modificar y eliminar
-- solicitudes a usuarios autenticados.
--
-- El acceso continúa protegido por las políticas RLS.

GRANT SELECT, INSERT, UPDATE, DELETE
ON TABLE public.requests
TO authenticated;