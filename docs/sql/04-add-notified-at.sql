-- =====================================================
-- BIZFLOW - Campo de control de notificaciones
-- =====================================================

-- Añadir el campo que registra cuándo se notificó
-- una solicitud mediante n8n y Gmail.

ALTER TABLE public.requests
ADD COLUMN IF NOT EXISTS notified_at TIMESTAMPTZ DEFAULT NULL;

-- Las solicitudes existentes no se consideran
-- pendientes de notificación en la configuración inicial.
--
-- Ejecutar únicamente si se quiere inicializar
-- el estado de las solicitudes existentes.

-- UPDATE public.requests
-- SET notified_at = NOW()
-- WHERE notified_at IS NULL;