-- =====================================================
-- BIZFLOW - 09. Clientes, citas, disponibilidad e historial
-- =====================================================
--
-- Crea clients, appointments y appointment_history, la comprobación de
-- disponibilidad (en PostgreSQL, no en Vue) y las funciones RPC que
-- crean, modifican, cancelan y reasignan citas de forma transaccional.
--
-- Anti-solapamiento, en tres capas:
--   1. Bloqueo consultivo por profesional dentro de cada RPC.
--   2. Validación completa (horario, descansos, ausencias, margen, solape).
--   3. Restricción EXCLUDE de PostgreSQL: aunque algo fallara arriba,
--      la base de datos rechaza dos citas activas solapadas del mismo
--      profesional. Las citas canceladas no bloquean.
--
-- Las citas NO se escriben con INSERT/UPDATE directo desde la API:
-- solo mediante las funciones create_appointment, update_appointment,
-- set_appointment_status y reassign_appointment.
--
-- Requiere 07 y 08. Es repetible. NO se ha ejecutado en ningún proyecto.

BEGIN;

-- -----------------------------------------------------
-- Clientes
-- -----------------------------------------------------

CREATE TABLE IF NOT EXISTS public.clients (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    first_name TEXT NOT NULL CHECK (char_length(btrim(first_name)) BETWEEN 1 AND 80),
    last_name TEXT NOT NULL DEFAULT '' CHECK (char_length(last_name) <= 120),
    phone TEXT CHECK (char_length(phone) <= 30),
    email TEXT CHECK (
        email IS NULL OR email = ''
        OR (char_length(email) <= 254 AND email ~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]{2,}$')
    ),
    -- Notas administrativas (NO es una historia clínica)
    notes TEXT CHECK (char_length(notes) <= 1000),
    phone_digits TEXT GENERATED ALWAYS AS (regexp_replace(COALESCE(phone, ''), '\D', '', 'g')) STORED,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (id, clinic_id),
    CHECK (COALESCE(btrim(phone), '') <> '' OR COALESCE(btrim(email), '') <> '')
);

-- Un correo identifica a un cliente dentro de su clínica (evita duplicados)
CREATE UNIQUE INDEX IF NOT EXISTS clients_clinic_email_uidx
ON public.clients(clinic_id, lower(email))
WHERE email IS NOT NULL AND btrim(email) <> '';
CREATE INDEX IF NOT EXISTS clients_clinic_phone_idx ON public.clients(clinic_id, phone_digits);
CREATE INDEX IF NOT EXISTS clients_clinic_name_idx
ON public.clients(clinic_id, lower(last_name), lower(first_name));

DROP TRIGGER IF EXISTS clients_forbid_clinic_change ON public.clients;
CREATE TRIGGER clients_forbid_clinic_change BEFORE UPDATE ON public.clients
FOR EACH ROW EXECUTE FUNCTION private.forbid_clinic_change();
DROP TRIGGER IF EXISTS clients_touch ON public.clients;
CREATE TRIGGER clients_touch BEFORE UPDATE ON public.clients
FOR EACH ROW EXECUTE FUNCTION private.touch_updated_at();

-- Relaciona las solicitudes existentes con clientes
ALTER TABLE public.requests ADD COLUMN IF NOT EXISTS client_id UUID;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'requests_client_fk') THEN
        ALTER TABLE public.requests
            ADD CONSTRAINT requests_client_fk
            FOREIGN KEY (client_id, clinic_id)
            REFERENCES public.clients(id, clinic_id)
            ON DELETE SET NULL (client_id);
    END IF;
END;
$$;
CREATE INDEX IF NOT EXISTS requests_client_idx ON public.requests(client_id);

-- -----------------------------------------------------
-- Citas
-- -----------------------------------------------------

CREATE TABLE IF NOT EXISTS public.appointments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    client_id UUID NOT NULL,
    professional_id UUID NOT NULL,
    service_id UUID,

    -- Copia de los datos del servicio en el momento de crear la cita:
    -- los cambios posteriores en el catálogo no alteran el historial.
    service_name TEXT NOT NULL,
    service_duration_minutes INTEGER NOT NULL,
    service_price NUMERIC(8, 2) NOT NULL DEFAULT 0,

    starts_at TIMESTAMPTZ NOT NULL,
    -- Duración real de ESTA cita (puede diferir de la del servicio)
    duration_minutes INTEGER NOT NULL
        CHECK (duration_minutes BETWEEN 5 AND 480 AND duration_minutes % 5 = 0),
    ends_at TIMESTAMPTZ NOT NULL,
    -- Margen de preparación (copia del ajuste de la clínica): bloquea, no cuenta como duración
    buffer_minutes INTEGER NOT NULL DEFAULT 0 CHECK (buffer_minutes BETWEEN 0 AND 60),
    blocked_until TIMESTAMPTZ NOT NULL,

    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'confirmed', 'completed', 'cancelled', 'no_show')),
    notes TEXT CHECK (char_length(notes) <= 1000),
    source TEXT NOT NULL DEFAULT 'internal' CHECK (source IN ('internal', 'public', 'request')),
    request_id UUID,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    confirmed_at TIMESTAMPTZ,
    cancelled_at TIMESTAMPTZ,
    cancelled_by TEXT CHECK (cancelled_by IN ('clinic', 'client')),
    cancel_reason TEXT CHECK (char_length(cancel_reason) <= 300),
    -- Si es igual a starts_at, el recordatorio de 24 h ya se gestionó (o no aplica)
    reminder_for TIMESTAMPTZ,

    UNIQUE (id, clinic_id),
    FOREIGN KEY (client_id, clinic_id)
        REFERENCES public.clients(id, clinic_id) ON DELETE RESTRICT,
    FOREIGN KEY (professional_id, clinic_id)
        REFERENCES public.professionals(id, clinic_id) ON DELETE RESTRICT,
    FOREIGN KEY (service_id, clinic_id)
        REFERENCES public.services(id, clinic_id) ON DELETE SET NULL (service_id),
    FOREIGN KEY (request_id, clinic_id)
        REFERENCES public.requests(id, clinic_id) ON DELETE SET NULL (request_id),

    -- Un profesional no puede tener dos citas activas solapadas (incluido el margen)
    EXCLUDE USING gist (
        professional_id WITH =,
        tstzrange(starts_at, blocked_until) WITH &&
    ) WHERE (status <> 'cancelled')
);

