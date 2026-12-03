-- =====================================================
-- BIZFLOW - 08. Profesionales, servicios, horarios y ausencias
-- =====================================================
--
-- Crea professionals, services, professional_services (N:M),
-- professional_working_hours, clinic_working_hours y time_off,
-- con RLS por clínica y claves foráneas compuestas (id, clinic_id)
-- para que un registro NUNCA pueda referirse a datos de otra clínica.
--
-- Requiere 07. Es repetible. NO se ha ejecutado en ningún proyecto.

BEGIN;

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA extensions;

-- -----------------------------------------------------
-- Tablas
-- -----------------------------------------------------

CREATE TABLE IF NOT EXISTS public.professionals (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    first_name TEXT NOT NULL CHECK (char_length(btrim(first_name)) BETWEEN 1 AND 80),
    last_name TEXT NOT NULL CHECK (char_length(btrim(last_name)) BETWEEN 1 AND 120),
    email TEXT CHECK (char_length(email) <= 254),
    phone TEXT CHECK (char_length(phone) <= 30),
    specialty TEXT CHECK (char_length(specialty) <= 120),
    color TEXT NOT NULL DEFAULT '#2563eb' CHECK (color ~ '^#[0-9a-fA-F]{6}$'),
    active BOOLEAN NOT NULL DEFAULT TRUE,
    -- Reservado para el acceso individual de profesionales (fase posterior)
    user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (id, clinic_id)
);
CREATE INDEX IF NOT EXISTS professionals_clinic_idx ON public.professionals(clinic_id);

