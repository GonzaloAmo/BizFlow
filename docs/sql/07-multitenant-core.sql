-- =====================================================
-- BIZFLOW - 07. Núcleo multiempresa
-- =====================================================
--
-- Crea clinics, clinic_members y clinic_settings, migra los datos
-- existentes (cada usuario con solicitudes recibe su propia clínica
-- como administrador) y sustituye las políticas RLS de requests y
-- request_analyses por políticas basadas en la clínica.
--
-- Requiere haber ejecutado 01-06. Es repetible. NO se ha ejecutado en
-- ningún proyecto: léelo y ejecútalo tú en el SQL Editor de Supabase.
--
-- PRECAUCIÓN: haz una copia de seguridad antes (Database > Backups) o
-- exporta las tablas requests y request_analyses.
--
-- Orden de despliegue: ejecuta este script y DESPUÉS despliega el
-- frontend nuevo. Mientras tanto, el frontend antiguo seguirá
-- funcionando porque un trigger asigna clinic_id automáticamente.

BEGIN;

-- Esquema privado: funciones auxiliares que NO se exponen en la API REST.
CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC;
GRANT USAGE ON SCHEMA private TO authenticated, service_role;

-- -----------------------------------------------------
-- Tablas
-- -----------------------------------------------------

CREATE TABLE IF NOT EXISTS public.clinics (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL CHECK (char_length(btrim(name)) BETWEEN 2 AND 120),
    -- Parte de la URL pública: /reservas/<slug>
    slug TEXT NOT NULL UNIQUE
        CHECK (slug ~ '^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$'),
    timezone TEXT NOT NULL DEFAULT 'Europe/Madrid',
    contact_email TEXT CHECK (char_length(contact_email) <= 254),
    contact_phone TEXT CHECK (char_length(contact_phone) <= 30),
    address TEXT CHECK (char_length(address) <= 250),
    description TEXT CHECK (char_length(description) <= 1000),
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.clinic_members (
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    -- admin: acceso completo | receptionist: clientes, solicitudes y citas
    -- professional: solo su agenda (se enlazará con professionals en 08)
    role TEXT NOT NULL CHECK (role IN ('admin', 'receptionist', 'professional')),
    professional_id UUID,
    active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (clinic_id, user_id)
);

CREATE INDEX IF NOT EXISTS clinic_members_user_id_idx
ON public.clinic_members(user_id);

CREATE TABLE IF NOT EXISTS public.clinic_settings (
    clinic_id UUID PRIMARY KEY REFERENCES public.clinics(id) ON DELETE CASCADE,
    notification_email TEXT CHECK (char_length(notification_email) <= 254),
    -- Margen de preparación entre citas: bloquea disponibilidad, no altera la duración
    slot_buffer_minutes INTEGER NOT NULL DEFAULT 0
        CHECK (slot_buffer_minutes BETWEEN 0 AND 60 AND slot_buffer_minutes % 5 = 0),
    min_notice_hours INTEGER NOT NULL DEFAULT 2
        CHECK (min_notice_hours BETWEEN 0 AND 720),
    max_advance_days INTEGER NOT NULL DEFAULT 60
        CHECK (max_advance_days BETWEEN 1 AND 365),
    cancellation_deadline_hours INTEGER NOT NULL DEFAULT 24
        CHECK (cancellation_deadline_hours BETWEEN 0 AND 720),
    cancellation_policy TEXT CHECK (char_length(cancellation_policy) <= 1000),
    public_booking_enabled BOOLEAN NOT NULL DEFAULT FALSE,
    welcome_message TEXT CHECK (char_length(welcome_message) <= 500),
    logo_url TEXT CHECK (logo_url ~ '^https://' AND char_length(logo_url) <= 500),
    cover_url TEXT CHECK (cover_url ~ '^https://' AND char_length(cover_url) <= 500),
    primary_color TEXT NOT NULL DEFAULT '#2563eb'
        CHECK (primary_color ~ '^#[0-9a-fA-F]{6}$'),
    accent_color TEXT NOT NULL DEFAULT '#0f172a'
        CHECK (accent_color ~ '^#[0-9a-fA-F]{6}$'),
    catalog_seeded BOOLEAN NOT NULL DEFAULT FALSE,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- -----------------------------------------------------
-- Funciones auxiliares (SECURITY DEFINER para evitar recursión en RLS)
-- -----------------------------------------------------

CREATE OR REPLACE FUNCTION private.member_role(p_clinic UUID)
RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT m.role
    FROM public.clinic_members m
    WHERE m.clinic_id = p_clinic
      AND m.user_id = (SELECT auth.uid())
      AND m.active
    LIMIT 1
$$;

CREATE OR REPLACE FUNCTION private.has_role(p_clinic UUID, p_roles TEXT[])
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT COALESCE(private.member_role(p_clinic) = ANY (p_roles), FALSE)
$$;

CREATE OR REPLACE FUNCTION private.is_member(p_clinic UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT private.member_role(p_clinic) IS NOT NULL
$$;

-- Profesional enlazado con el usuario actual dentro de una clínica (rol professional)
CREATE OR REPLACE FUNCTION private.my_professional_id(p_clinic UUID)
RETURNS UUID
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT m.professional_id
    FROM public.clinic_members m
    WHERE m.clinic_id = p_clinic
      AND m.user_id = (SELECT auth.uid())
      AND m.active
      AND m.role = 'professional'
    LIMIT 1
$$;

-- Exige un rol: lanza 42501 si el usuario autenticado no lo tiene en la clínica
CREATE OR REPLACE FUNCTION private.require_role(p_clinic UUID, p_roles TEXT[])
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF (SELECT auth.uid()) IS NULL THEN
        RAISE EXCEPTION 'No autenticado.' USING ERRCODE = '28000';
    END IF;
    IF NOT private.has_role(p_clinic, p_roles) THEN
        RAISE EXCEPTION 'No tienes permiso para esta operación.' USING ERRCODE = '42501';
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION private.member_role(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.has_role(UUID, TEXT[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.is_member(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.my_professional_id(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.require_role(UUID, TEXT[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.member_role(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.has_role(UUID, TEXT[]) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.is_member(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.my_professional_id(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.require_role(UUID, TEXT[]) TO authenticated, service_role;

-- -----------------------------------------------------
-- Triggers genéricos
-- -----------------------------------------------------

-- Impide mover un registro a otra clínica cambiando clinic_id
CREATE OR REPLACE FUNCTION private.forbid_clinic_change()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF OLD.clinic_id IS NOT NULL AND NEW.clinic_id IS DISTINCT FROM OLD.clinic_id THEN
        RAISE EXCEPTION 'clinic_id no se puede modificar.' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION private.touch_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$;

-- La zona horaria debe existir en PostgreSQL
CREATE OR REPLACE FUNCTION private.validate_clinic_timezone()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = NEW.timezone) THEN
        RAISE EXCEPTION 'Zona horaria no válida: %', NEW.timezone USING ERRCODE = '22023';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS clinics_validate_timezone ON public.clinics;
CREATE TRIGGER clinics_validate_timezone
BEFORE INSERT OR UPDATE OF timezone ON public.clinics
FOR EACH ROW EXECUTE FUNCTION private.validate_clinic_timezone();

DROP TRIGGER IF EXISTS clinics_touch ON public.clinics;
CREATE TRIGGER clinics_touch BEFORE UPDATE ON public.clinics
FOR EACH ROW EXECUTE FUNCTION private.touch_updated_at();

DROP TRIGGER IF EXISTS clinic_settings_touch ON public.clinic_settings;
CREATE TRIGGER clinic_settings_touch BEFORE UPDATE ON public.clinic_settings
FOR EACH ROW EXECUTE FUNCTION private.touch_updated_at();

-- -----------------------------------------------------
-- RLS y permisos de las tablas nuevas
-- -----------------------------------------------------

ALTER TABLE public.clinics ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.clinic_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.clinic_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS clinics_select ON public.clinics;
CREATE POLICY clinics_select ON public.clinics
FOR SELECT TO authenticated
USING (private.is_member(id));

DROP POLICY IF EXISTS clinics_update ON public.clinics;
CREATE POLICY clinics_update ON public.clinics
FOR UPDATE TO authenticated
USING (private.has_role(id, ARRAY['admin']))
WITH CHECK (private.has_role(id, ARRAY['admin']));

-- Altas solo mediante create_clinic(); no hay DELETE desde la API.

DROP POLICY IF EXISTS clinic_members_select ON public.clinic_members;
CREATE POLICY clinic_members_select ON public.clinic_members
FOR SELECT TO authenticated
USING (private.is_member(clinic_id));

DROP POLICY IF EXISTS clinic_settings_select ON public.clinic_settings;
CREATE POLICY clinic_settings_select ON public.clinic_settings
FOR SELECT TO authenticated
USING (private.is_member(clinic_id));

DROP POLICY IF EXISTS clinic_settings_update ON public.clinic_settings;
CREATE POLICY clinic_settings_update ON public.clinic_settings
FOR UPDATE TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin']))
WITH CHECK (private.has_role(clinic_id, ARRAY['admin']));

REVOKE ALL ON TABLE public.clinics, public.clinic_members, public.clinic_settings
FROM PUBLIC, anon, authenticated;

GRANT SELECT ON public.clinics TO authenticated;
GRANT UPDATE (name, slug, timezone, contact_email, contact_phone, address, description)
ON public.clinics TO authenticated;

GRANT SELECT ON public.clinic_members TO authenticated;

GRANT SELECT ON public.clinic_settings TO authenticated;
GRANT UPDATE (notification_email, slot_buffer_minutes, min_notice_hours, max_advance_days,
              cancellation_deadline_hours, cancellation_policy, public_booking_enabled,
              welcome_message, logo_url, cover_url, primary_color, accent_color)
ON public.clinic_settings TO authenticated;

-- -----------------------------------------------------
-- Migración de requests: añadir clinic_id y crear una clínica por usuario
-- -----------------------------------------------------

ALTER TABLE public.requests
    ADD COLUMN IF NOT EXISTS clinic_id UUID REFERENCES public.clinics(id) ON DELETE CASCADE;

DO $$
DECLARE
    r RECORD;
    v_clinic UUID;
BEGIN
    FOR r IN
        SELECT DISTINCT user_id FROM public.requests
        WHERE clinic_id IS NULL AND user_id IS NOT NULL
    LOOP
        SELECT m.clinic_id INTO v_clinic
        FROM public.clinic_members m
        WHERE m.user_id = r.user_id AND m.role = 'admin'
        ORDER BY m.created_at
        LIMIT 1;

        IF v_clinic IS NULL THEN
            INSERT INTO public.clinics (name, slug, created_by)
            VALUES (
                'Mi clínica',
                'clinica-' || replace(r.user_id::TEXT, '-', ''),
                r.user_id
            )
            RETURNING id INTO v_clinic;

            INSERT INTO public.clinic_settings (clinic_id) VALUES (v_clinic);
            INSERT INTO public.clinic_members (clinic_id, user_id, role)
            VALUES (v_clinic, r.user_id, 'admin');
        END IF;

        UPDATE public.requests SET clinic_id = v_clinic
        WHERE user_id = r.user_id AND clinic_id IS NULL;
    END LOOP;
END;
$$;

ALTER TABLE public.requests ALTER COLUMN clinic_id SET NOT NULL;

CREATE INDEX IF NOT EXISTS requests_clinic_id_idx ON public.requests(clinic_id);
-- Necesario para las claves foráneas compuestas (id, clinic_id) de 09
CREATE UNIQUE INDEX IF NOT EXISTS requests_id_clinic_uidx ON public.requests(id, clinic_id);

-- Compatibilidad con el frontend antiguo: si no envía clinic_id y el usuario
-- pertenece a una sola clínica (admin/recepción), se asigna automáticamente.
CREATE OR REPLACE FUNCTION private.requests_default_clinic()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_clinics UUID[];
BEGIN
    IF NEW.clinic_id IS NULL THEN
        SELECT array_agg(m.clinic_id) INTO v_clinics
        FROM public.clinic_members m
        WHERE m.user_id = (SELECT auth.uid())
          AND m.active AND m.role IN ('admin', 'receptionist');
        IF COALESCE(array_length(v_clinics, 1), 0) = 1 THEN
            NEW.clinic_id := v_clinics[1];
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS requests_default_clinic ON public.requests;
CREATE TRIGGER requests_default_clinic BEFORE INSERT ON public.requests
FOR EACH ROW EXECUTE FUNCTION private.requests_default_clinic();

DROP TRIGGER IF EXISTS requests_forbid_clinic_change ON public.requests;
CREATE TRIGGER requests_forbid_clinic_change BEFORE UPDATE ON public.requests
FOR EACH ROW EXECUTE FUNCTION private.forbid_clinic_change();

-- -----------------------------------------------------
-- RLS de requests y request_analyses basada en la clínica
-- -----------------------------------------------------

DROP POLICY IF EXISTS "Users can view their own requests" ON public.requests;
DROP POLICY IF EXISTS "Users can insert their own requests" ON public.requests;
DROP POLICY IF EXISTS "Users can update their own requests" ON public.requests;
DROP POLICY IF EXISTS "Users can delete their own requests" ON public.requests;
DROP POLICY IF EXISTS requests_select ON public.requests;
DROP POLICY IF EXISTS requests_insert ON public.requests;
DROP POLICY IF EXISTS requests_update ON public.requests;
DROP POLICY IF EXISTS requests_delete ON public.requests;

CREATE POLICY requests_select ON public.requests
FOR SELECT TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin', 'receptionist']));

CREATE POLICY requests_insert ON public.requests
FOR INSERT TO authenticated
WITH CHECK (
    user_id = (SELECT auth.uid())
    AND private.has_role(clinic_id, ARRAY['admin', 'receptionist'])
);

CREATE POLICY requests_update ON public.requests
FOR UPDATE TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin', 'receptionist']))
WITH CHECK (private.has_role(clinic_id, ARRAY['admin', 'receptionist']));

CREATE POLICY requests_delete ON public.requests
FOR DELETE TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin', 'receptionist']));

DROP POLICY IF EXISTS "Users manage their own request analyses" ON public.request_analyses;
DROP POLICY IF EXISTS request_analyses_select ON public.request_analyses;
DROP POLICY IF EXISTS request_analyses_insert ON public.request_analyses;
DROP POLICY IF EXISTS request_analyses_update ON public.request_analyses;
DROP POLICY IF EXISTS request_analyses_delete ON public.request_analyses;

-- Un análisis lo puede ver cualquier miembro (admin/recepción) de la clínica de la solicitud;
-- solo se crea o modifica a nombre del propio usuario.
CREATE POLICY request_analyses_select ON public.request_analyses
FOR SELECT TO authenticated
USING (EXISTS (
    SELECT 1 FROM public.requests r
    WHERE r.id = request_analyses.request_id
      AND private.has_role(r.clinic_id, ARRAY['admin', 'receptionist'])
));

CREATE POLICY request_analyses_insert ON public.request_analyses
FOR INSERT TO authenticated
WITH CHECK (
    user_id = (SELECT auth.uid())
    AND EXISTS (
        SELECT 1 FROM public.requests r
        WHERE r.id = request_analyses.request_id
          AND private.has_role(r.clinic_id, ARRAY['admin', 'receptionist'])
    )
);

CREATE POLICY request_analyses_update ON public.request_analyses
FOR UPDATE TO authenticated
USING (EXISTS (
    SELECT 1 FROM public.requests r
    WHERE r.id = request_analyses.request_id
      AND private.has_role(r.clinic_id, ARRAY['admin', 'receptionist'])
))
WITH CHECK (
    user_id = (SELECT auth.uid())
    AND EXISTS (
        SELECT 1 FROM public.requests r
        WHERE r.id = request_analyses.request_id
          AND private.has_role(r.clinic_id, ARRAY['admin', 'receptionist'])
    )
);

CREATE POLICY request_analyses_delete ON public.request_analyses
FOR DELETE TO authenticated
USING (EXISTS (
    SELECT 1 FROM public.requests r
    WHERE r.id = request_analyses.request_id
      AND private.has_role(r.clinic_id, ARRAY['admin', 'receptionist'])
));

COMMIT;