CREATE INDEX IF NOT EXISTS appointments_clinic_start_idx ON public.appointments(clinic_id, starts_at);
CREATE INDEX IF NOT EXISTS appointments_professional_start_idx ON public.appointments(professional_id, starts_at);
CREATE INDEX IF NOT EXISTS appointments_client_idx ON public.appointments(client_id, starts_at);
CREATE INDEX IF NOT EXISTS appointments_request_idx ON public.appointments(request_id);
-- Evita la misma reserva duplicada (mismo cliente, misma hora)
CREATE UNIQUE INDEX IF NOT EXISTS appointments_client_slot_uidx
ON public.appointments(client_id, starts_at) WHERE status <> 'cancelled';

DROP TRIGGER IF EXISTS appointments_forbid_clinic_change ON public.appointments;
CREATE TRIGGER appointments_forbid_clinic_change BEFORE UPDATE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION private.forbid_clinic_change();

-- Calcula ends_at / blocked_until y mantiene las marcas de estado y el recordatorio
CREATE OR REPLACE FUNCTION private.appointments_prepare()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.ends_at := NEW.starts_at + NEW.duration_minutes * INTERVAL '1 minute';
    NEW.blocked_until := NEW.ends_at + NEW.buffer_minutes * INTERVAL '1 minute';
    NEW.updated_at := NOW();

    IF TG_OP = 'INSERT' OR NEW.status IS DISTINCT FROM OLD.status THEN
        IF NEW.status = 'confirmed' THEN
            NEW.confirmed_at := COALESCE(NEW.confirmed_at, NOW());
        END IF;
        IF NEW.status = 'cancelled' THEN
            NEW.cancelled_at := COALESCE(NEW.cancelled_at, NOW());
        ELSIF TG_OP = 'UPDATE' THEN
            NEW.cancelled_at := NULL;
            NEW.cancelled_by := NULL;
            NEW.cancel_reason := NULL;
        END IF;
    END IF;

    -- Recordatorio 24 h antes: si la cita ya está a menos de 24 h cuando se crea,
    -- se confirma o se cambia de hora, no hace falta recordatorio (reminder_for = starts_at).
    IF TG_OP = 'INSERT'
       OR NEW.starts_at IS DISTINCT FROM OLD.starts_at
       OR (NEW.status = 'confirmed' AND OLD.status IS DISTINCT FROM 'confirmed') THEN
        IF NEW.starts_at - NOW() < INTERVAL '24 hours' THEN
            NEW.reminder_for := NEW.starts_at;
        ELSE
            NEW.reminder_for := NULL;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS appointments_prepare ON public.appointments;
CREATE TRIGGER appointments_prepare BEFORE INSERT OR UPDATE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION private.appointments_prepare();

-- -----------------------------------------------------
-- Historial de modificaciones
-- -----------------------------------------------------

