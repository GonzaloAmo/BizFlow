-- =====================================================
-- BIZFLOW - Creación de la tabla de solicitudes
-- =====================================================

CREATE TABLE IF NOT EXISTS public.requests (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

    user_id UUID NOT NULL
        REFERENCES auth.users(id)
        ON DELETE CASCADE,

    first_name TEXT NOT NULL,
    last_name TEXT NOT NULL,
    email TEXT NOT NULL,
    phone TEXT,

    service TEXT NOT NULL,
    message TEXT,

    status TEXT NOT NULL DEFAULT 'Pendiente'
        CHECK (status IN ('Pendiente', 'Contactado', 'Cerrado')),

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Índice para facilitar las consultas por usuario.
CREATE INDEX IF NOT EXISTS requests_user_id_idx
ON public.requests(user_id);