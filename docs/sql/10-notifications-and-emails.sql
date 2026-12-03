-- =====================================================
-- BIZFLOW - 10. Notificaciones internas, cola de correos y recordatorios
-- =====================================================
-- Requiere: 07, 08 y 09.
--
-- DISEÑO
--   * Cada cambio relevante de una cita (nueva, confirmada, modificada, cancelada) genera, mediante
--     un trigger, una notificación interna (campana de BizFlow) y mensajes en la cola `email_outbox`.
--   * n8n recoge la cola con claim_email_outbox() y envía los correos (Gmail). Las tablas de la
--     cola no son accesibles desde la API pública: solo mediante funciones restringidas.
--   * Recordatorio 24 h antes: se encola al confirmar la cita con send_after = inicio - 24 h.
--     Si la cita se cancela o cambia de hora, se invalida. Al reclamarlo se vuelve a comprobar
--     que la cita sigue confirmada y con la misma hora.
--   * Cancelación por el cliente: el enlace lleva un token aleatorio de 256 bits. En la base de
--     datos solo se guarda su hash SHA-256. El token en claro solo existe en el momento de
--     reclamar el correo (nunca se almacena) y en el correo que recibe el cliente.
--
-- Este script es repetible. NO se ejecuta automáticamente.

BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- -----------------------------------------------------
-- Ajustes: avisos al cliente
-- -----------------------------------------------------
ALTER TABLE public.clinic_settings
    ADD COLUMN IF NOT EXISTS send_client_emails BOOLEAN NOT NULL DEFAULT TRUE;

GRANT UPDATE (send_client_emails) ON public.clinic_settings TO authenticated;