CREATE TABLE IF NOT EXISTS public.appointment_history (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    clinic_id UUID NOT NULL,
    appointment_id UUID NOT NULL,
    at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    actor TEXT NOT NULL CHECK (actor IN ('clinic', 'client', 'system')),
    actor_user UUID,
    action TEXT NOT NULL
        CHECK (action IN ('created', 'updated', 'status_changed', 'reassigned', 'cancelled')),
    -- { campo: { old, new } } con etiquetas legibles (nombres) para profesional, servicio y cliente
    changes JSONB NOT NULL DEFAULT '{}'::JSONB,
    FOREIGN KEY (appointment_id, clinic_id)
        REFERENCES public.appointments(id, clinic_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS appointment_history_appt_idx
ON public.appointment_history(appointment_id, at);

CREATE OR REPLACE FUNCTION private.appointments_log()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_changes JSONB := '{}'::JSONB;
    v_action TEXT;
    v_actor TEXT;
    v_user UUID := (SELECT auth.uid());
BEGIN
    v_actor := CASE
        WHEN v_user IS NOT NULL THEN 'clinic'
        WHEN NEW.cancelled_by = 'client' AND NEW.status = 'cancelled' THEN 'client'
        ELSE 'system'
    END;

    IF TG_OP = 'INSERT' THEN
        v_action := 'created';
        v_changes := jsonb_build_object(
            'status', jsonb_build_object('new', NEW.status),
            'starts_at', jsonb_build_object('new', NEW.starts_at),
            'duration_minutes', jsonb_build_object('new', NEW.duration_minutes),
            'professional', jsonb_build_object('new',
                (SELECT p.first_name || ' ' || p.last_name FROM public.professionals p WHERE p.id = NEW.professional_id)),
            'service', jsonb_build_object('new', NEW.service_name),
            'source', jsonb_build_object('new', NEW.source)
        );
    ELSE
        IF NEW.status IS DISTINCT FROM OLD.status THEN
            v_changes := v_changes || jsonb_build_object('status',
                jsonb_build_object('old', OLD.status, 'new', NEW.status));
        END IF;
        IF NEW.starts_at IS DISTINCT FROM OLD.starts_at THEN
            v_changes := v_changes || jsonb_build_object('starts_at',
                jsonb_build_object('old', OLD.starts_at, 'new', NEW.starts_at));
        END IF;
        IF NEW.duration_minutes IS DISTINCT FROM OLD.duration_minutes THEN
            v_changes := v_changes || jsonb_build_object('duration_minutes',
                jsonb_build_object('old', OLD.duration_minutes, 'new', NEW.duration_minutes));
        END IF;
        IF NEW.professional_id IS DISTINCT FROM OLD.professional_id THEN
            v_changes := v_changes || jsonb_build_object('professional', jsonb_build_object(
                'old', (SELECT p.first_name || ' ' || p.last_name FROM public.professionals p WHERE p.id = OLD.professional_id),
                'new', (SELECT p.first_name || ' ' || p.last_name FROM public.professionals p WHERE p.id = NEW.professional_id)));
        END IF;
        IF NEW.service_name IS DISTINCT FROM OLD.service_name THEN
            v_changes := v_changes || jsonb_build_object('service',
                jsonb_build_object('old', OLD.service_name, 'new', NEW.service_name));
        END IF;
        IF NEW.client_id IS DISTINCT FROM OLD.client_id THEN
            v_changes := v_changes || jsonb_build_object('client', jsonb_build_object(
                'old', (SELECT btrim(c.first_name || ' ' || c.last_name) FROM public.clients c WHERE c.id = OLD.client_id),
                'new', (SELECT btrim(c.first_name || ' ' || c.last_name) FROM public.clients c WHERE c.id = NEW.client_id)));
        END IF;
        IF NEW.notes IS DISTINCT FROM OLD.notes THEN
            v_changes := v_changes || jsonb_build_object('notes',
                jsonb_build_object('old', OLD.notes, 'new', NEW.notes));
        END IF;
        IF NEW.status = 'cancelled' AND OLD.status <> 'cancelled' AND NEW.cancel_reason IS NOT NULL THEN
            v_changes := v_changes || jsonb_build_object('cancel_reason',
                jsonb_build_object('new', NEW.cancel_reason));
        END IF;

        IF v_changes = '{}'::JSONB THEN
            RETURN NEW; -- cambios internos (recordatorio, marcas): sin entrada de historial
        END IF;

        v_action := CASE
            WHEN NEW.status = 'cancelled' AND OLD.status <> 'cancelled' THEN 'cancelled'
            WHEN NEW.professional_id IS DISTINCT FROM OLD.professional_id THEN 'reassigned'
            WHEN NEW.status IS DISTINCT FROM OLD.status AND v_changes ? 'status'
                 AND (SELECT count(*) FROM jsonb_object_keys(v_changes)) = 1 THEN 'status_changed'
            ELSE 'updated'
        END;
    END IF;

    INSERT INTO public.appointment_history (clinic_id, appointment_id, actor, actor_user, action, changes)
    VALUES (NEW.clinic_id, NEW.id, v_actor, v_user, v_action, v_changes);

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS appointments_log ON public.appointments;
CREATE TRIGGER appointments_log AFTER INSERT OR UPDATE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION private.appointments_log();

-- -----------------------------------------------------
-- RLS y permisos
-- -----------------------------------------------------

ALTER TABLE public.clients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.appointments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.appointment_history ENABLE ROW LEVEL SECURITY;

-- Clientes: administración y recepción gestionan; un profesional solo ve a los suyos
DROP POLICY IF EXISTS clients_select ON public.clients;
CREATE POLICY clients_select ON public.clients
FOR SELECT TO authenticated
USING (
    private.has_role(clinic_id, ARRAY['admin', 'receptionist'])
    OR EXISTS (
        SELECT 1 FROM public.appointments a
        WHERE a.client_id = clients.id
          AND a.professional_id = private.my_professional_id(clients.clinic_id)
    )
);
DROP POLICY IF EXISTS clients_insert ON public.clients;
CREATE POLICY clients_insert ON public.clients
FOR INSERT TO authenticated
WITH CHECK (private.has_role(clinic_id, ARRAY['admin', 'receptionist']));
DROP POLICY IF EXISTS clients_update ON public.clients;
CREATE POLICY clients_update ON public.clients
FOR UPDATE TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin', 'receptionist']))
WITH CHECK (private.has_role(clinic_id, ARRAY['admin', 'receptionist']));
DROP POLICY IF EXISTS clients_delete ON public.clients;
CREATE POLICY clients_delete ON public.clients
FOR DELETE TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin']));

-- Citas: solo lectura desde la API (las escrituras pasan por las funciones RPC)
DROP POLICY IF EXISTS appointments_select ON public.appointments;
CREATE POLICY appointments_select ON public.appointments
FOR SELECT TO authenticated
USING (
    private.has_role(clinic_id, ARRAY['admin', 'receptionist'])
    OR professional_id = private.my_professional_id(clinic_id)
);

DROP POLICY IF EXISTS appointment_history_select ON public.appointment_history;
CREATE POLICY appointment_history_select ON public.appointment_history
FOR SELECT TO authenticated
USING (EXISTS (
    SELECT 1 FROM public.appointments a
    WHERE a.id = appointment_history.appointment_id
      AND (private.has_role(a.clinic_id, ARRAY['admin', 'receptionist'])
           OR a.professional_id = private.my_professional_id(a.clinic_id))
));

REVOKE ALL ON TABLE public.clients, public.appointments, public.appointment_history
FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.clients TO authenticated;
GRANT SELECT ON public.appointments TO authenticated;
GRANT SELECT ON public.appointment_history TO authenticated;

-- -----------------------------------------------------
-- Disponibilidad
-- -----------------------------------------------------

-- Motivo por el que NO se puede reservar [p_start, p_start + p_duration), o NULL si se puede.
-- Es la ÚNICA fuente de verdad: la usan la creación, la modificación, la reasignación
-- y las reservas públicas.
CREATE OR REPLACE FUNCTION private.slot_error(
    p_clinic UUID,
    p_prof UUID,
    p_service UUID,
    p_start TIMESTAMPTZ,
    p_duration INTEGER,
    p_exclude UUID,
    p_enforce_window BOOLEAN,
    p_require_active_service BOOLEAN
)
RETURNS TEXT
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_tz TEXT := private.clinic_timezone(p_clinic);
    v_prof_active BOOLEAN;
    v_svc_active BOOLEAN;
    v_local TIMESTAMP;
    v_end TIMESTAMPTZ;
    v_err TEXT;
    s public.clinic_settings%ROWTYPE;
BEGIN
    IF v_tz IS NULL THEN RETURN 'Clínica no encontrada.'; END IF;
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = p_clinic;

    SELECT p.active INTO v_prof_active FROM public.professionals p
    WHERE p.id = p_prof AND p.clinic_id = p_clinic;
    IF v_prof_active IS NULL THEN RETURN 'Profesional no encontrado.'; END IF;
    IF NOT v_prof_active THEN RETURN 'El profesional está desactivado.'; END IF;

    SELECT sv.active INTO v_svc_active FROM public.services sv
    WHERE sv.id = p_service AND sv.clinic_id = p_clinic;
    IF v_svc_active IS NULL THEN RETURN 'Servicio no encontrado.'; END IF;
    IF p_require_active_service AND NOT v_svc_active THEN RETURN 'El servicio está desactivado.'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.professional_services ps
                   WHERE ps.professional_id = p_prof AND ps.service_id = p_service) THEN
        RETURN 'El profesional no ofrece este servicio.';
    END IF;

    IF p_duration IS NULL OR p_duration < 5 OR p_duration > 480 OR p_duration % 5 <> 0 THEN
        RETURN 'La duración debe estar entre 5 y 480 minutos, en múltiplos de 5.';
    END IF;

    v_local := p_start AT TIME ZONE v_tz;
    IF extract(minute FROM v_local)::INTEGER % 15 <> 0 OR extract(second FROM v_local) <> 0 THEN
        RETURN 'La cita debe empezar en un intervalo de 15 minutos (09:00, 09:15, 09:30...).';
    END IF;

    IF p_enforce_window THEN
        IF p_start < NOW() + s.min_notice_hours * INTERVAL '1 hour' THEN
            RETURN format('Hay que reservar con al menos %s horas de antelación.', s.min_notice_hours);
        END IF;
        IF p_start > NOW() + s.max_advance_days * INTERVAL '1 day' THEN
            RETURN format('No se puede reservar con más de %s días de antelación.', s.max_advance_days);
        END IF;
    END IF;

    v_end := p_start + p_duration * INTERVAL '1 minute';
    v_err := private.schedule_error(p_clinic, p_prof, p_start, v_end);
    IF v_err IS NOT NULL THEN RETURN v_err; END IF;

    IF EXISTS (
        SELECT 1 FROM public.appointments a
        WHERE a.professional_id = p_prof
          AND a.status <> 'cancelled'
          AND (p_exclude IS NULL OR a.id <> p_exclude)
          AND tstzrange(a.starts_at, a.blocked_until)
              && tstzrange(p_start, v_end + s.slot_buffer_minutes * INTERVAL '1 minute')
    ) THEN
        RETURN 'El profesional ya tiene una cita en ese horario (o no se respeta el margen entre citas).';
    END IF;

    RETURN NULL;
END;
$$;

-- Franjas libres (cada 15 min) de los profesionales que ofrecen un servicio, entre dos fechas
-- locales de la clínica. Aplica las mismas reglas que slot_error.
CREATE OR REPLACE FUNCTION private.availability_slots(
    p_clinic UUID,
    p_service UUID,
    p_prof UUID,
    p_from DATE,
    p_to DATE,
    p_duration INTEGER,
    p_enforce_window BOOLEAN,
    p_exclude UUID DEFAULT NULL
)
RETURNS TABLE (professional_id UUID, slot_start TIMESTAMPTZ)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_tz TEXT := private.clinic_timezone(p_clinic);
    v_dur INTEGER := p_duration;
    s public.clinic_settings%ROWTYPE;
    v_has_general BOOLEAN;
BEGIN
    IF v_tz IS NULL OR p_to < p_from THEN RETURN; END IF;
    IF p_to - p_from > 62 THEN
        RAISE EXCEPTION 'El rango máximo es de 62 días.' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = p_clinic;
    IF v_dur IS NULL THEN
        SELECT sv.duration_minutes INTO v_dur FROM public.services sv
        WHERE sv.id = p_service AND sv.clinic_id = p_clinic;
    END IF;
    IF v_dur IS NULL OR v_dur < 5 OR v_dur > 480 OR v_dur % 5 <> 0 THEN RETURN; END IF;
    v_has_general := EXISTS (SELECT 1 FROM public.clinic_working_hours c WHERE c.clinic_id = p_clinic);

    RETURN QUERY
    WITH profs AS (
        SELECT p.id AS pid
        FROM public.professionals p
        JOIN public.professional_services ps ON ps.professional_id = p.id AND ps.service_id = p_service
        JOIN public.services sv ON sv.id = ps.service_id AND sv.clinic_id = p_clinic AND sv.active
        WHERE p.clinic_id = p_clinic AND p.active AND (p_prof IS NULL OR p.id = p_prof)
    ),
    days AS (
        SELECT d::DATE AS day FROM generate_series(p_from, p_to, INTERVAL '1 day') d
    ),
    cands AS (
        SELECT pr.pid, dy.day, m,
               ((dy.day::TIMESTAMP + m * INTERVAL '1 minute') AT TIME ZONE v_tz) AS ts,
               dy.day::TIMESTAMP + m * INTERVAL '1 minute' AS local_ts
        FROM profs pr
        CROSS JOIN days dy
        JOIN public.professional_working_hours h
          ON h.professional_id = pr.pid AND h.weekday = extract(isodow FROM dy.day)::INTEGER
        CROSS JOIN LATERAL generate_series(((h.start_minute + 14) / 15) * 15, h.end_minute - v_dur, 15) AS m
    )
    SELECT c.pid, c.ts
    FROM cands c
    WHERE (c.ts AT TIME ZONE v_tz) = c.local_ts  -- descarta horas locales inexistentes (cambio de hora)
      AND (NOT v_has_general OR EXISTS (
            SELECT 1 FROM public.clinic_working_hours g
            WHERE g.clinic_id = p_clinic AND g.weekday = extract(isodow FROM c.day)::INTEGER
              AND g.start_minute <= c.m AND g.end_minute >= c.m + v_dur))
      AND NOT EXISTS (
            SELECT 1 FROM public.time_off t
            WHERE t.clinic_id = p_clinic
              AND (t.professional_id IS NULL OR t.professional_id = c.pid)
              AND tstzrange(t.starts_at, t.ends_at)
                  && tstzrange(c.ts, c.ts + v_dur * INTERVAL '1 minute'))
      AND NOT EXISTS (
            SELECT 1 FROM public.appointments a
            WHERE a.professional_id = c.pid AND a.status <> 'cancelled'
              AND (p_exclude IS NULL OR a.id <> p_exclude)
              AND tstzrange(a.starts_at, a.blocked_until)
                  && tstzrange(c.ts, c.ts + (v_dur + s.slot_buffer_minutes) * INTERVAL '1 minute'))
      AND (CASE WHEN p_enforce_window
                THEN c.ts >= NOW() + s.min_notice_hours * INTERVAL '1 hour'
                     AND c.ts <= NOW() + s.max_advance_days * INTERVAL '1 day'
                ELSE c.ts > NOW() END)
    ORDER BY c.ts, c.pid;
END;
$$;

REVOKE ALL ON FUNCTION private.slot_error(UUID, UUID, UUID, TIMESTAMPTZ, INTEGER, UUID, BOOLEAN, BOOLEAN)
FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.availability_slots(UUID, UUID, UUID, DATE, DATE, INTEGER, BOOLEAN, UUID)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.slot_error(UUID, UUID, UUID, TIMESTAMPTZ, INTEGER, UUID, BOOLEAN, BOOLEAN)
TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.availability_slots(UUID, UUID, UUID, DATE, DATE, INTEGER, BOOLEAN, UUID)
TO authenticated, service_role;

-- Franjas libres para el calendario interno (administración y recepción)
CREATE OR REPLACE FUNCTION public.get_availability(
    p_clinic UUID,
    p_service UUID,
    p_professional UUID,
    p_from DATE,
    p_to DATE,
    p_duration_minutes INTEGER DEFAULT NULL,
    p_exclude_appointment UUID DEFAULT NULL
)
RETURNS TABLE (professional_id UUID, slot_start TIMESTAMPTZ)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin', 'receptionist']);
    RETURN QUERY
    SELECT s.professional_id, s.slot_start
    FROM private.availability_slots(p_clinic, p_service, p_professional, p_from, p_to,
                                    p_duration_minutes, FALSE, p_exclude_appointment) s;
END;
$$;

-- Profesionales que pueden atender un servicio en una hora concreta (para reasignar)
CREATE OR REPLACE FUNCTION public.find_available_professionals(
    p_clinic UUID,
    p_service UUID,
    p_starts_at TIMESTAMPTZ,
    p_duration_minutes INTEGER,
    p_exclude_appointment UUID DEFAULT NULL
)
RETURNS TABLE (professional_id UUID, first_name TEXT, last_name TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin', 'receptionist']);
    RETURN QUERY
    SELECT p.id, p.first_name, p.last_name
    FROM public.professionals p
    WHERE p.clinic_id = p_clinic AND p.active
      AND private.slot_error(p_clinic, p.id, p_service, p_starts_at, p_duration_minutes,
                             p_exclude_appointment, FALSE, FALSE) IS NULL
    ORDER BY p.first_name, p.last_name;
END;
$$;

-- -----------------------------------------------------
-- Operaciones sobre citas (transaccionales)
-- -----------------------------------------------------

CREATE OR REPLACE FUNCTION public.create_appointment(
    p_clinic UUID,
    p_client UUID,
    p_professional UUID,
    p_service UUID,
    p_starts_at TIMESTAMPTZ,
    p_duration_minutes INTEGER DEFAULT NULL,
    p_notes TEXT DEFAULT NULL,
    p_request_id UUID DEFAULT NULL,
    p_status TEXT DEFAULT 'pending'
)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    sv public.services%ROWTYPE;
    v_dur INTEGER;
    v_err TEXT;
    v_buffer INTEGER;
    v_id UUID;
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin', 'receptionist']);

    IF p_status NOT IN ('pending', 'confirmed') THEN
        RAISE EXCEPTION 'Una cita nueva solo puede crearse pendiente o confirmada.' USING ERRCODE = 'BZ002';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.clients WHERE id = p_client AND clinic_id = p_clinic) THEN
        RAISE EXCEPTION 'Cliente no válido.' USING ERRCODE = 'BZ001';
    END IF;
    SELECT * INTO sv FROM public.services WHERE id = p_service AND clinic_id = p_clinic;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Servicio no válido.' USING ERRCODE = 'BZ001';
    END IF;
    IF p_request_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.requests WHERE id = p_request_id AND clinic_id = p_clinic) THEN
        RAISE EXCEPTION 'Solicitud no válida.' USING ERRCODE = 'BZ001';
    END IF;

    v_dur := COALESCE(p_duration_minutes, sv.duration_minutes);

    -- Serializa las reservas simultáneas del mismo profesional
    PERFORM pg_advisory_xact_lock(hashtextextended(p_professional::TEXT, 7));

    v_err := private.slot_error(p_clinic, p_professional, p_service, p_starts_at, v_dur,
                                NULL, FALSE, TRUE);
    IF v_err IS NOT NULL THEN
        RAISE EXCEPTION '%', v_err USING ERRCODE = 'BZ001';
    END IF;

    SELECT slot_buffer_minutes INTO v_buffer FROM public.clinic_settings WHERE clinic_id = p_clinic;

    BEGIN
        INSERT INTO public.appointments (
            clinic_id, client_id, professional_id, service_id,
            service_name, service_duration_minutes, service_price,
            starts_at, duration_minutes, buffer_minutes, status, notes,
            source, request_id, created_by
        ) VALUES (
            p_clinic, p_client, p_professional, p_service,
            sv.name, sv.duration_minutes, sv.price,
            p_starts_at, v_dur, v_buffer, p_status, NULLIF(btrim(p_notes), ''),
            CASE WHEN p_request_id IS NULL THEN 'internal' ELSE 'request' END,
            p_request_id, (SELECT auth.uid())
        ) RETURNING id INTO v_id;
    EXCEPTION
        WHEN exclusion_violation OR unique_violation THEN
            RAISE EXCEPTION 'Ese horario acaba de ser ocupado. Elige otro.' USING ERRCODE = 'BZ001';
    END;

    IF p_request_id IS NOT NULL THEN
        UPDATE public.requests SET client_id = p_client
        WHERE id = p_request_id AND clinic_id = p_clinic AND client_id IS DISTINCT FROM p_client;
    END IF;

    RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.update_appointment(
    p_id UUID,
    p_client UUID,
    p_professional UUID,
    p_service UUID,
    p_starts_at TIMESTAMPTZ,
    p_duration_minutes INTEGER,
    p_notes TEXT
)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    a public.appointments%ROWTYPE;
    sv public.services%ROWTYPE;
    v_time_changed BOOLEAN;
    v_core_changed BOOLEAN;
    v_err TEXT;
    v_buffer INTEGER;
