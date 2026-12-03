-- =====================================================
-- BIZFLOW - 14. Endurecimiento de seguridad (auditoría: A-01, A-02, M-04)
-- =====================================================
-- Requiere 07-13. Se puede ejecutar varias veces (idempotente). NO se ha ejecutado en ningún
-- proyecto real: léelo y ejecútalo tú en el SQL Editor de Supabase (ver docs/seguridad-correo-y-reservas.md).
--
-- A-01  Envío de correos por clínica DESHABILITADO por defecto. Solo la operación de plataforma
--       private.platform_set_clinic_email() (ejecutable únicamente por el propietario de la base de
--       datos, p. ej. `postgres` desde el SQL Editor) puede habilitarlo y fijar sus límites.
--       Límites transaccionales por clínica (hora/día), por cita y por destinatario, al encolar y al
--       enviar. Afectan a todos los tipos de correo (confirmaciones, recordatorios, avisos...).
-- A-02  Reservas públicas con verificación del cliente por enlace (doble opt-in). Si no se verifican
--       en `public_verify_minutes` (30 por defecto) caducan: se cancelan con cancelled_by = 'system',
--       liberan el hueco y se conserva el historial. Las caducadas no cuentan en el tope por clínica.
--       Una reserva falsa genera como máximo UN correo (el de verificación).
-- M-04  Validación estricta de direcciones de correo (private.is_valid_email) en clientes, reservas
--       públicas, solicitudes, correo de avisos de la clínica y en la cola de correos.
--
-- Cambio de comportamiento: tras ejecutar este script NINGUNA clínica envía correos ni tiene la reserva
-- online visible hasta que se habilita con la operación de plataforma (paso manual documentado).

BEGIN;

-- -----------------------------------------------------
-- M-04: validación estricta de correo
-- -----------------------------------------------------
-- Una sola dirección: parte local con letras, dígitos y . _ + ' - (sin empezar ni terminar en punto,
-- sin dos puntos seguidos), dominio con etiquetas alfanuméricas y guiones y TLD alfabético (o xn--).
-- Rechaza comas, punto y coma, espacios, comillas, <>, () y cualquier otro separador o formato
-- "Nombre <correo>". No admite direcciones con caracteres no ASCII (se documenta como limitación).
CREATE OR REPLACE FUNCTION private.is_valid_email(p_email TEXT)
RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $$
    SELECT p_email IS NOT NULL
       AND char_length(p_email) BETWEEN 6 AND 254
       AND char_length(split_part(p_email, '@', 1)) <= 64
       AND p_email !~ '\.\.'
       AND p_email ~ '^[A-Za-z0-9_](?:[A-Za-z0-9._+''-]{0,62}[A-Za-z0-9_+''-])?@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,63}|xn--[A-Za-z0-9-]{1,59})$'
$$;

-- Clave para limitar por persona: minúsculas, sin sufijo +etiqueta y, en Gmail, sin puntos.
CREATE OR REPLACE FUNCTION private.email_rate_key(p_email TEXT)
RETURNS TEXT
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $$
    SELECT CASE
        WHEN p_email IS NULL OR position('@' IN p_email) = 0 THEN lower(COALESCE(p_email, ''))
        ELSE (
            SELECT CASE WHEN d IN ('gmail.com', 'googlemail.com')
                        THEN replace(l, '.', '') || '@gmail.com'
                        ELSE l || '@' || d END
            FROM (SELECT split_part(split_part(lower(btrim(p_email)), '@', 1), '+', 1) AS l,
                         split_part(lower(btrim(p_email)), '@', 2) AS d) x
        )
    END
$$;

REVOKE ALL ON FUNCTION private.is_valid_email(TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.email_rate_key(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.is_valid_email(TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.email_rate_key(TEXT) TO authenticated, service_role;

-- Restricciones nuevas (NOT VALID: no fallan por datos antiguos; se aplican a todo lo nuevo o modificado).
-- Para revisar datos antiguos: ver docs/seguridad-correo-y-reservas.md.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'clients_email_strict') THEN
        ALTER TABLE public.clients ADD CONSTRAINT clients_email_strict
            CHECK (email IS NULL OR email = '' OR private.is_valid_email(email)) NOT VALID;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'clinic_settings_notification_email_strict') THEN
        ALTER TABLE public.clinic_settings ADD CONSTRAINT clinic_settings_notification_email_strict
            CHECK (notification_email IS NULL OR notification_email = '' OR private.is_valid_email(notification_email)) NOT VALID;
    END IF;
END;
$$;

-- -----------------------------------------------------
-- A-01: habilitación de correo por clínica y límites
-- -----------------------------------------------------
ALTER TABLE public.clinic_settings
    ADD COLUMN IF NOT EXISTS email_sending_enabled BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS email_max_per_hour INTEGER NOT NULL DEFAULT 40,
    ADD COLUMN IF NOT EXISTS email_max_per_day INTEGER NOT NULL DEFAULT 200,
    ADD COLUMN IF NOT EXISTS email_enabled_at TIMESTAMPTZ,
    -- A-02: minutos para que el cliente verifique una reserva online
    ADD COLUMN IF NOT EXISTS public_verify_minutes INTEGER NOT NULL DEFAULT 30;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'clinic_settings_email_limits_check') THEN
        ALTER TABLE public.clinic_settings ADD CONSTRAINT clinic_settings_email_limits_check
            CHECK (email_max_per_hour BETWEEN 1 AND 1000 AND email_max_per_day BETWEEN 1 AND 10000
                   AND email_max_per_hour <= email_max_per_day);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'clinic_settings_verify_minutes_check') THEN
        ALTER TABLE public.clinic_settings ADD CONSTRAINT clinic_settings_verify_minutes_check
            CHECK (public_verify_minutes BETWEEN 10 AND 120);
    END IF;
END;
$$;

-- Las columnas de correo NO se conceden a authenticated (las concesiones de 07/10 son por columna).
-- La clínica sí puede ajustar el plazo de verificación (10-120 min).
GRANT UPDATE (public_verify_minutes) ON public.clinic_settings TO authenticated;

-- Registro de las operaciones de plataforma (esquema privado, sin acceso desde la API)
CREATE TABLE IF NOT EXISTS private.platform_email_audit (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    db_user TEXT NOT NULL,
    clinic_id UUID NOT NULL,
    enabled BOOLEAN NOT NULL,
    max_per_hour INTEGER NOT NULL,
    max_per_day INTEGER NOT NULL,
    note TEXT
);
REVOKE ALL ON TABLE private.platform_email_audit FROM PUBLIC, anon, authenticated, service_role;

-- Guardia: las columnas de correo solo cambian dentro de la operación de plataforma. Ni un
-- administrador de clínica, ni la clave service_role, ni el rol de n8n pueden habilitar envíos.
CREATE OR REPLACE FUNCTION private.guard_email_settings()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_platform BOOLEAN := COALESCE(current_setting('bizflow.platform_op', TRUE), '') = 'on'
        AND current_user NOT IN ('anon', 'authenticated', 'service_role', 'authenticator', 'bizflow_n8n');