CREATE TABLE IF NOT EXISTS public.services (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    name TEXT NOT NULL CHECK (char_length(btrim(name)) BETWEEN 2 AND 100),
    description TEXT CHECK (char_length(description) <= 500),
    duration_minutes INTEGER NOT NULL
        CHECK (duration_minutes BETWEEN 5 AND 480 AND duration_minutes % 5 = 0),
    price NUMERIC(8, 2) NOT NULL DEFAULT 0 CHECK (price >= 0),
    active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (id, clinic_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS services_clinic_name_uidx
ON public.services(clinic_id, lower(name));

CREATE TABLE IF NOT EXISTS public.professional_services (
    clinic_id UUID NOT NULL,
    professional_id UUID NOT NULL,
    service_id UUID NOT NULL,
    PRIMARY KEY (professional_id, service_id),
    FOREIGN KEY (professional_id, clinic_id)
        REFERENCES public.professionals(id, clinic_id) ON DELETE CASCADE,
    FOREIGN KEY (service_id, clinic_id)
        REFERENCES public.services(id, clinic_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS professional_services_service_idx
ON public.professional_services(service_id);

-- Horarios semanales recurrentes. weekday: 1 = lunes ... 7 = domingo (ISO).
-- Las horas se guardan como minutos desde medianoche, en la zona horaria de la clínica.
-- Un día puede tener varios intervalos; los huecos entre ellos son descansos
-- (no se crean citas ficticias). Los intervalos de un mismo día no pueden solaparse.
CREATE TABLE IF NOT EXISTS public.professional_working_hours (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id UUID NOT NULL,
    professional_id UUID NOT NULL,
    weekday SMALLINT NOT NULL CHECK (weekday BETWEEN 1 AND 7),
    start_minute INTEGER NOT NULL CHECK (start_minute BETWEEN 0 AND 1439),
    end_minute INTEGER NOT NULL CHECK (end_minute BETWEEN 1 AND 1440),
    CHECK (end_minute > start_minute),
    FOREIGN KEY (professional_id, clinic_id)
        REFERENCES public.professionals(id, clinic_id) ON DELETE CASCADE,
    EXCLUDE USING gist (
        professional_id WITH =,
        weekday WITH =,
        int4range(start_minute, end_minute) WITH &&
    )
);
CREATE INDEX IF NOT EXISTS pwh_professional_idx
ON public.professional_working_hours(professional_id, weekday);

-- Horario general de la clínica. Si no hay ninguna fila, no restringe nada.
CREATE TABLE IF NOT EXISTS public.clinic_working_hours (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    weekday SMALLINT NOT NULL CHECK (weekday BETWEEN 1 AND 7),
    start_minute INTEGER NOT NULL CHECK (start_minute BETWEEN 0 AND 1439),
    end_minute INTEGER NOT NULL CHECK (end_minute BETWEEN 1 AND 1440),
    CHECK (end_minute > start_minute),
    EXCLUDE USING gist (
        clinic_id WITH =,
        weekday WITH =,
        int4range(start_minute, end_minute) WITH &&
    )
);
CREATE INDEX IF NOT EXISTS cwh_clinic_idx ON public.clinic_working_hours(clinic_id, weekday);

-- Ausencias de profesionales (professional_id informado) y cierres generales
-- de la clínica o festivos (professional_id NULL). Bloquean la disponibilidad.
CREATE TABLE IF NOT EXISTS public.time_off (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    professional_id UUID,
    kind TEXT NOT NULL CHECK (kind IN
        ('vacation', 'sick_leave', 'permit', 'absence', 'holiday', 'closure')),
    starts_at TIMESTAMPTZ NOT NULL,
    ends_at TIMESTAMPTZ NOT NULL,
    note TEXT CHECK (char_length(note) <= 300),
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CHECK (ends_at > starts_at AND ends_at - starts_at <= INTERVAL '366 days'),
    -- Los festivos y cierres afectan a toda la clínica; el resto, a un profesional
    CHECK ((kind IN ('holiday', 'closure')) = (professional_id IS NULL)),
    FOREIGN KEY (professional_id, clinic_id)
        REFERENCES public.professionals(id, clinic_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS time_off_clinic_range_idx
ON public.time_off USING gist (clinic_id, tstzrange(starts_at, ends_at));
CREATE INDEX IF NOT EXISTS time_off_professional_idx ON public.time_off(professional_id);

-- Vincula clinic_members.professional_id (rol professional) con su profesional
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'clinic_members_professional_fk') THEN
        ALTER TABLE public.clinic_members
            ADD CONSTRAINT clinic_members_professional_fk
            FOREIGN KEY (professional_id, clinic_id)
            REFERENCES public.professionals(id, clinic_id)
            ON DELETE SET NULL (professional_id);
    END IF;
END;
$$;

-- -----------------------------------------------------
-- Triggers: clinic_id inmutable y updated_at
-- -----------------------------------------------------

DO $$
DECLARE
    t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY['professionals', 'services', 'professional_services',
        'professional_working_hours', 'clinic_working_hours', 'time_off']
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS %I ON public.%I', t || '_forbid_clinic_change', t);
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE ON public.%I
                        FOR EACH ROW EXECUTE FUNCTION private.forbid_clinic_change()',
                       t || '_forbid_clinic_change', t);
    END LOOP;
    FOREACH t IN ARRAY ARRAY['professionals', 'services']
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS %I ON public.%I', t || '_touch', t);
        EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE ON public.%I
                        FOR EACH ROW EXECUTE FUNCTION private.touch_updated_at()',
                       t || '_touch', t);
    END LOOP;
END;
$$;

-- -----------------------------------------------------
-- RLS: lectura para miembros, escritura solo para administradores
-- -----------------------------------------------------

ALTER TABLE public.professionals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.services ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.professional_services ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.professional_working_hours ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.clinic_working_hours ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.time_off ENABLE ROW LEVEL SECURITY;

-- Profesionales: administración y recepción ven todos; un profesional, solo el suyo
DROP POLICY IF EXISTS professionals_select ON public.professionals;
CREATE POLICY professionals_select ON public.professionals
FOR SELECT TO authenticated
USING (
    private.has_role(clinic_id, ARRAY['admin', 'receptionist'])
    OR id = private.my_professional_id(clinic_id)
);

DO $$
DECLARE
    t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY['professionals', 'services', 'professional_services',
        'professional_working_hours', 'clinic_working_hours', 'time_off']
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_insert', t);
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_update', t);
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_delete', t);
        EXECUTE format('CREATE POLICY %I ON public.%I FOR INSERT TO authenticated
                        WITH CHECK (private.has_role(clinic_id, ARRAY[''admin'']))',
                       t || '_insert', t);
        EXECUTE format('CREATE POLICY %I ON public.%I FOR DELETE TO authenticated
                        USING (private.has_role(clinic_id, ARRAY[''admin'']))',
                       t || '_delete', t);
        IF t <> 'professional_services' THEN
            EXECUTE format('CREATE POLICY %I ON public.%I FOR UPDATE TO authenticated
                            USING (private.has_role(clinic_id, ARRAY[''admin'']))
                            WITH CHECK (private.has_role(clinic_id, ARRAY[''admin'']))',
                           t || '_update', t);
        END IF;

        IF t <> 'professionals' THEN
            EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_select', t);
            EXECUTE format('CREATE POLICY %I ON public.%I FOR SELECT TO authenticated
                            USING (private.is_member(clinic_id))', t || '_select', t);
        END IF;
    END LOOP;
END;
$$;

REVOKE ALL ON TABLE public.professionals, public.services, public.professional_services,
    public.professional_working_hours, public.clinic_working_hours, public.time_off
FROM PUBLIC, anon, authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON public.professionals TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.services TO authenticated;
GRANT SELECT, INSERT, DELETE ON public.professional_services TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.professional_working_hours TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.clinic_working_hours TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.time_off TO authenticated;

-- -----------------------------------------------------
-- Validación de horario (laboral + general + ausencias)
-- -----------------------------------------------------

CREATE OR REPLACE FUNCTION private.clinic_timezone(p_clinic UUID)
RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT timezone FROM public.clinics WHERE id = p_clinic
$$;

-- Devuelve el motivo por el que [p_start, p_end) no cabe en el horario del
-- profesional, o NULL si cabe. Un intervalo no puede cruzar la medianoche
-- ni cubrir un descanso (el hueco entre dos intervalos del día).
CREATE OR REPLACE FUNCTION private.schedule_error(
    p_clinic UUID, p_prof UUID, p_start TIMESTAMPTZ, p_end TIMESTAMPTZ
)
RETURNS TEXT
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_tz TEXT := private.clinic_timezone(p_clinic);
    v_ls TIMESTAMP;
    v_le TIMESTAMP;
    v_days INTEGER;
    v_sm INTEGER;
    v_em INTEGER;
    v_wd INTEGER;
BEGIN
    IF v_tz IS NULL THEN
        RETURN 'Clínica no encontrada.';
    END IF;

    v_ls := p_start AT TIME ZONE v_tz;
    v_le := p_end AT TIME ZONE v_tz;
    v_days := v_le::DATE - v_ls::DATE;

    IF v_days > 1 OR (v_days = 1 AND v_le::TIME <> TIME '00:00') THEN
        RETURN 'La cita no puede cruzar la medianoche.';
    END IF;

    v_sm := (extract(hour FROM v_ls) * 60 + extract(minute FROM v_ls))::INTEGER;
    v_em := CASE WHEN v_days = 1 THEN 1440
                 ELSE (extract(hour FROM v_le) * 60 + extract(minute FROM v_le))::INTEGER END;
    v_wd := extract(isodow FROM v_ls)::INTEGER;

    IF NOT EXISTS (
        SELECT 1 FROM public.professional_working_hours h
        WHERE h.professional_id = p_prof AND h.weekday = v_wd
          AND h.start_minute <= v_sm AND h.end_minute >= v_em
    ) THEN
        RETURN 'Fuera del horario laboral del profesional (o dentro de un descanso).';
    END IF;

    IF EXISTS (SELECT 1 FROM public.clinic_working_hours c WHERE c.clinic_id = p_clinic)
       AND NOT EXISTS (
        SELECT 1 FROM public.clinic_working_hours c
        WHERE c.clinic_id = p_clinic AND c.weekday = v_wd
          AND c.start_minute <= v_sm AND c.end_minute >= v_em
    ) THEN
        RETURN 'Fuera del horario general de la clínica.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.time_off t
        WHERE t.clinic_id = p_clinic AND t.professional_id IS NULL
          AND tstzrange(t.starts_at, t.ends_at) && tstzrange(p_start, p_end)
    ) THEN
        RETURN 'La clínica está cerrada en ese horario (festivo o cierre).';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.time_off t
        WHERE t.clinic_id = p_clinic AND t.professional_id = p_prof
          AND tstzrange(t.starts_at, t.ends_at) && tstzrange(p_start, p_end)
    ) THEN
        RETURN 'El profesional tiene una ausencia en ese horario.';
    END IF;

    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION private.clinic_timezone(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.schedule_error(UUID, UUID, TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.clinic_timezone(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.schedule_error(UUID, UUID, TIMESTAMPTZ, TIMESTAMPTZ)
TO authenticated, service_role;

-- -----------------------------------------------------
-- Alta de clínica y servicios iniciales
-- -----------------------------------------------------

-- Servicios de ejemplo para que una clínica nueva pueda empezar (editables; precio 0)
CREATE OR REPLACE FUNCTION private.seed_default_services(p_clinic UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    INSERT INTO public.services (clinic_id, name, description, duration_minutes, price)
    VALUES
        (p_clinic, 'Fisioterapia general', 'Sesión de fisioterapia', 45, 0),
        (p_clinic, 'Rehabilitación', 'Sesión de rehabilitación', 60, 0),
        (p_clinic, 'Masaje terapéutico', 'Masaje terapéutico', 30, 0)
    ON CONFLICT DO NOTHING;
    UPDATE public.clinic_settings SET catalog_seeded = TRUE WHERE clinic_id = p_clinic;
END;
$$;
REVOKE ALL ON FUNCTION private.seed_default_services(UUID) FROM PUBLIC, anon, authenticated;

-- Clínicas migradas desde el modelo anterior: servicios de ejemplo (una sola vez)
DO $$
DECLARE
    r RECORD;
BEGIN
    FOR r IN SELECT clinic_id FROM public.clinic_settings WHERE NOT catalog_seeded LOOP
        PERFORM private.seed_default_services(r.clinic_id);
    END LOOP;
END;
$$;

-- Onboarding: crea la clínica del usuario autenticado y lo hace administrador.
-- Limitada a una clínica por usuario para evitar altas masivas.
CREATE OR REPLACE FUNCTION public.create_clinic(p_name TEXT, p_slug TEXT DEFAULT NULL)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user UUID := (SELECT auth.uid());
    v_base TEXT;
    v_slug TEXT;
    v_clinic UUID;
    v_try INTEGER := 0;
BEGIN
    IF v_user IS NULL THEN
        RAISE EXCEPTION 'No autenticado.' USING ERRCODE = '28000';
    END IF;
    IF p_name IS NULL OR char_length(btrim(p_name)) NOT BETWEEN 2 AND 120 THEN
        RAISE EXCEPTION 'El nombre de la clínica debe tener entre 2 y 120 caracteres.'
            USING ERRCODE = '22023';
    END IF;
    IF EXISTS (SELECT 1 FROM public.clinics WHERE created_by = v_user)
       OR EXISTS (SELECT 1 FROM public.clinic_members WHERE user_id = v_user AND role = 'admin') THEN
        RAISE EXCEPTION 'Ya tienes una clínica creada.' USING ERRCODE = '23505';
    END IF;

    IF p_slug IS NOT NULL AND btrim(p_slug) <> '' THEN
        v_base := lower(btrim(p_slug));
        IF v_base !~ '^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$' THEN
            RAISE EXCEPTION 'La dirección pública solo admite minúsculas, números y guiones (3-60).'
                USING ERRCODE = '22023';
        END IF;
    ELSE
        v_base := lower(translate(btrim(p_name),
            'ÁÀÄÂáàäâÉÈËÊéèëêÍÌÏÎíìïîÓÒÖÔóòöôÚÙÜÛúùüûÑñÇç',
            'AAAAaaaaEEEEeeeeIIIIiiiiOOOOooooUUUUuuuuNnCc'));
        v_base := btrim(regexp_replace(v_base, '[^a-z0-9]+', '-', 'g'), '-');
        v_base := btrim(substr(v_base, 1, 48), '-');
        IF char_length(v_base) < 3 THEN
            v_base := 'clinica';
        END IF;
    END IF;

    v_slug := v_base;
    WHILE EXISTS (SELECT 1 FROM public.clinics WHERE slug = v_slug) LOOP
        IF p_slug IS NOT NULL AND btrim(p_slug) <> '' THEN
            RAISE EXCEPTION 'Esa dirección pública ya está en uso.' USING ERRCODE = '23505';
        END IF;
        v_try := v_try + 1;
        v_slug := v_base || '-' || substr(replace(gen_random_uuid()::TEXT, '-', ''), 1, 4);
        EXIT WHEN v_try > 20;
    END LOOP;

    INSERT INTO public.clinics (name, slug, created_by)
    VALUES (btrim(p_name), v_slug, v_user)
    RETURNING id INTO v_clinic;

    INSERT INTO public.clinic_settings (clinic_id) VALUES (v_clinic);
    INSERT INTO public.clinic_members (clinic_id, user_id, role) VALUES (v_clinic, v_user, 'admin');
    PERFORM private.seed_default_services(v_clinic);

    RETURN v_clinic;
END;
$$;

REVOKE ALL ON FUNCTION public.create_clinic(TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_clinic(TEXT, TEXT) TO authenticated;

COMMIT;