BEGIN
    SELECT * INTO a FROM public.appointments WHERE id = p_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Cita no encontrada.' USING ERRCODE = 'P0002';
    END IF;
    PERFORM private.require_role(a.clinic_id, ARRAY['admin', 'receptionist']);

    v_time_changed := p_starts_at IS DISTINCT FROM a.starts_at
        OR p_duration_minutes IS DISTINCT FROM a.duration_minutes
        OR p_professional IS DISTINCT FROM a.professional_id;
    v_core_changed := v_time_changed
        OR p_service IS DISTINCT FROM a.service_id
        OR p_client IS DISTINCT FROM a.client_id;

    IF a.status IN ('cancelled', 'completed', 'no_show') AND v_core_changed THEN
        RAISE EXCEPTION 'Solo se pueden modificar las notas de una cita cancelada, realizada o no presentada. Cambia antes su estado.'
            USING ERRCODE = 'BZ002';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.clients WHERE id = p_client AND clinic_id = a.clinic_id) THEN
        RAISE EXCEPTION 'Cliente no válido.' USING ERRCODE = 'BZ001';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_professional::TEXT, 7));

    IF v_time_changed OR p_service IS DISTINCT FROM a.service_id THEN
        v_err := private.slot_error(a.clinic_id, p_professional, p_service, p_starts_at,
                                    p_duration_minutes, a.id, FALSE,
                                    p_service IS DISTINCT FROM a.service_id);
        IF v_err IS NOT NULL THEN
            RAISE EXCEPTION '%', v_err USING ERRCODE = 'BZ001';
        END IF;
    END IF;

    IF p_service IS DISTINCT FROM a.service_id THEN
        SELECT * INTO sv FROM public.services WHERE id = p_service AND clinic_id = a.clinic_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Servicio no válido.' USING ERRCODE = 'BZ001';
        END IF;
    END IF;

    SELECT slot_buffer_minutes INTO v_buffer FROM public.clinic_settings WHERE clinic_id = a.clinic_id;

    BEGIN
        UPDATE public.appointments SET
            client_id = p_client,
            professional_id = p_professional,
            service_id = CASE WHEN p_service IS DISTINCT FROM a.service_id THEN sv.id ELSE a.service_id END,
            service_name = CASE WHEN p_service IS DISTINCT FROM a.service_id THEN sv.name ELSE a.service_name END,
            service_duration_minutes = CASE WHEN p_service IS DISTINCT FROM a.service_id
                                            THEN sv.duration_minutes ELSE a.service_duration_minutes END,
            service_price = CASE WHEN p_service IS DISTINCT FROM a.service_id THEN sv.price ELSE a.service_price END,
            starts_at = p_starts_at,
            duration_minutes = p_duration_minutes,
            buffer_minutes = CASE WHEN v_time_changed THEN v_buffer ELSE a.buffer_minutes END,
            notes = NULLIF(btrim(p_notes), '')
        WHERE id = a.id;
    EXCEPTION
        WHEN exclusion_violation OR unique_violation THEN
            RAISE EXCEPTION 'Ese horario acaba de ser ocupado. Elige otro.' USING ERRCODE = 'BZ001';
    END;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_appointment_status(
    p_id UUID,
    p_status TEXT,
    p_reason TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    a public.appointments%ROWTYPE;
    v_ok BOOLEAN;
    v_err TEXT;
BEGIN
    SELECT * INTO a FROM public.appointments WHERE id = p_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Cita no encontrada.' USING ERRCODE = 'P0002';
    END IF;
    PERFORM private.require_role(a.clinic_id, ARRAY['admin', 'receptionist']);

    IF p_status NOT IN ('pending', 'confirmed', 'completed', 'cancelled', 'no_show') THEN
        RAISE EXCEPTION 'Estado no válido.' USING ERRCODE = 'BZ002';
    END IF;
    IF p_status = a.status THEN
        RETURN;
    END IF;

    v_ok := CASE a.status
        WHEN 'pending' THEN p_status IN ('confirmed', 'cancelled')
        WHEN 'confirmed' THEN p_status IN ('completed', 'no_show', 'cancelled', 'pending')
        WHEN 'completed' THEN p_status IN ('confirmed', 'no_show')
        WHEN 'no_show' THEN p_status IN ('confirmed', 'completed')
        WHEN 'cancelled' THEN p_status IN ('pending', 'confirmed')
        ELSE FALSE
    END;
    IF NOT v_ok THEN
        RAISE EXCEPTION 'No se puede pasar de "%" a "%".', a.status, p_status USING ERRCODE = 'BZ002';
    END IF;

    IF p_status IN ('completed', 'no_show') AND a.starts_at > NOW() THEN
        RAISE EXCEPTION 'Solo se puede marcar como realizada o no presentada una cita que ya ha empezado.'
            USING ERRCODE = 'BZ002';
    END IF;

    -- Reabrir una cita cancelada: el horario debe seguir libre
    IF a.status = 'cancelled' THEN
        PERFORM pg_advisory_xact_lock(hashtextextended(a.professional_id::TEXT, 7));
        v_err := private.slot_error(a.clinic_id, a.professional_id, a.service_id, a.starts_at,
                                    a.duration_minutes, a.id, FALSE, FALSE);
        IF v_err IS NOT NULL THEN
            RAISE EXCEPTION 'No se puede reabrir: %', v_err USING ERRCODE = 'BZ001';
        END IF;
    END IF;

    BEGIN
        UPDATE public.appointments SET
            status = p_status,
            cancelled_by = CASE WHEN p_status = 'cancelled' THEN 'clinic' ELSE NULL END,
            cancel_reason = CASE WHEN p_status = 'cancelled' THEN NULLIF(btrim(p_reason), '') ELSE NULL END
        WHERE id = a.id;
    EXCEPTION
        WHEN exclusion_violation OR unique_violation THEN
            RAISE EXCEPTION 'Ese horario acaba de ser ocupado.' USING ERRCODE = 'BZ001';
    END;
END;
$$;

CREATE OR REPLACE FUNCTION public.reassign_appointment(p_id UUID, p_new_professional UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    a public.appointments%ROWTYPE;
    v_err TEXT;
BEGIN
    SELECT * INTO a FROM public.appointments WHERE id = p_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Cita no encontrada.' USING ERRCODE = 'P0002';
    END IF;
    PERFORM private.require_role(a.clinic_id, ARRAY['admin', 'receptionist']);

    IF a.status NOT IN ('pending', 'confirmed') THEN
        RAISE EXCEPTION 'Solo se puede reasignar una cita pendiente o confirmada.' USING ERRCODE = 'BZ002';
    END IF;
    IF p_new_professional = a.professional_id THEN
        RAISE EXCEPTION 'La cita ya está asignada a ese profesional.' USING ERRCODE = 'BZ002';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_new_professional::TEXT, 7));
    v_err := private.slot_error(a.clinic_id, p_new_professional, a.service_id, a.starts_at,
                                a.duration_minutes, a.id, FALSE, FALSE);
    IF v_err IS NOT NULL THEN
        RAISE EXCEPTION '%', v_err USING ERRCODE = 'BZ001';
    END IF;

    BEGIN
        UPDATE public.appointments SET professional_id = p_new_professional WHERE id = a.id;
    EXCEPTION
        WHEN exclusion_violation THEN
            RAISE EXCEPTION 'Ese horario acaba de ser ocupado.' USING ERRCODE = 'BZ001';
    END;