BEGIN
    IF v_platform THEN
        RETURN NEW;
    END IF;
    IF TG_OP = 'INSERT' THEN
        NEW.email_sending_enabled := FALSE;
        NEW.email_enabled_at := NULL;
        NEW.email_max_per_hour := 40;
        NEW.email_max_per_day := 200;
    ELSIF NEW.email_sending_enabled IS DISTINCT FROM OLD.email_sending_enabled
       OR NEW.email_max_per_hour IS DISTINCT FROM OLD.email_max_per_hour
       OR NEW.email_max_per_day IS DISTINCT FROM OLD.email_max_per_day
       OR NEW.email_enabled_at IS DISTINCT FROM OLD.email_enabled_at THEN
        RAISE EXCEPTION 'Solo la operación de plataforma puede cambiar el envío de correos de una clínica.'
            USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS clinic_settings_guard_email ON public.clinic_settings;
CREATE TRIGGER clinic_settings_guard_email
BEFORE INSERT OR UPDATE ON public.clinic_settings
FOR EACH ROW EXECUTE FUNCTION private.guard_email_settings();

-- Operación de plataforma (ejecútala tú en el SQL Editor; ver la documentación):
--   SELECT private.platform_set_clinic_email('<id-clinica>', TRUE, 40, 200, 'Alta revisada por Gonzalo');
CREATE OR REPLACE FUNCTION private.platform_set_clinic_email(
    p_clinic UUID,
    p_enabled BOOLEAN,
    p_max_per_hour INTEGER DEFAULT NULL,
    p_max_per_day INTEGER DEFAULT NULL,
    p_note TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    s public.clinic_settings%ROWTYPE;
BEGIN
    IF current_user IN ('anon', 'authenticated', 'service_role', 'authenticator', 'bizflow_n8n') THEN
        RAISE EXCEPTION 'Operación reservada a la plataforma.' USING ERRCODE = '42501';
    END IF;
    IF p_clinic IS NULL OR p_enabled IS NULL THEN
        RAISE EXCEPTION 'Indica la clínica y si se habilita el envío.' USING ERRCODE = '22023';
    END IF;

    PERFORM set_config('bizflow.platform_op', 'on', TRUE);
    UPDATE public.clinic_settings
    SET email_sending_enabled = p_enabled,
        email_max_per_hour = COALESCE(p_max_per_hour, email_max_per_hour),
        email_max_per_day = COALESCE(p_max_per_day, email_max_per_day),
        email_enabled_at = CASE WHEN p_enabled THEN NOW() ELSE NULL END
    WHERE clinic_id = p_clinic
    RETURNING * INTO s;
    PERFORM set_config('bizflow.platform_op', 'off', TRUE);

    IF s.clinic_id IS NULL THEN
        RAISE EXCEPTION 'Clínica no encontrada.' USING ERRCODE = 'P0002';
    END IF;

    INSERT INTO private.platform_email_audit (db_user, clinic_id, enabled, max_per_hour, max_per_day, note)
    VALUES (current_user, p_clinic, p_enabled, s.email_max_per_hour, s.email_max_per_day, left(p_note, 300));

    -- Al deshabilitar, nada pendiente sale ya de la cola
    IF NOT p_enabled THEN
        UPDATE public.email_outbox
        SET status = 'blocked', payload = '{}'::JSONB, last_error = 'Envío deshabilitado para la clínica'
        WHERE clinic_id = p_clinic AND status = 'pending';
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION private.platform_set_clinic_email(UUID, BOOLEAN, INTEGER, INTEGER, TEXT)
FROM PUBLIC, anon, authenticated, service_role;

-- -----------------------------------------------------
-- Cola de correos: nuevos estados y tipos
-- -----------------------------------------------------
ALTER TABLE public.email_outbox DROP CONSTRAINT IF EXISTS email_outbox_status_check;
ALTER TABLE public.email_outbox ADD CONSTRAINT email_outbox_status_check
    CHECK (status IN ('pending', 'sending', 'sent', 'failed', 'cancelled', 'blocked'));
ALTER TABLE public.email_outbox DROP CONSTRAINT IF EXISTS email_outbox_kind_check;
ALTER TABLE public.email_outbox ADD CONSTRAINT email_outbox_kind_check
    CHECK (kind IN (
        'clinic_requested', 'clinic_confirmed', 'clinic_modified', 'clinic_cancelled',
        'client_received', 'client_confirmed', 'client_modified', 'client_cancelled',
        'client_reminder', 'client_verify'));
CREATE INDEX IF NOT EXISTS email_outbox_clinic_created_idx ON public.email_outbox(clinic_id, created_at DESC);
CREATE INDEX IF NOT EXISTS email_outbox_clinic_claimed_idx ON public.email_outbox(clinic_id, claimed_at DESC)
    WHERE status IN ('sending', 'sent');

-- Encola un correo con todas las protecciones. Si algo no se cumple se registra como 'blocked'
-- (sin contenido) para que quede constancia, o no se registra nada si la clínica no tiene el envío
-- habilitado.
CREATE OR REPLACE FUNCTION private.queue_email(
    p_kind TEXT,
    p_appt public.appointments,
    p_to TEXT,
    p_payload JSONB,
    p_send_after TIMESTAMPTZ DEFAULT NOW(),
    p_dedupe TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    s public.clinic_settings%ROWTYPE;
    v_to TEXT := lower(btrim(COALESCE(p_to, '')));
    v_key TEXT;
    v_hour INTEGER;
    v_day INTEGER;
    v_n INTEGER;
    v_block TEXT;
BEGIN
    IF v_to = '' THEN
        RETURN;
    END IF;
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = p_appt.clinic_id;
    IF NOT FOUND OR NOT s.email_sending_enabled THEN
        RETURN;  -- A-01: clínica sin envío habilitado
    END IF;
    IF p_dedupe IS NOT NULL AND EXISTS (SELECT 1 FROM public.email_outbox o WHERE o.dedupe_key = p_dedupe) THEN
        RETURN;
    END IF;

    -- Serializa el recuento por clínica (límites transaccionales exactos)
    PERFORM pg_advisory_xact_lock(hashtextextended('bizflow-email:' || p_appt.clinic_id::TEXT, 0));

    IF NOT private.is_valid_email(v_to) THEN
        v_block := 'Dirección de correo no válida.';
    ELSE
        SELECT COUNT(*) FILTER (WHERE o.created_at > NOW() - INTERVAL '1 hour'), COUNT(*)
          INTO v_hour, v_day
        FROM public.email_outbox o
        WHERE o.clinic_id = p_appt.clinic_id
          AND o.created_at > NOW() - INTERVAL '24 hours'
          AND o.status NOT IN ('blocked', 'cancelled');

        IF v_hour >= s.email_max_per_hour THEN
            v_block := 'Límite de correos por hora de la clínica alcanzado.';
        ELSIF v_day >= s.email_max_per_day THEN
            v_block := 'Límite de correos por día de la clínica alcanzado.';
        ELSE
            SELECT COUNT(*) INTO v_n FROM public.email_outbox o
            WHERE o.appointment_id = p_appt.id AND o.created_at > NOW() - INTERVAL '24 hours'
              AND o.status NOT IN ('blocked', 'cancelled');
            IF v_n >= 10 THEN
                v_block := 'Límite de correos por cita alcanzado.';
            ELSE
                v_key := private.email_rate_key(v_to);
                SELECT COUNT(*) INTO v_n FROM public.email_outbox o
                WHERE o.clinic_id = p_appt.clinic_id AND o.created_at > NOW() - INTERVAL '24 hours'
                  AND o.status NOT IN ('blocked', 'cancelled')
                  AND private.email_rate_key(o.to_email) = v_key;
                IF v_n >= 8 THEN
                    v_block := 'Límite de correos por destinatario alcanzado.';
                END IF;
            END IF;
        END IF;
    END IF;

    IF v_block IS NOT NULL THEN
        INSERT INTO public.email_outbox (clinic_id, appointment_id, kind, to_email, status, send_after, payload, last_error)
        VALUES (p_appt.clinic_id, p_appt.id, p_kind, left(v_to, 254), 'blocked', p_send_after, '{}'::JSONB, v_block);
        RETURN;
    END IF;

    INSERT INTO public.email_outbox (clinic_id, appointment_id, kind, to_email, send_after, payload, dedupe_key)
    VALUES (p_appt.clinic_id, p_appt.id, p_kind, v_to, p_send_after, p_payload, p_dedupe)
    ON CONFLICT (dedupe_key) DO NOTHING;
END;
$$;
REVOKE ALL ON FUNCTION private.queue_email(TEXT, public.appointments, TEXT, JSONB, TIMESTAMPTZ, TEXT) FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------
-- A-02: verificación del cliente y caducidad de reservas públicas
-- -----------------------------------------------------
ALTER TABLE public.appointments
    ADD COLUMN IF NOT EXISTS client_verified_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS verify_deadline TIMESTAMPTZ;

-- Las reservas públicas anteriores a este script se consideran verificadas (no caducan de golpe)
UPDATE public.appointments
SET client_verified_at = created_at
WHERE source = 'public' AND client_verified_at IS NULL AND verify_deadline IS NULL;

ALTER TABLE public.appointments DROP CONSTRAINT IF EXISTS appointments_cancelled_by_check;
ALTER TABLE public.appointments ADD CONSTRAINT appointments_cancelled_by_check
    CHECK (cancelled_by IN ('clinic', 'client', 'system'));

CREATE INDEX IF NOT EXISTS appointments_unverified_idx ON public.appointments(verify_deadline)
    WHERE source = 'public' AND status = 'pending' AND client_verified_at IS NULL;

-- Tokens de verificación (solo hash, como los de cancelación)
CREATE TABLE IF NOT EXISTS public.appointment_verify_tokens (
    token_hash TEXT PRIMARY KEY,
    clinic_id UUID NOT NULL,
    appointment_id UUID NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    expires_at TIMESTAMPTZ NOT NULL,
    FOREIGN KEY (appointment_id, clinic_id)
        REFERENCES public.appointments(id, clinic_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS verify_tokens_appt_idx ON public.appointment_verify_tokens(appointment_id);
ALTER TABLE public.appointment_verify_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.appointment_verify_tokens FROM PUBLIC, anon, authenticated;

-- Cancela (caduca) reservas públicas no verificadas cuyo plazo ha vencido. Conserva la cita y su
-- historial (actor 'system'); el hueco queda libre. Devuelve cuántas ha caducado.
CREATE OR REPLACE FUNCTION private.expire_public_bookings(p_clinic UUID DEFAULT NULL)
RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_n INTEGER;
BEGIN
    UPDATE public.appointments a
    SET status = 'cancelled', cancelled_by = 'system',
        cancel_reason = 'Caducada: el cliente no verificó la reserva a tiempo.'
    WHERE a.source = 'public' AND a.status = 'pending' AND a.client_verified_at IS NULL
      AND a.verify_deadline <= NOW()
      AND (p_clinic IS NULL OR a.clinic_id = p_clinic);
    GET DIAGNOSTICS v_n = ROW_COUNT;
    RETURN v_n;
END;
$$;
REVOKE ALL ON FUNCTION private.expire_public_bookings(UUID) FROM PUBLIC, anon, authenticated;

-- Punto de entrada para la tarea programada (pg_cron) o para service_role
CREATE OR REPLACE FUNCTION public.expire_unverified_bookings()
RETURNS INTEGER
LANGUAGE sql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$ SELECT private.expire_public_bookings(NULL) $$;
REVOKE ALL ON FUNCTION public.expire_unverified_bookings() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.expire_unverified_bookings() TO service_role;

-- Antes de insertar o mover una cita, caduca las reservas no verificadas y vencidas que estorben
-- (mismo profesional y horario, o mismo cliente y hora). Así el hueco queda libre exactamente al
-- vencer el plazo, aunque la tarea programada aún no se haya ejecutado.
CREATE OR REPLACE FUNCTION private.appointments_expire_overlapping()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    -- Si la clínica cambia el estado de una reserva online sin verificar (la confirma, la marca como
    -- realizada o la reabre), la asume ella: deja de tener plazo de verificación y nunca caducará.
    -- Solo la cancelación conserva el plazo (es irrelevante una vez cancelada).
    IF TG_OP = 'UPDATE' AND NEW.source = 'public' AND NEW.client_verified_at IS NULL
       AND NEW.verify_deadline IS NOT NULL
       AND NEW.status IS DISTINCT FROM OLD.status AND NEW.status <> 'cancelled' THEN
        NEW.verify_deadline := NULL;
    END IF;
    IF NEW.status <> 'cancelled' AND (TG_OP = 'INSERT'
        OR NEW.starts_at IS DISTINCT FROM OLD.starts_at
        OR NEW.duration_minutes IS DISTINCT FROM OLD.duration_minutes
        OR NEW.professional_id IS DISTINCT FROM OLD.professional_id
        OR NEW.status IS DISTINCT FROM OLD.status) THEN
        UPDATE public.appointments a
        SET status = 'cancelled', cancelled_by = 'system',
            cancel_reason = 'Caducada: el cliente no verificó la reserva a tiempo.'
        WHERE a.id <> NEW.id
          AND a.source = 'public' AND a.status = 'pending' AND a.client_verified_at IS NULL
          AND a.verify_deadline <= NOW()
          AND ((a.professional_id = NEW.professional_id
                AND tstzrange(a.starts_at, a.blocked_until)
                    && tstzrange(NEW.starts_at, NEW.starts_at + (NEW.duration_minutes + NEW.buffer_minutes) * INTERVAL '1 minute'))
               OR (a.client_id = NEW.client_id AND a.starts_at = NEW.starts_at));
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.appointments_expire_overlapping() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS appointments_expire_overlapping ON public.appointments;
CREATE TRIGGER appointments_expire_overlapping BEFORE INSERT OR UPDATE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION private.appointments_expire_overlapping();

-- slot_error y availability_slots (09) ignoran las reservas no verificadas ya vencidas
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
          AND NOT (a.source = 'public' AND a.status = 'pending' AND a.client_verified_at IS NULL
                   AND a.verify_deadline <= NOW())
          AND (p_exclude IS NULL OR a.id <> p_exclude)
          AND tstzrange(a.starts_at, a.blocked_until)
              && tstzrange(p_start, v_end + s.slot_buffer_minutes * INTERVAL '1 minute')
    ) THEN
        RETURN 'El profesional ya tiene una cita en ese horario (o no se respeta el margen entre citas).';
    END IF;

    RETURN NULL;
END;
$$;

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
              AND NOT (a.source = 'public' AND a.status = 'pending' AND a.client_verified_at IS NULL
                       AND a.verify_deadline <= NOW())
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

-- -----------------------------------------------------
-- Trigger de avisos (10) adaptado a la verificación y a la caducidad
-- -----------------------------------------------------
CREATE OR REPLACE FUNCTION private.appointments_notify()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    s public.clinic_settings%ROWTYPE;
    v_client_email TEXT;
    v_client_name TEXT;
    v_payload JSONB;
    v_event TEXT;          -- requested | confirmed | modified | cancelled
    v_changed BOOLEAN;
    v_title TEXT;
    v_when TEXT;
    v_old_when TEXT;
    v_tz TEXT;
    v_unverified BOOLEAN := NEW.source = 'public' AND NEW.client_verified_at IS NULL;
BEGIN
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = NEW.clinic_id;
    SELECT lower(NULLIF(btrim(cl.email), '')), btrim(cl.first_name || ' ' || cl.last_name)
      INTO v_client_email, v_client_name
    FROM public.clients cl WHERE cl.id = NEW.client_id;
    SELECT timezone INTO v_tz FROM public.clinics WHERE id = NEW.clinic_id;

    v_when := private.fmt_date_es(NEW.starts_at, v_tz) || ' a las ' || private.fmt_time(NEW.starts_at, v_tz);

    -- Reserva online sin verificar: un único correo (el de verificación) y nada más
    IF TG_OP = 'INSERT' AND v_unverified AND NEW.status = 'pending' THEN
        IF v_client_email IS NOT NULL THEN
            PERFORM private.queue_email('client_verify', NEW, v_client_email,
                private.appointment_payload(NEW) || jsonb_build_object('event', 'verify',
                    'verify_deadline', NEW.verify_deadline));
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        v_event := CASE WHEN NEW.status = 'confirmed' THEN 'confirmed' ELSE 'requested' END;
    ELSE
        -- Caducidad automática: sin notificaciones ni correos; se anula lo que quede en cola
        IF NEW.status = 'cancelled' AND OLD.status <> 'cancelled' AND NEW.cancelled_by = 'system' THEN
            UPDATE public.email_outbox
            SET status = 'cancelled', payload = '{}'::JSONB, last_error = 'Reserva caducada sin verificar'
            WHERE appointment_id = NEW.id AND status = 'pending';
            RETURN NEW;
        END IF;

        IF OLD.client_verified_at IS NULL AND NEW.client_verified_at IS NOT NULL
           AND NEW.status = 'pending' AND OLD.verify_deadline IS NOT NULL THEN
            -- El cliente acaba de verificar: para la clínica es una nueva solicitud
            v_event := 'requested';
        ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
            IF NEW.status = 'confirmed' THEN v_event := 'confirmed';
            ELSIF NEW.status = 'cancelled' THEN v_event := 'cancelled';
            END IF;
        ELSIF NEW.status IN ('pending', 'confirmed') THEN
            v_changed := NEW.starts_at IS DISTINCT FROM OLD.starts_at
                OR NEW.duration_minutes IS DISTINCT FROM OLD.duration_minutes
                OR NEW.professional_id IS DISTINCT FROM OLD.professional_id
                OR NEW.service_name IS DISTINCT FROM OLD.service_name;
            IF v_changed THEN v_event := 'modified'; END IF;
        END IF;

        -- Cualquier cambio de hora o de estado invalida los recordatorios pendientes
        IF NEW.starts_at IS DISTINCT FROM OLD.starts_at OR NEW.status IS DISTINCT FROM OLD.status THEN
            UPDATE public.email_outbox
            SET status = 'cancelled', last_error = 'Invalidado por un cambio en la cita', payload = '{}'::JSONB
            WHERE appointment_id = NEW.id AND kind = 'client_reminder' AND status IN ('pending', 'sending');
        END IF;
    END IF;

    IF v_event IS NOT NULL THEN
        v_payload := private.appointment_payload(NEW) || jsonb_build_object('event', v_event);
        IF TG_OP = 'UPDATE' AND v_event = 'modified' THEN
            v_old_when := private.fmt_date_es(OLD.starts_at, v_tz) || ' a las ' || private.fmt_time(OLD.starts_at, v_tz);
            v_payload := v_payload || jsonb_build_object('previous_when', v_old_when);
        END IF;

        v_title := CASE v_event
            WHEN 'requested' THEN CASE WHEN NEW.source = 'public' THEN 'Nueva reserva online' ELSE 'Nueva cita pendiente' END
            WHEN 'confirmed' THEN 'Cita confirmada'
            WHEN 'modified' THEN 'Cita modificada'
            ELSE 'Cita cancelada' END;

        INSERT INTO public.notifications (clinic_id, appointment_id, kind, title, body)
        VALUES (NEW.clinic_id, NEW.id, 'appointment_' || CASE v_event WHEN 'requested' THEN 'requested' ELSE v_event END,
                v_title,
                v_client_name || ' · ' || NEW.service_name || ' · ' || v_when
                    || CASE WHEN v_event = 'cancelled' AND NEW.cancelled_by = 'client' THEN ' (cancelada por el cliente)' ELSE '' END);

        -- Aviso a la clínica
        PERFORM private.queue_email('clinic_' || v_event, NEW, s.notification_email, v_payload);

        -- Aviso al cliente. Una reserva online sin verificar no genera más correos al cliente salvo
        -- que la propia clínica la confirme (por ejemplo, tras hablar con él por teléfono).
        IF s.send_client_emails AND v_client_email IS NOT NULL
           AND (NOT v_unverified OR v_event = 'confirmed') THEN
            PERFORM private.queue_email(
                CASE v_event WHEN 'requested' THEN 'client_received' ELSE 'client_' || v_event END,
                NEW, v_client_email, v_payload);
        END IF;
    END IF;

    -- Recordatorio 24 h antes (solo citas confirmadas con más de 24 h por delante)
    IF NEW.status = 'confirmed' AND NEW.reminder_for IS NULL
       AND s.send_client_emails AND v_client_email IS NOT NULL
       AND NEW.starts_at - INTERVAL '24 hours' > NOW()
       AND (TG_OP = 'INSERT'
            OR NEW.starts_at IS DISTINCT FROM OLD.starts_at
            OR NEW.status IS DISTINCT FROM OLD.status) THEN
        PERFORM private.queue_email(
            'client_reminder', NEW, v_client_email,
            private.appointment_payload(NEW) || jsonb_build_object('event', 'reminder'),
            NEW.starts_at - INTERVAL '24 hours',
            'reminder:' || NEW.id || ':' || extract(epoch FROM NEW.starts_at)::BIGINT);
    END IF;

    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.appointments_notify() FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------
-- Reclamación de correos (10) con límites de envío, habilitación y verificación
-- -----------------------------------------------------
CREATE OR REPLACE FUNCTION public.claim_email_outbox(p_limit INTEGER DEFAULT 10, p_base_url TEXT DEFAULT NULL)
RETURNS TABLE (id BIGINT, kind TEXT, to_email TEXT, payload JSONB)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    r RECORD;
    a public.appointments%ROWTYPE;
    s public.clinic_settings%ROWTYPE;
    v_found BOOLEAN;
    v_token TEXT;
    v_base TEXT := NULLIF(regexp_replace(COALESCE(p_base_url, ''), '/+$', ''), '');
    v_payload JSONB;
    v_hour INTEGER;
    v_day INTEGER;
BEGIN
    IF p_limit IS NULL OR p_limit < 1 OR p_limit > 50 THEN p_limit := 10; END IF;
    -- Solo URLs http(s) simples (sin espacios, comillas ni parámetros) como base de los enlaces
    IF v_base IS NOT NULL AND v_base !~ '^https?://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$' THEN
        v_base := NULL;
    END IF;

    -- Una sola reclamación a la vez: los recuentos de envío por clínica son exactos
    PERFORM pg_advisory_xact_lock(hashtextextended('bizflow-claim', 0));

    -- Caducidad de reservas no verificadas (n8n llama a esta función cada minuto)
    PERFORM private.expire_public_bookings(NULL);

    -- Recupera envíos que quedaron colgados (n8n cayó a mitad)
    UPDATE public.email_outbox o
    SET status = CASE WHEN o.attempts >= 5 THEN 'failed' ELSE 'pending' END,
        last_error = 'Envío sin confirmar tras 15 minutos'
    WHERE o.status = 'sending' AND o.claimed_at < NOW() - INTERVAL '15 minutes';

    FOR r IN
        SELECT o.* FROM public.email_outbox o
        WHERE o.status = 'pending' AND o.send_after <= NOW()
        ORDER BY o.send_after, o.id
        LIMIT p_limit
        FOR UPDATE SKIP LOCKED
    LOOP
        v_payload := r.payload;

        SELECT * INTO s FROM public.clinic_settings cs WHERE cs.clinic_id = r.clinic_id;
        IF NOT FOUND OR NOT s.email_sending_enabled THEN
            UPDATE public.email_outbox SET status = 'blocked', payload = '{}'::JSONB,
                last_error = 'Envío deshabilitado para la clínica' WHERE email_outbox.id = r.id;
            CONTINUE;
        END IF;
        IF NOT private.is_valid_email(r.to_email) THEN
            UPDATE public.email_outbox SET status = 'blocked', payload = '{}'::JSONB,
                last_error = 'Dirección de correo no válida.' WHERE email_outbox.id = r.id;
            CONTINUE;
        END IF;

        -- Límite de ENVÍO por clínica (cubre confirmaciones, recordatorios y demás)
        SELECT COUNT(*) FILTER (WHERE o.claimed_at > NOW() - INTERVAL '1 hour'), COUNT(*)
          INTO v_hour, v_day
        FROM public.email_outbox o
        WHERE o.clinic_id = r.clinic_id AND o.status IN ('sending', 'sent')
          AND o.claimed_at > NOW() - INTERVAL '24 hours';
        IF v_hour >= s.email_max_per_hour OR v_day >= s.email_max_per_day THEN
            UPDATE public.email_outbox SET send_after = NOW() + INTERVAL '15 minutes',
                last_error = 'Aplazado: límite de envío de la clínica' WHERE email_outbox.id = r.id;
            CONTINUE;
        END IF;

        v_found := FALSE;
        IF r.appointment_id IS NOT NULL THEN
            SELECT * INTO a FROM public.appointments x WHERE x.id = r.appointment_id;
            v_found := FOUND;
        END IF;

        -- El recordatorio solo se envía si la cita sigue confirmada, con la misma hora y en el futuro
        IF r.kind = 'client_reminder' AND (
               NOT v_found OR a.status <> 'confirmed' OR a.starts_at <= NOW()
               OR a.starts_at IS DISTINCT FROM (r.payload ->> 'starts_at')::TIMESTAMPTZ) THEN
            UPDATE public.email_outbox SET status = 'cancelled', payload = '{}'::JSONB,
                last_error = 'La cita ya no requiere recordatorio' WHERE email_outbox.id = r.id;
            CONTINUE;
        END IF;

        -- Verificación de una reserva online: enlace nuevo con caducidad = plazo de la reserva
        IF r.kind = 'client_verify' THEN
            IF NOT v_found OR a.status <> 'pending' OR a.client_verified_at IS NOT NULL
               OR a.verify_deadline IS NULL OR a.verify_deadline <= NOW() OR v_base IS NULL THEN
                UPDATE public.email_outbox SET status = 'cancelled', payload = '{}'::JSONB,
                    last_error = CASE WHEN v_base IS NULL THEN 'Falta la URL pública' ELSE 'La reserva ya no requiere verificación' END
                WHERE email_outbox.id = r.id;
                CONTINUE;
            END IF;
            v_token := replace(translate(encode(gen_random_bytes(32), 'base64'), '+/=', '-_'), E'\n', '');
            INSERT INTO public.appointment_verify_tokens (token_hash, clinic_id, appointment_id, expires_at)
            VALUES (encode(digest(v_token, 'sha256'), 'hex'), a.clinic_id, a.id, a.verify_deadline);
            v_payload := v_payload || jsonb_build_object(
                'verify_url', v_base || '/verificar/' || v_token,
                'verify_minutes', s.public_verify_minutes,
                'verify_deadline_text', private.fmt_time(a.verify_deadline,
                    (SELECT c.timezone FROM public.clinics c WHERE c.id = a.clinic_id)));
        END IF;

        -- Enlace de cancelación para el cliente (si la cita sigue activa y hay URL base)
        IF r.kind IN ('client_received', 'client_confirmed', 'client_modified', 'client_reminder')
           AND v_base IS NOT NULL AND v_found
           AND a.status IN ('pending', 'confirmed') AND a.starts_at > NOW() THEN
            v_token := replace(translate(encode(gen_random_bytes(32), 'base64'), '+/=', '-_'), E'\n', '');
            INSERT INTO public.appointment_cancel_tokens (token_hash, clinic_id, appointment_id, expires_at)
            VALUES (encode(digest(v_token, 'sha256'), 'hex'), a.clinic_id, a.id, a.starts_at);
            v_payload := v_payload || jsonb_build_object(
                'cancel_url', v_base || '/cancelar/' || v_token,
                'cancel_deadline_hours', s.cancellation_deadline_hours);
        END IF;

        UPDATE public.email_outbox
        SET status = 'sending', claimed_at = NOW(), attempts = attempts + 1
        WHERE email_outbox.id = r.id;

        id := r.id; kind := r.kind; to_email := r.to_email; payload := v_payload;
        RETURN NEXT;
    END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) TO service_role;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'bizflow_n8n') THEN
        GRANT EXECUTE ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) TO bizflow_n8n;
    END IF;