-- -----------------------------------------------------
-- Notificaciones internas
-- -----------------------------------------------------
CREATE TABLE IF NOT EXISTS public.notifications (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    appointment_id UUID,
    kind TEXT NOT NULL CHECK (kind IN (
        'appointment_requested', 'appointment_confirmed',
        'appointment_modified', 'appointment_cancelled')),
    title TEXT NOT NULL,
    body TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    read_at TIMESTAMPTZ,
    FOREIGN KEY (appointment_id, clinic_id)
        REFERENCES public.appointments(id, clinic_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS notifications_clinic_created_idx
ON public.notifications(clinic_id, created_at DESC);
CREATE INDEX IF NOT EXISTS notifications_unread_idx
ON public.notifications(clinic_id) WHERE read_at IS NULL;

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS notifications_select ON public.notifications;
CREATE POLICY notifications_select ON public.notifications
FOR SELECT TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin', 'receptionist']));

-- Solo se puede marcar como leída (la columna read_at es la única actualizable)
DROP POLICY IF EXISTS notifications_update ON public.notifications;
CREATE POLICY notifications_update ON public.notifications
FOR UPDATE TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin', 'receptionist']))
WITH CHECK (private.has_role(clinic_id, ARRAY['admin', 'receptionist']));

REVOKE ALL ON TABLE public.notifications FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.notifications TO authenticated;
GRANT UPDATE (read_at) ON public.notifications TO authenticated;

-- -----------------------------------------------------
-- Cola de correos
-- -----------------------------------------------------
CREATE TABLE IF NOT EXISTS public.email_outbox (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    appointment_id UUID,
    kind TEXT NOT NULL CHECK (kind IN (
        'clinic_requested', 'clinic_confirmed', 'clinic_modified', 'clinic_cancelled',
        'client_received', 'client_confirmed', 'client_modified', 'client_cancelled',
        'client_reminder')),
    to_email TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'sending', 'sent', 'failed', 'cancelled')),
    attempts INTEGER NOT NULL DEFAULT 0,
    send_after TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    -- Datos para componer el correo (se vacían al enviarlo)
    payload JSONB NOT NULL DEFAULT '{}'::JSONB,
    dedupe_key TEXT UNIQUE,
    claimed_at TIMESTAMPTZ,
    sent_at TIMESTAMPTZ,
    last_error TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    FOREIGN KEY (appointment_id, clinic_id)
        REFERENCES public.appointments(id, clinic_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS email_outbox_due_idx
ON public.email_outbox(send_after, id) WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS email_outbox_appt_idx ON public.email_outbox(appointment_id);

ALTER TABLE public.email_outbox ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.email_outbox FROM PUBLIC, anon, authenticated;
-- (sin policies ni GRANT: solo el rol service_role y las funciones SECURITY DEFINER acceden)

-- Tokens de cancelación (solo hash)
CREATE TABLE IF NOT EXISTS public.appointment_cancel_tokens (
    token_hash TEXT PRIMARY KEY,
    clinic_id UUID NOT NULL,
    appointment_id UUID NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    expires_at TIMESTAMPTZ NOT NULL,
    FOREIGN KEY (appointment_id, clinic_id)
        REFERENCES public.appointments(id, clinic_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS cancel_tokens_appt_idx ON public.appointment_cancel_tokens(appointment_id);

ALTER TABLE public.appointment_cancel_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.appointment_cancel_tokens FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------
-- Utilidades
-- -----------------------------------------------------
-- Fecha y hora en español en la zona horaria de la clínica
CREATE OR REPLACE FUNCTION private.fmt_date_es(p_ts TIMESTAMPTZ, p_tz TEXT)
RETURNS TEXT
LANGUAGE sql STABLE
AS $$
    SELECT (ARRAY['lunes','martes','miércoles','jueves','viernes','sábado','domingo'])
               [extract(isodow FROM p_ts AT TIME ZONE p_tz)::INTEGER]
        || ' ' || extract(day FROM p_ts AT TIME ZONE p_tz)::INTEGER
        || ' de ' || (ARRAY['enero','febrero','marzo','abril','mayo','junio','julio','agosto',
                            'septiembre','octubre','noviembre','diciembre'])
               [extract(month FROM p_ts AT TIME ZONE p_tz)::INTEGER]
        || ' de ' || extract(year FROM p_ts AT TIME ZONE p_tz)::INTEGER
$$;

CREATE OR REPLACE FUNCTION private.fmt_time(p_ts TIMESTAMPTZ, p_tz TEXT)
RETURNS TEXT
LANGUAGE sql STABLE
AS $$ SELECT to_char(p_ts AT TIME ZONE p_tz, 'HH24:MI') $$;

-- Encola un correo (idempotente si se indica dedupe_key)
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
BEGIN
    IF p_to IS NULL OR btrim(p_to) = '' THEN
        RETURN;
    END IF;
    INSERT INTO public.email_outbox (clinic_id, appointment_id, kind, to_email, send_after, payload, dedupe_key)
    VALUES (p_appt.clinic_id, p_appt.id, p_kind, lower(btrim(p_to)), p_send_after, p_payload, p_dedupe)
    ON CONFLICT (dedupe_key) DO NOTHING;
END;
$$;

-- Datos comunes de la cita para las plantillas de correo
CREATE OR REPLACE FUNCTION private.appointment_payload(p_appt public.appointments)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT jsonb_build_object(
        'clinic_name', c.name,
        'clinic_phone', c.contact_phone,
        'clinic_email', c.contact_email,
        'clinic_address', c.address,
        'client_name', btrim(cl.first_name || ' ' || cl.last_name),
        'client_phone', cl.phone,
        'service_name', p_appt.service_name,
        'professional_name', btrim(pr.first_name || ' ' || pr.last_name),
        'starts_at', p_appt.starts_at,
        'duration_minutes', p_appt.duration_minutes,
        'date_text', private.fmt_date_es(p_appt.starts_at, c.timezone),
        'time_text', private.fmt_time(p_appt.starts_at, c.timezone),
        'timezone', c.timezone,
        'status', p_appt.status,
        'source', p_appt.source,
        'cancel_reason', p_appt.cancel_reason,
        'cancelled_by', p_appt.cancelled_by
    )
    FROM public.clinics c, public.clients cl, public.professionals pr
    WHERE c.id = p_appt.clinic_id AND cl.id = p_appt.client_id AND pr.id = p_appt.professional_id
$$;

-- -----------------------------------------------------
-- Trigger: notificaciones, correos y recordatorios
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
BEGIN
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = NEW.clinic_id;
    SELECT lower(NULLIF(btrim(cl.email), '')), btrim(cl.first_name || ' ' || cl.last_name)
      INTO v_client_email, v_client_name
    FROM public.clients cl WHERE cl.id = NEW.client_id;
    SELECT timezone INTO v_tz FROM public.clinics WHERE id = NEW.clinic_id;

    v_when := private.fmt_date_es(NEW.starts_at, v_tz) || ' a las ' || private.fmt_time(NEW.starts_at, v_tz);

    IF TG_OP = 'INSERT' THEN
        v_event := CASE WHEN NEW.status = 'confirmed' THEN 'confirmed' ELSE 'requested' END;
    ELSE
        -- Cambio de estado
        IF NEW.status IS DISTINCT FROM OLD.status THEN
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

        -- Aviso al cliente
        IF s.send_client_emails AND v_client_email IS NOT NULL THEN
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

DROP TRIGGER IF EXISTS appointments_notify ON public.appointments;
CREATE TRIGGER appointments_notify AFTER INSERT OR UPDATE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION private.appointments_notify();

-- -----------------------------------------------------
-- Funciones para n8n (solo service_role y el rol bizflow_n8n, ver 13)
-- -----------------------------------------------------

-- Reclama correos pendientes: marca los lotes como "sending" y devuelve lo necesario para enviarlos.
-- Para correos al cliente de citas activas genera un enlace de cancelación con token nuevo
-- (el token en claro solo se devuelve aquí; en la base solo queda su hash).
CREATE OR REPLACE FUNCTION public.claim_email_outbox(p_limit INTEGER DEFAULT 10, p_base_url TEXT DEFAULT NULL)
RETURNS TABLE (id BIGINT, kind TEXT, to_email TEXT, payload JSONB)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    r RECORD;
    a public.appointments%ROWTYPE;
    v_token TEXT;
    v_base TEXT := NULLIF(regexp_replace(COALESCE(p_base_url, ''), '/+$', ''), '');
    v_payload JSONB;
BEGIN
    IF p_limit IS NULL OR p_limit < 1 OR p_limit > 50 THEN p_limit := 10; END IF;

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

        IF r.appointment_id IS NOT NULL THEN
            SELECT * INTO a FROM public.appointments x WHERE x.id = r.appointment_id;
        END IF;

        -- El recordatorio solo se envía si la cita sigue confirmada, con la misma hora y en el futuro
        IF r.kind = 'client_reminder' AND (
               NOT FOUND OR a.status <> 'confirmed' OR a.starts_at <= NOW()
               OR a.starts_at IS DISTINCT FROM (r.payload ->> 'starts_at')::TIMESTAMPTZ) THEN
            UPDATE public.email_outbox SET status = 'cancelled', payload = '{}'::JSONB,
                last_error = 'La cita ya no requiere recordatorio' WHERE email_outbox.id = r.id;
            CONTINUE;
        END IF;

        -- Enlace de cancelación para el cliente (si la cita sigue activa y hay URL base)
        IF r.kind IN ('client_received', 'client_confirmed', 'client_modified', 'client_reminder')
           AND v_base IS NOT NULL AND r.appointment_id IS NOT NULL
           AND a.status IN ('pending', 'confirmed') AND a.starts_at > NOW() THEN
            v_token := translate(encode(gen_random_bytes(32), 'base64'), '+/=', '-_');
            v_token := replace(v_token, E'\n', '');
            INSERT INTO public.appointment_cancel_tokens (token_hash, clinic_id, appointment_id, expires_at)
            VALUES (encode(digest(v_token, 'sha256'), 'hex'), a.clinic_id, a.id, a.starts_at);
            v_payload := v_payload || jsonb_build_object(
                'cancel_url', v_base || '/cancelar/' || v_token,
                'cancel_deadline_hours',
                (SELECT cs.cancellation_deadline_hours FROM public.clinic_settings cs WHERE cs.clinic_id = a.clinic_id));
        END IF;

        UPDATE public.email_outbox
        SET status = 'sending', claimed_at = NOW(), attempts = attempts + 1
        WHERE email_outbox.id = r.id;

        id := r.id; kind := r.kind; to_email := r.to_email; payload := v_payload;
        RETURN NEXT;
    END LOOP;
END;
$$;

-- Confirma el resultado del envío. Si fue bien se vacía el contenido (minimización de datos).
CREATE OR REPLACE FUNCTION public.mark_email_outbox(p_id BIGINT, p_ok BOOLEAN, p_error TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF p_ok THEN
        UPDATE public.email_outbox
        SET status = 'sent', sent_at = NOW(), payload = '{}'::JSONB, last_error = NULL
        WHERE id = p_id AND status = 'sending';
    ELSE
        UPDATE public.email_outbox
        SET status = CASE WHEN attempts >= 5 THEN 'failed' ELSE 'pending' END,
            send_after = NOW() + (attempts * INTERVAL '5 minutes'),
            last_error = left(COALESCE(p_error, 'Error de envío'), 300)
        WHERE id = p_id AND status = 'sending';
    END IF;
END;
$$;

-- -----------------------------------------------------
-- Cancelación por el cliente mediante enlace (solo service_role; la llama la Edge Function)
-- -----------------------------------------------------
CREATE OR REPLACE FUNCTION private.appointment_by_token(p_token TEXT)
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
    FROM public.appointment_cancel_tokens t
    JOIN public.appointments x ON x.id = t.appointment_id AND x.clinic_id = t.clinic_id
    WHERE t.token_hash = encode(digest(p_token, 'sha256'), 'hex')
      AND t.expires_at > NOW() - INTERVAL '30 days';
    IF NOT FOUND THEN RETURN NULL; END IF;
    RETURN a;
END;
$$;

-- Información mínima de la cita (sin datos personales del cliente)
CREATE OR REPLACE FUNCTION public.public_cancel_info(p_token TEXT)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    a public.appointments%ROWTYPE;
    c public.clinics%ROWTYPE;
    s public.clinic_settings%ROWTYPE;
    v_deadline TIMESTAMPTZ;
BEGIN
    a := private.appointment_by_token(p_token);
    IF a.id IS NULL THEN
        RETURN jsonb_build_object('found', FALSE);
    END IF;
    SELECT * INTO c FROM public.clinics WHERE id = a.clinic_id;
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = a.clinic_id;
    v_deadline := a.starts_at - s.cancellation_deadline_hours * INTERVAL '1 hour';
    RETURN jsonb_build_object(
        'found', TRUE,
        'status', a.status,
        'can_cancel', a.status IN ('pending', 'confirmed') AND NOW() <= v_deadline,
        'clinic_name', c.name,
        'clinic_phone', c.contact_phone,
        'service_name', a.service_name,
        'professional_name', (SELECT btrim(p.first_name || ' ' || p.last_name) FROM public.professionals p WHERE p.id = a.professional_id),
        'starts_at', a.starts_at,
        'date_text', private.fmt_date_es(a.starts_at, c.timezone),
        'time_text', private.fmt_time(a.starts_at, c.timezone),
        'deadline_hours', s.cancellation_deadline_hours,
        'cancellation_policy', s.cancellation_policy
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.public_cancel_appointment(p_token TEXT, p_reason TEXT DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    a public.appointments%ROWTYPE;
    s public.clinic_settings%ROWTYPE;
BEGIN
    a := private.appointment_by_token(p_token);
    IF a.id IS NULL THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'not_found', 'error', 'Enlace no válido o caducado.');
    END IF;
    -- Bloquea la fila para evitar cancelaciones simultáneas
    SELECT * INTO a FROM public.appointments WHERE id = a.id FOR UPDATE;
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = a.clinic_id;

    IF a.status = 'cancelled' THEN
        RETURN jsonb_build_object('ok', TRUE, 'already', TRUE);
    END IF;
    IF a.status NOT IN ('pending', 'confirmed') THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'not_cancellable', 'error', 'Esta cita ya no se puede cancelar.');
    END IF;
    IF NOW() > a.starts_at - s.cancellation_deadline_hours * INTERVAL '1 hour' THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'too_late',
            'error', format('El plazo para cancelar online (%s horas antes) ha terminado. Contacta con la clínica.',
                            s.cancellation_deadline_hours));
    END IF;

    UPDATE public.appointments
    SET status = 'cancelled', cancelled_by = 'client', cancel_reason = left(NULLIF(btrim(p_reason), ''), 300)
    WHERE id = a.id;
    RETURN jsonb_build_object('ok', TRUE);
END;
$$;

-- -----------------------------------------------------
-- Permisos de las funciones
-- -----------------------------------------------------
REVOKE ALL ON FUNCTION private.fmt_date_es(TIMESTAMPTZ, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.fmt_time(TIMESTAMPTZ, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.queue_email(TEXT, public.appointments, TEXT, JSONB, TIMESTAMPTZ, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.appointment_payload(public.appointments) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.appointment_by_token(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.appointments_notify() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.public_cancel_info(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.public_cancel_appointment(TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.public_cancel_info(TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.public_cancel_appointment(TEXT, TEXT) TO service_role;

COMMIT;