END;
$$;

-- -----------------------------------------------------
-- Consultas auxiliares
-- -----------------------------------------------------

-- Búsqueda de clientes por nombre, teléfono o correo (respeta RLS: SECURITY INVOKER)
CREATE OR REPLACE FUNCTION public.search_clients(
    p_clinic UUID, p_query TEXT, p_limit INTEGER DEFAULT 20
)
RETURNS SETOF public.clients
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
    SELECT c.*
    FROM public.clients c
    WHERE c.clinic_id = p_clinic
      AND (
        COALESCE(btrim(p_query), '') = ''
        OR btrim(c.first_name || ' ' || c.last_name)
             ILIKE '%' || replace(replace(replace(btrim(p_query), '\', '\\'), '%', '\%'), '_', '\_') || '%'
        OR COALESCE(c.email, '')
             ILIKE '%' || replace(replace(replace(btrim(p_query), '\', '\\'), '%', '\%'), '_', '\_') || '%'
        OR (regexp_replace(p_query, '\D', '', 'g') <> ''
            AND c.phone_digits LIKE '%' || regexp_replace(p_query, '\D', '', 'g') || '%')
      )
    ORDER BY lower(c.last_name), lower(c.first_name)
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 20), 1), 50)
$$;

-- Posibles duplicados antes de crear un cliente (mismo correo, mismo teléfono o mismo nombre)
CREATE OR REPLACE FUNCTION public.find_similar_clients(
    p_clinic UUID, p_first TEXT, p_last TEXT, p_phone TEXT, p_email TEXT
)
RETURNS SETOF public.clients
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
    SELECT c.*
    FROM public.clients c
    WHERE c.clinic_id = p_clinic
      AND (
        (COALESCE(btrim(p_email), '') <> '' AND lower(c.email) = lower(btrim(p_email)))
        OR (char_length(regexp_replace(COALESCE(p_phone, ''), '\D', '', 'g')) >= 6
            AND c.phone_digits = regexp_replace(p_phone, '\D', '', 'g'))
        OR (lower(c.first_name) = lower(btrim(COALESCE(p_first, '')))
            AND lower(c.last_name) = lower(btrim(COALESCE(p_last, '')))
            AND btrim(COALESCE(p_first, '')) <> '')
      )
    LIMIT 5
$$;

-- Citas activas afectadas por una ausencia o cierre (aviso al registrarla)
CREATE OR REPLACE FUNCTION public.appointments_in_range(
    p_clinic UUID, p_professional UUID, p_start TIMESTAMPTZ, p_end TIMESTAMPTZ
)
RETURNS TABLE (
    id UUID, starts_at TIMESTAMPTZ, ends_at TIMESTAMPTZ, professional_id UUID,
    client_name TEXT, service_name TEXT, status TEXT
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin', 'receptionist']);
    RETURN QUERY
    SELECT a.id, a.starts_at, a.ends_at, a.professional_id,
           btrim(c.first_name || ' ' || c.last_name), a.service_name, a.status
    FROM public.appointments a
    JOIN public.clients c ON c.id = a.client_id
    WHERE a.clinic_id = p_clinic AND a.status IN ('pending', 'confirmed')
      AND (p_professional IS NULL OR a.professional_id = p_professional)
      AND tstzrange(a.starts_at, a.ends_at) && tstzrange(p_start, p_end)
    ORDER BY a.starts_at;
END;
$$;

-- Citas futuras que ya no encajan en el horario laboral/general ni en las ausencias
-- (por ejemplo tras cambiar un horario): hay que moverlas o cancelarlas manualmente.
CREATE OR REPLACE FUNCTION public.appointments_outside_schedule(
    p_clinic UUID, p_professional UUID DEFAULT NULL
)
RETURNS TABLE (
    id UUID, starts_at TIMESTAMPTZ, ends_at TIMESTAMPTZ, professional_id UUID,
    client_name TEXT, service_name TEXT, status TEXT, reason TEXT
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin', 'receptionist']);
    RETURN QUERY
    SELECT a.id, a.starts_at, a.ends_at, a.professional_id,
           btrim(c.first_name || ' ' || c.last_name), a.service_name, a.status,
           private.schedule_error(a.clinic_id, a.professional_id, a.starts_at, a.ends_at)
    FROM public.appointments a
    JOIN public.clients c ON c.id = a.client_id
    WHERE a.clinic_id = p_clinic AND a.status IN ('pending', 'confirmed')
      AND a.starts_at > NOW()
      AND (p_professional IS NULL OR a.professional_id = p_professional)
      AND private.schedule_error(a.clinic_id, a.professional_id, a.starts_at, a.ends_at) IS NOT NULL
    ORDER BY a.starts_at;
END;
$$;

-- -----------------------------------------------------
-- Permisos de ejecución (solo usuarios autenticados; las funciones validan el rol)
-- -----------------------------------------------------

DO $$
DECLARE
    f TEXT;
BEGIN
    FOREACH f IN ARRAY ARRAY[
        'public.get_availability(uuid,uuid,uuid,date,date,integer,uuid)',
        'public.find_available_professionals(uuid,uuid,timestamptz,integer,uuid)',
        'public.create_appointment(uuid,uuid,uuid,uuid,timestamptz,integer,text,uuid,text)',
        'public.update_appointment(uuid,uuid,uuid,uuid,timestamptz,integer,text)',
        'public.set_appointment_status(uuid,text,text)',
        'public.reassign_appointment(uuid,uuid)',
        'public.search_clients(uuid,text,integer)',
        'public.find_similar_clients(uuid,text,text,text,text)',
        'public.appointments_in_range(uuid,uuid,timestamptz,timestamptz)',
        'public.appointments_outside_schedule(uuid,uuid)'
    ]
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
    END LOOP;
END;
$$;

COMMIT;