END;
$$;

-- -----------------------------------------------------
-- Verificación por el cliente (solo service_role; la llama la Edge Function)
-- -----------------------------------------------------
CREATE OR REPLACE FUNCTION private.appointment_by_verify_token(p_token TEXT)
RETURNS public.appointments
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    a public.appointments%ROWTYPE;
BEGIN
    IF p_token IS NULL OR p_token !~ '^[A-Za-z0-9_-]{43}$' THEN
        RETURN NULL;
    END IF;
    SELECT x.* INTO a
    FROM public.appointment_verify_tokens t
    JOIN public.appointments x ON x.id = t.appointment_id AND x.clinic_id = t.clinic_id
    WHERE t.token_hash = encode(digest(p_token, 'sha256'), 'hex')
      AND t.expires_at > NOW() - INTERVAL '1 day';
    IF NOT FOUND THEN RETURN NULL; END IF;
    RETURN a;
END;
$$;
REVOKE ALL ON FUNCTION private.appointment_by_verify_token(TEXT) FROM PUBLIC, anon, authenticated;

-- Estado de una reserva a partir del enlace (sin datos personales)
CREATE OR REPLACE FUNCTION public.public_verify_info(p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    a public.appointments%ROWTYPE;
    c public.clinics%ROWTYPE;
BEGIN
    a := private.appointment_by_verify_token(p_token);
    IF a.id IS NULL THEN
        RETURN jsonb_build_object('found', FALSE);
    END IF;
    SELECT * INTO c FROM public.clinics WHERE id = a.clinic_id;
    RETURN jsonb_build_object(
        'found', TRUE,
        'state', CASE
            WHEN a.client_verified_at IS NOT NULL AND a.status <> 'cancelled' THEN 'verified'
            WHEN a.status = 'cancelled' AND a.cancelled_by = 'system' THEN 'expired'
            WHEN a.status = 'cancelled' THEN 'cancelled'
            WHEN a.status = 'pending' AND a.verify_deadline <= NOW() THEN 'expired'
            WHEN a.status = 'pending' THEN 'pending'
            ELSE 'verified' END,
        'clinic_name', c.name,
        'service_name', a.service_name,
        'professional_name', (SELECT btrim(p.first_name || ' ' || p.last_name) FROM public.professionals p WHERE p.id = a.professional_id),
        'date_text', private.fmt_date_es(a.starts_at, c.timezone),
        'time_text', private.fmt_time(a.starts_at, c.timezone),
        'deadline_text', CASE WHEN a.verify_deadline IS NOT NULL THEN private.fmt_time(a.verify_deadline, c.timezone) END
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.public_verify_booking(p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    a public.appointments%ROWTYPE;
BEGIN
    a := private.appointment_by_verify_token(p_token);
    IF a.id IS NULL THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'not_found', 'error', 'Enlace no válido o caducado.');
    END IF;
    SELECT * INTO a FROM public.appointments WHERE id = a.id FOR UPDATE;

    IF a.client_verified_at IS NOT NULL AND a.status <> 'cancelled' THEN
        RETURN jsonb_build_object('ok', TRUE, 'already', TRUE);
    END IF;
    IF a.status = 'cancelled' THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', CASE WHEN a.cancelled_by = 'system' THEN 'expired' ELSE 'cancelled' END,
            'error', CASE WHEN a.cancelled_by = 'system'
                          THEN 'El plazo para confirmar la reserva ha terminado y el hueco se ha liberado. Puedes hacer una reserva nueva.'
                          ELSE 'Esta reserva ya está cancelada.' END);
    END IF;
    IF a.status <> 'pending' THEN
        RETURN jsonb_build_object('ok', TRUE, 'already', TRUE);
    END IF;
    -- Sin plazo = la clínica ya la asumió (la confirmó o la reabrió): confirmar es inofensivo
    IF a.verify_deadline IS NOT NULL AND a.verify_deadline <= NOW() THEN
        PERFORM private.expire_public_bookings(a.clinic_id);
        RETURN jsonb_build_object('ok', FALSE, 'code', 'expired',
            'error', 'El plazo para confirmar la reserva ha terminado y el hueco se ha liberado. Puedes hacer una reserva nueva.');
    END IF;

    UPDATE public.appointments SET client_verified_at = NOW() WHERE id = a.id;
    RETURN jsonb_build_object('ok', TRUE);
END;
$$;

REVOKE ALL ON FUNCTION public.public_verify_info(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.public_verify_booking(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.public_verify_info(TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.public_verify_booking(TEXT) TO service_role;

-- -----------------------------------------------------
-- Reserva pública (11): requiere correo habilitado, verificación y límites revisados
-- -----------------------------------------------------
CREATE OR REPLACE FUNCTION public.public_clinic_info(p_slug TEXT)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    c public.clinics%ROWTYPE;
    s public.clinic_settings%ROWTYPE;
BEGIN
    IF p_slug IS NULL OR p_slug !~ '^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$' THEN
        RETURN jsonb_build_object('found', FALSE);
    END IF;

    SELECT * INTO c FROM public.clinics WHERE slug = p_slug;
    IF NOT FOUND THEN RETURN jsonb_build_object('found', FALSE); END IF;
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = c.id;
    -- Sin envío de correos no se puede verificar al cliente: la reserva online no está disponible
    IF NOT FOUND OR NOT s.public_booking_enabled OR NOT s.email_sending_enabled THEN
        RETURN jsonb_build_object('found', FALSE);
    END IF;

    RETURN jsonb_build_object(
        'found', TRUE,
        'clinic', jsonb_build_object(
            'name', c.name,
            'slug', c.slug,
            'description', c.description,
            'address', c.address,
            'phone', c.contact_phone,
            'email', c.contact_email,
            'timezone', c.timezone
        ),
        'branding', jsonb_build_object(
            'logo_url', s.logo_url,
            'cover_url', s.cover_url,
            'primary_color', s.primary_color,
            'accent_color', s.accent_color,
            'welcome_message', s.welcome_message
        ),
        'booking', jsonb_build_object(
            'cancellation_deadline_hours', s.cancellation_deadline_hours,
            'cancellation_policy', s.cancellation_policy,
            'min_notice_hours', s.min_notice_hours,
            'max_advance_days', s.max_advance_days,
            'verify_minutes', s.public_verify_minutes
        ),
        'services', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'id', sv.id, 'name', sv.name, 'description', sv.description,
                'duration_minutes', sv.duration_minutes, 'price', sv.price
            ) ORDER BY sv.name)
            FROM public.services sv
            WHERE sv.clinic_id = c.id AND sv.active
              AND EXISTS (
                  SELECT 1 FROM public.professional_services ps
                  JOIN public.professionals p ON p.id = ps.professional_id
                  WHERE ps.service_id = sv.id AND p.active)
        ), '[]'::JSONB),
        'professionals', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'id', p.id,
                'name', btrim(p.first_name || ' ' || p.last_name),
                'specialty', p.specialty,
                'service_ids', (SELECT COALESCE(jsonb_agg(ps.service_id), '[]'::JSONB)
                                FROM public.professional_services ps WHERE ps.professional_id = p.id)
            ) ORDER BY p.first_name, p.last_name)
            FROM public.professionals p
            WHERE p.clinic_id = c.id AND p.active
              AND EXISTS (SELECT 1 FROM public.professional_services ps WHERE ps.professional_id = p.id)
        ), '[]'::JSONB),
        'hours', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'weekday', h.weekday, 'start_minute', h.start_minute, 'end_minute', h.end_minute
            ) ORDER BY h.weekday, h.start_minute)
            FROM public.clinic_working_hours h WHERE h.clinic_id = c.id
        ), '[]'::JSONB)
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.public_availability(
    p_slug TEXT, p_service UUID, p_professional UUID, p_from DATE, p_to DATE
)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    c public.clinics%ROWTYPE;
    s public.clinic_settings%ROWTYPE;
    v_dur INTEGER;
    v_slots JSONB;
BEGIN
    IF p_slug IS NULL OR p_service IS NULL OR p_from IS NULL OR p_to IS NULL THEN
        RETURN jsonb_build_object('ok', FALSE, 'error', 'Datos incompletos.');
    END IF;
    IF p_to < p_from OR p_to - p_from > 13 THEN
        RETURN jsonb_build_object('ok', FALSE, 'error', 'El intervalo de fechas no es válido (máximo 14 días).');
    END IF;

    SELECT * INTO c FROM public.clinics WHERE slug = p_slug;
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', FALSE, 'error', 'Clínica no encontrada.'); END IF;
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = c.id;
    IF NOT FOUND OR NOT s.public_booking_enabled OR NOT s.email_sending_enabled THEN
        RETURN jsonb_build_object('ok', FALSE, 'error', 'Clínica no encontrada.');
    END IF;

    SELECT sv.duration_minutes INTO v_dur FROM public.services sv
    WHERE sv.id = p_service AND sv.clinic_id = c.id AND sv.active;
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', FALSE, 'error', 'Servicio no disponible.'); END IF;

    IF p_professional IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.professionals p WHERE p.id = p_professional AND p.clinic_id = c.id AND p.active
    ) THEN
        RETURN jsonb_build_object('ok', FALSE, 'error', 'Profesional no disponible.');
    END IF;

    SELECT COALESCE(jsonb_agg(x.slot_start ORDER BY x.slot_start), '[]'::JSONB) INTO v_slots
    FROM (
        SELECT DISTINCT sl.slot_start
        FROM private.availability_slots(c.id, p_service, p_professional, p_from, p_to, v_dur, TRUE, NULL) sl
    ) x;

    RETURN jsonb_build_object('ok', TRUE, 'timezone', c.timezone, 'duration_minutes', v_dur, 'slots', v_slots);
END;
$$;

CREATE OR REPLACE FUNCTION public.public_create_booking(
    p_slug TEXT,
    p_service UUID,
    p_professional UUID,
    p_starts_at TIMESTAMPTZ,
    p_first_name TEXT,
    p_last_name TEXT,
    p_phone TEXT,
    p_email TEXT
)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    c public.clinics%ROWTYPE;
    s public.clinic_settings%ROWTYPE;
    sv public.services%ROWTYPE;
    v_first TEXT;
    v_last TEXT;
    v_phone TEXT;
    v_email TEXT;
    v_key TEXT;
    v_client UUID;
    v_prof UUID;
    v_prof_name TEXT;
    v_candidate UUID;
    v_appt UUID;
    v_chosen BOOLEAN := FALSE;
BEGIN
    -- Normalización y validación de los datos del cliente
    v_first := btrim(regexp_replace(COALESCE(p_first_name, ''), '[\x00-\x1f\x7f]', '', 'g'));
    v_last := btrim(regexp_replace(COALESCE(p_last_name, ''), '[\x00-\x1f\x7f]', '', 'g'));
    v_phone := btrim(COALESCE(p_phone, ''));
    v_email := lower(btrim(COALESCE(p_email, '')));

    IF char_length(v_first) NOT BETWEEN 1 AND 80 OR char_length(v_last) > 120 THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'invalid', 'error', 'Indica tu nombre.');
    END IF;
    IF v_phone !~ '^[0-9+()\s.-]{7,30}$' OR char_length(regexp_replace(v_phone, '\D', '', 'g')) NOT BETWEEN 7 AND 15 THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'invalid', 'error', 'Indica un teléfono válido.');
    END IF;
    IF NOT private.is_valid_email(v_email) THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'invalid', 'error', 'Indica un correo electrónico válido.');
    END IF;
    IF p_starts_at IS NULL OR p_service IS NULL THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'invalid', 'error', 'Datos incompletos.');
    END IF;

    SELECT * INTO c FROM public.clinics WHERE slug = p_slug;
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', FALSE, 'code', 'not_found', 'error', 'Clínica no encontrada.'); END IF;
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = c.id;
    IF NOT FOUND OR NOT s.public_booking_enabled OR NOT s.email_sending_enabled THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'not_found', 'error', 'Clínica no encontrada.');
    END IF;

    SELECT * INTO sv FROM public.services WHERE id = p_service AND clinic_id = c.id AND active;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'unavailable', 'error', 'El servicio no está disponible.');
    END IF;

    -- Libera huecos de reservas no verificadas vencidas de esta clínica
    PERFORM private.expire_public_bookings(c.id);

    -- Tope de reservas públicas ACTIVAS creadas en la última hora (no cuenta canceladas ni caducadas)
    IF (SELECT COUNT(*) FROM public.appointments a
        WHERE a.clinic_id = c.id AND a.source = 'public' AND a.status <> 'cancelled'
          AND a.created_at > NOW() - INTERVAL '1 hour') >= 40 THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'busy',
            'error', 'Estamos recibiendo muchas reservas. Inténtalo de nuevo en unos minutos.');
    END IF;

    -- Límites por persona (la clave ignora mayúsculas, alias +etiqueta y puntos de Gmail)
    v_key := private.email_rate_key(v_email);
    IF EXISTS (
        SELECT 1 FROM public.appointments a JOIN public.clients cl ON cl.id = a.client_id
        WHERE a.clinic_id = c.id AND a.source = 'public' AND a.status = 'pending'
          AND a.client_verified_at IS NULL AND a.verify_deadline > NOW()
          AND cl.email IS NOT NULL AND private.email_rate_key(cl.email) = v_key
    ) THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'pending_verification',
            'error', 'Ya tienes una reserva pendiente de confirmar. Revisa tu correo (también la carpeta de spam).');
    END IF;
    IF (SELECT COUNT(*) FROM public.appointments a JOIN public.clients cl ON cl.id = a.client_id
        WHERE a.clinic_id = c.id AND a.status IN ('pending', 'confirmed') AND a.starts_at > NOW()
          AND cl.email IS NOT NULL AND private.email_rate_key(cl.email) = v_key) >= 3 THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'too_many',
            'error', 'Ya tienes varias reservas activas en esta clínica. Contacta con ella para gestionarlas.');
    END IF;

    -- Elige profesional: el indicado o, con "cualquiera", el que menos carga tenga
    FOR v_candidate IN
        SELECT p.id
        FROM public.professionals p
        WHERE p.clinic_id = c.id AND p.active
          AND (p_professional IS NULL OR p.id = p_professional)
          AND EXISTS (SELECT 1 FROM public.professional_services ps
                      WHERE ps.professional_id = p.id AND ps.service_id = sv.id)
        ORDER BY (SELECT COUNT(*) FROM public.appointments a
                  WHERE a.professional_id = p.id AND a.status <> 'cancelled'
                    AND a.starts_at BETWEEN NOW() AND NOW() + INTERVAL '30 days'),
                 p.id
    LOOP
        PERFORM pg_advisory_xact_lock(hashtextextended(v_candidate::TEXT, 7));
        IF private.slot_error(c.id, v_candidate, sv.id, p_starts_at, sv.duration_minutes,
                              NULL, TRUE, TRUE) IS NULL THEN
            v_prof := v_candidate;
            v_chosen := TRUE;
            EXIT;
        END IF;
    END LOOP;

    IF NOT v_chosen THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'slot_unavailable',
            'error', 'Ese horario ya no está disponible. Elige otro.');
    END IF;

    -- Cliente: se busca por correo dentro de la clínica y se respeta lo que la clínica ya tenga guardado
    SELECT cl.id INTO v_client FROM public.clients cl
    WHERE cl.clinic_id = c.id AND lower(cl.email) = v_email
    ORDER BY cl.created_at LIMIT 1;

    IF v_client IS NULL THEN
        INSERT INTO public.clients (clinic_id, first_name, last_name, phone, email)
        VALUES (c.id, v_first, v_last, v_phone, v_email)
        ON CONFLICT (clinic_id, lower(email)) WHERE email IS NOT NULL AND btrim(email) <> '' DO NOTHING
        RETURNING id INTO v_client;
        IF v_client IS NULL THEN
            SELECT cl.id INTO v_client FROM public.clients cl
            WHERE cl.clinic_id = c.id AND lower(cl.email) = v_email LIMIT 1;
        END IF;
    END IF;

    BEGIN
        INSERT INTO public.appointments (
            clinic_id, client_id, professional_id, service_id,
            service_name, service_duration_minutes, service_price,
            starts_at, duration_minutes, buffer_minutes, status, source, created_by,
            client_verified_at, verify_deadline
        ) VALUES (
            c.id, v_client, v_prof, sv.id,
            sv.name, sv.duration_minutes, sv.price,
            p_starts_at, sv.duration_minutes, s.slot_buffer_minutes, 'pending', 'public', NULL,
            NULL, NOW() + s.public_verify_minutes * INTERVAL '1 minute'
        ) RETURNING id INTO v_appt;
    EXCEPTION
        WHEN unique_violation THEN
            RETURN jsonb_build_object('ok', FALSE, 'code', 'duplicate',
                'error', 'Ya tienes una reserva a esa hora.');
        WHEN exclusion_violation THEN
            RETURN jsonb_build_object('ok', FALSE, 'code', 'slot_unavailable',
                'error', 'Ese horario ya no está disponible. Elige otro.');
    END;

    SELECT btrim(p.first_name || ' ' || p.last_name) INTO v_prof_name FROM public.professionals p WHERE p.id = v_prof;

    -- No se devuelve ningún identificador interno
    RETURN jsonb_build_object(
        'ok', TRUE,
        'status', 'pending',
        'needs_verification', TRUE,
        'verify_minutes', s.public_verify_minutes,
        'clinic_name', c.name,
        'service_name', sv.name,
        'professional_name', v_prof_name,
        'starts_at', p_starts_at,
        'date_text', private.fmt_date_es(p_starts_at, c.timezone),
        'time_text', private.fmt_time(p_starts_at, c.timezone),
        'will_email', TRUE
    );
END;
$$;

REVOKE ALL ON FUNCTION public.public_clinic_info(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.public_availability(TEXT, UUID, UUID, DATE, DATE) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.public_create_booking(TEXT, UUID, UUID, TIMESTAMPTZ, TEXT, TEXT, TEXT, TEXT)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.public_clinic_info(TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.public_availability(TEXT, UUID, UUID, DATE, DATE) TO service_role;
GRANT EXECUTE ON FUNCTION public.public_create_booking(TEXT, UUID, UUID, TIMESTAMPTZ, TEXT, TEXT, TEXT, TEXT)
    TO service_role;

-- -----------------------------------------------------
-- Solicitud → cliente (12): misma validación estricta de correo
-- -----------------------------------------------------
CREATE OR REPLACE FUNCTION public.request_to_client(p_request UUID)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    r public.requests%ROWTYPE;
    v_client UUID;
    v_email TEXT;
    v_phone TEXT;
BEGIN
    SELECT * INTO r FROM public.requests WHERE id = p_request;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Solicitud no encontrada.' USING ERRCODE = 'BZ001';
    END IF;
    PERFORM private.require_role(r.clinic_id, ARRAY['admin', 'receptionist']);

    IF r.client_id IS NOT NULL AND EXISTS (
        SELECT 1 FROM public.clients c WHERE c.id = r.client_id AND c.clinic_id = r.clinic_id) THEN
        RETURN r.client_id;
    END IF;

    v_email := lower(btrim(COALESCE(r.email, '')));
    v_phone := NULLIF(btrim(COALESCE(r.phone, '')), '');
    IF NOT private.is_valid_email(v_email) THEN
        v_email := NULL;
    END IF;
    IF v_email IS NULL AND v_phone IS NULL THEN
        RAISE EXCEPTION 'La solicitud no tiene un correo ni un teléfono válidos.' USING ERRCODE = 'BZ001';
    END IF;

    IF v_email IS NOT NULL THEN
        SELECT c.id INTO v_client FROM public.clients c
        WHERE c.clinic_id = r.clinic_id AND lower(c.email) = v_email
        ORDER BY c.created_at LIMIT 1;
    END IF;
    IF v_client IS NULL AND v_phone IS NOT NULL THEN
        SELECT c.id INTO v_client FROM public.clients c
        WHERE c.clinic_id = r.clinic_id
          AND c.phone_digits = regexp_replace(v_phone, '\D', '', 'g')
          AND c.phone_digits <> ''
        ORDER BY c.created_at LIMIT 1;
    END IF;

    IF v_client IS NULL THEN
        INSERT INTO public.clients (clinic_id, first_name, last_name, phone, email)
        VALUES (r.clinic_id, left(btrim(r.first_name), 80), left(COALESCE(btrim(r.last_name), ''), 120), v_phone, v_email)
        RETURNING id INTO v_client;
    END IF;

    UPDATE public.requests SET client_id = v_client WHERE id = r.id;
    RETURN v_client;
END;
$$;
REVOKE ALL ON FUNCTION public.request_to_client(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_to_client(UUID) TO authenticated;

-- -----------------------------------------------------
-- Historial (09): la caducidad queda con actor 'system' y la verificación con actor 'client'
-- -----------------------------------------------------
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
        WHEN NEW.status = 'cancelled' AND NEW.cancelled_by = 'system' THEN 'system'
        WHEN TG_OP = 'UPDATE' AND v_user IS NULL
             AND NEW.client_verified_at IS DISTINCT FROM OLD.client_verified_at THEN 'client'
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
        IF NEW.client_verified_at IS DISTINCT FROM OLD.client_verified_at AND NEW.client_verified_at IS NOT NULL THEN
            v_changes := v_changes || jsonb_build_object('client_verified',
                jsonb_build_object('new', NEW.client_verified_at));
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
REVOKE ALL ON FUNCTION private.appointments_log() FROM PUBLIC, anon, authenticated;

COMMIT;
