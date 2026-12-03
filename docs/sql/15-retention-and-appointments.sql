-- =====================================================
-- BIZFLOW - 15. Recordatorios, citas existentes y privacidad (auditoría: M-02, M-03, M-06)
-- =====================================================
-- Requiere 07-14. Idempotente: se puede ejecutar varias veces. NO se ha ejecutado en ningún proyecto
-- real. Si en el futuro vuelves a ejecutar algún script entre 07 y 14, vuelve a ejecutar después el 14
-- y este 15 (reemplazan funciones de los anteriores).
--
-- M-02  Recordatorios con número de revisión (appointments.reminder_rev): cada cambio de estado, hora,
--       duración o profesional crea una revisión nueva, invalida el recordatorio anterior y, si la cita
--       vuelve a estar confirmada con más de 24 h por delante, programa uno nuevo con clave única por
--       revisión. Al enviar se comprueba que la revisión sigue siendo la vigente.
-- M-03  Validación por modos: 'new' (lo que hoy se ofrece), 'reassign' (el nuevo profesional debe ofrecer
--       el servicio) y 'existing' (mover o reabrir la misma cita sin exigir que la combinación se siga
--       ofreciendo). Las reservas y citas nuevas no se relajan.
-- M-06  Privacidad y retención: anonimización de clientes conservando citas y estadísticas, eliminación
--       de clientes sin citas, bloqueo por conservación (legal hold), registro de acciones de privacidad,
--       limpieza de datos técnicos con plazos configurables por clínica y anonimización automática por
--       inactividad DESACTIVADA por defecto (la clínica decide el plazo según sus obligaciones).
--       Ver docs/privacidad-y-retencion.md.

BEGIN;

-- =====================================================================
-- M-02: revisión del recordatorio
-- =====================================================================
ALTER TABLE public.appointments ADD COLUMN IF NOT EXISTS reminder_rev INTEGER NOT NULL DEFAULT 0;

-- La revisión sube con cada cambio que afecta al recordatorio (estado, hora, duración, profesional).
-- Nadie la fija a mano: el trigger impone su valor.
CREATE OR REPLACE FUNCTION private.appointments_reminder_rev()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.reminder_rev := 0;
    ELSIF NEW.status IS DISTINCT FROM OLD.status
       OR NEW.starts_at IS DISTINCT FROM OLD.starts_at
       OR NEW.duration_minutes IS DISTINCT FROM OLD.duration_minutes
       OR NEW.professional_id IS DISTINCT FROM OLD.professional_id THEN
        NEW.reminder_rev := OLD.reminder_rev + 1;
    ELSE
        NEW.reminder_rev := OLD.reminder_rev;
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.appointments_reminder_rev() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS appointments_reminder_rev ON public.appointments;
CREATE TRIGGER appointments_reminder_rev BEFORE INSERT OR UPDATE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION private.appointments_reminder_rev();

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

        -- M-02: cada revisión del recordatorio (estado, hora, duración o profesional) invalida los anteriores
        IF NEW.reminder_rev IS DISTINCT FROM OLD.reminder_rev THEN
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

    -- Recordatorio 24 h antes (solo citas confirmadas con más de 24 h por delante). M-02: uno por
    -- revisión: al volver a confirmar, cambiar la hora, la duración o el profesional se programa uno nuevo
    -- (clave única por revisión) y el anterior queda invalidado arriba.
    IF NEW.status = 'confirmed'
       AND s.send_client_emails AND v_client_email IS NOT NULL
       AND NEW.starts_at - INTERVAL '24 hours' > NOW()
       AND (TG_OP = 'INSERT' OR NEW.reminder_rev IS DISTINCT FROM OLD.reminder_rev) THEN
        PERFORM private.queue_email(
            'client_reminder', NEW, v_client_email,
            private.appointment_payload(NEW) || jsonb_build_object('event', 'reminder', 'reminder_rev', NEW.reminder_rev),
            NEW.starts_at - INTERVAL '24 hours',
            'reminder:' || NEW.id || ':r' || NEW.reminder_rev);
    END IF;

    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.appointments_notify() FROM PUBLIC, anon, authenticated;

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
    ELSIF p_kind = 'client_reminder' THEN
        -- M-02: el recordatorio no se limita al encolar (solo hay uno vivo por cita y se envía días
        -- después): sus límites se aplican AL ENVIAR (claim_email_outbox: clínica por hora/día y
        -- destinatario). Así una hora con muchas confirmaciones no deja citas sin recordatorio.
        NULL;
    ELSE
        SELECT COUNT(*) FILTER (WHERE o.created_at > NOW() - INTERVAL '1 hour'), COUNT(*)
          INTO v_hour, v_day
        FROM public.email_outbox o
        WHERE o.clinic_id = p_appt.clinic_id
          AND o.created_at > NOW() - INTERVAL '24 hours'
          AND o.status NOT IN ('blocked', 'cancelled') AND o.kind <> 'client_reminder';

        IF v_hour >= s.email_max_per_hour THEN
            v_block := 'Límite de correos por hora de la clínica alcanzado.';
        ELSIF v_day >= s.email_max_per_day THEN
            v_block := 'Límite de correos por día de la clínica alcanzado.';
        ELSE
            SELECT COUNT(*) INTO v_n FROM public.email_outbox o
            WHERE o.appointment_id = p_appt.id AND o.created_at > NOW() - INTERVAL '24 hours'
              AND o.status NOT IN ('blocked', 'cancelled') AND o.kind <> 'client_reminder';
            IF v_n >= 10 THEN
                v_block := 'Límite de correos por cita alcanzado.';
            ELSE
                v_key := private.email_rate_key(v_to);
                SELECT COUNT(*) INTO v_n FROM public.email_outbox o
                WHERE o.clinic_id = p_appt.clinic_id AND o.created_at > NOW() - INTERVAL '24 hours'
                  AND o.status NOT IN ('blocked', 'cancelled') AND o.kind <> 'client_reminder'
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

        -- M-02: el recordatorio también respeta el límite por destinatario, aplicado al enviar
        IF r.kind = 'client_reminder' AND (
               SELECT COUNT(*) FROM public.email_outbox o
               WHERE o.clinic_id = r.clinic_id AND o.status IN ('sending', 'sent')
                 AND o.claimed_at > NOW() - INTERVAL '24 hours'
                 AND private.email_rate_key(o.to_email) = private.email_rate_key(r.to_email)) >= 8 THEN
            UPDATE public.email_outbox SET status = 'blocked', payload = '{}'::JSONB,
                last_error = 'Límite de correos por destinatario alcanzado.' WHERE email_outbox.id = r.id;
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
               OR a.starts_at IS DISTINCT FROM (r.payload ->> 'starts_at')::TIMESTAMPTZ
               OR (r.payload ? 'reminder_rev' AND a.reminder_rev IS DISTINCT FROM (r.payload ->> 'reminder_rev')::INTEGER)) THEN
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
            -- M-06: un correo que ya no se reintentará no conserva su contenido
            payload = CASE WHEN attempts >= 5 THEN '{}'::JSONB ELSE payload END,
            send_after = NOW() + (attempts * INTERVAL '5 minutes'),
            last_error = left(COALESCE(p_error, 'Error de envío'), 300)
        WHERE id = p_id AND status = 'sending';
    END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) TO service_role;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'bizflow_n8n') THEN
        GRANT EXECUTE ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) TO bizflow_n8n;
        GRANT EXECUTE ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) TO bizflow_n8n;
    END IF;
END;
$$;

-- =====================================================================
-- M-03: citas existentes frente a cambios de servicios y profesionales
-- =====================================================================
CREATE OR REPLACE FUNCTION private.slot_error_mode(
    p_clinic UUID,
    p_prof UUID,
    p_service UUID,
    p_start TIMESTAMPTZ,
    p_duration INTEGER,
    p_exclude UUID,
    p_enforce_window BOOLEAN,
    p_mode TEXT  -- 'new' | 'reassign' | 'existing'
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
    IF NOT v_prof_active THEN
        RETURN CASE WHEN p_mode = 'existing'
            THEN 'El profesional está desactivado: reasigna la cita a otro profesional o cancélala.'
            ELSE 'El profesional está desactivado.' END;
    END IF;

    -- M-03. 'new': cita nueva o cambio de servicio -> el servicio debe existir, estar activo y
    --         ofrecerlo el profesional (lo que hoy se ofrece).
    --       'reassign': cambio de profesional de una cita existente -> el servicio debe existir (puede
    --         estar desactivado) y el nuevo profesional debe ofrecerlo.
    --       'existing': mover o reabrir una cita existente con el MISMO profesional y servicio -> no se
    --         exige que la combinación se siga ofreciendo (la cita ya existía); el profesional debe estar
    --         activo y el hueco libre.
    IF p_mode NOT IN ('new', 'reassign', 'existing') THEN
        RAISE EXCEPTION 'Modo de validación no válido.' USING ERRCODE = '22023';
    END IF;
    IF p_mode <> 'existing' THEN
        SELECT sv.active INTO v_svc_active FROM public.services sv
        WHERE sv.id = p_service AND sv.clinic_id = p_clinic;
        IF v_svc_active IS NULL THEN
            RETURN CASE WHEN p_mode = 'reassign'
                THEN 'El servicio de esta cita ya no existe en el catálogo: no se puede comprobar qué profesionales lo ofrecen. Cancela la cita y crea una nueva.'
                ELSE 'Servicio no encontrado.' END;
        END IF;
        IF p_mode = 'new' AND NOT v_svc_active THEN RETURN 'El servicio está desactivado.'; END IF;
        IF NOT EXISTS (SELECT 1 FROM public.professional_services ps
                       WHERE ps.professional_id = p_prof AND ps.service_id = p_service) THEN
            RETURN 'El profesional no ofrece este servicio.';
        END IF;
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
REVOKE ALL ON FUNCTION private.slot_error_mode(UUID, UUID, UUID, TIMESTAMPTZ, INTEGER, UUID, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.slot_error_mode(UUID, UUID, UUID, TIMESTAMPTZ, INTEGER, UUID, BOOLEAN, TEXT) TO authenticated, service_role;

-- Compatibilidad: la firma original equivale a 'new' (TRUE) o 'reassign' (FALSE)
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
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT private.slot_error_mode(p_clinic, p_prof, p_service, p_start, p_duration, p_exclude, p_enforce_window,
        CASE WHEN p_require_active_service THEN 'new' ELSE 'reassign' END)
$$;

CREATE OR REPLACE FUNCTION private.availability_slots_mode(
    p_clinic UUID,
    p_service UUID,
    p_prof UUID,
    p_from DATE,
    p_to DATE,
    p_duration INTEGER,
    p_enforce_window BOOLEAN,
    p_exclude UUID,
    p_keep_prof UUID,          -- M-03: profesional de la cita que se edita (se admite aunque ya no ofrezca el servicio)
    p_allow_inactive_service BOOLEAN  -- M-03: cita existente: el servicio puede estar desactivado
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
        WHERE p.clinic_id = p_clinic AND p.active AND (p_prof IS NULL OR p.id = p_prof)
          AND (p.id = p_keep_prof OR EXISTS (
                SELECT 1 FROM public.professional_services ps
                JOIN public.services sv ON sv.id = ps.service_id AND sv.clinic_id = p_clinic
                WHERE ps.professional_id = p.id AND ps.service_id = p_service
                  AND (sv.active OR p_allow_inactive_service)))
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
REVOKE ALL ON FUNCTION private.availability_slots_mode(UUID, UUID, UUID, DATE, DATE, INTEGER, BOOLEAN, UUID, UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.availability_slots_mode(UUID, UUID, UUID, DATE, DATE, INTEGER, BOOLEAN, UUID, UUID, BOOLEAN) TO authenticated, service_role;

-- Compatibilidad: la firma original es la disponibilidad para citas nuevas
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
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT * FROM private.availability_slots_mode(p_clinic, p_service, p_prof, p_from, p_to, p_duration,
        p_enforce_window, p_exclude, NULL, FALSE)
$$;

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
DECLARE
    a public.appointments%ROWTYPE;
    v_keep UUID;
    v_existing BOOLEAN := FALSE;
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin', 'receptionist']);
    -- M-03: al editar una cita existente sin cambiar de servicio se admiten su profesional (aunque ya no
    -- ofrezca el servicio) y los profesionales que lo ofrecen aunque el servicio esté desactivado.
    IF p_exclude_appointment IS NOT NULL THEN
        SELECT * INTO a FROM public.appointments WHERE id = p_exclude_appointment AND clinic_id = p_clinic;
        IF FOUND AND p_service IS NOT DISTINCT FROM a.service_id THEN
            v_existing := TRUE;
            v_keep := a.professional_id;
        END IF;
    END IF;
    RETURN QUERY
    SELECT s.professional_id, s.slot_start
    FROM private.availability_slots_mode(p_clinic, p_service, p_professional, p_from, p_to,
                                         COALESCE(p_duration_minutes, CASE WHEN v_existing AND a.service_id IS NULL THEN a.duration_minutes END),
                                         FALSE, p_exclude_appointment, v_keep, v_existing) s;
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
        -- M-03: cambiar de servicio = combinación nueva; cambiar de profesional = reasignación; mover la
        -- misma cita = cita existente (no se exige que la combinación se siga ofreciendo).
        v_err := private.slot_error_mode(a.clinic_id, p_professional, p_service, p_starts_at,
                                         p_duration_minutes, a.id, FALSE,
                                         CASE WHEN p_service IS DISTINCT FROM a.service_id THEN 'new'
                                              WHEN p_professional IS DISTINCT FROM a.professional_id THEN 'reassign'
                                              ELSE 'existing' END);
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
        -- M-03: reabrir es una cita existente: no se exige que la combinación se siga ofreciendo
        v_err := private.slot_error_mode(a.clinic_id, a.professional_id, a.service_id, a.starts_at,
                                         a.duration_minutes, a.id, FALSE, 'existing');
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
    -- M-03: el nuevo profesional debe ofrecer el servicio (aunque esté desactivado para citas nuevas)
    v_err := private.slot_error_mode(a.clinic_id, p_new_professional, a.service_id, a.starts_at,
                                     a.duration_minutes, a.id, FALSE, 'reassign');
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

DO $$
DECLARE
    f TEXT;
BEGIN
    FOREACH f IN ARRAY ARRAY[
        'public.get_availability(uuid,uuid,uuid,date,date,integer,uuid)',
        'public.update_appointment(uuid,uuid,uuid,uuid,timestamptz,integer,text)',
        'public.set_appointment_status(uuid,text,text)',
        'public.reassign_appointment(uuid,uuid)'
    ]
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
    END LOOP;
END;
$$;
-- =====================================================================
-- M-06: privacidad, anonimización y retención
-- =====================================================================
--
-- Clasificación (docs/privacidad-y-retencion.md):
--   * Datos clínicos: BizFlow NO los almacena (no hay historias ni documentos médicos).
--   * Identidad de contacto del cliente (nombre, teléfono, correo, notas administrativas): anonimizable.
--   * Registro operativo de citas (fecha, servicio, precio, estado, profesional): se conserva para la
--     agenda y las estadísticas; tras anonimizar ya no identifica a nadie. BizFlow no lo borra
--     automáticamente: el plazo de conservación es una decisión de cada clínica.
--   * Datos técnicos (cola de correos, notificaciones leídas, tokens, contadores anti-abuso): se limpian
--     con plazos técnicos configurables; no son plazos legales.

ALTER TABLE public.clients
    ADD COLUMN IF NOT EXISTS anonymized_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS retention_hold BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS retention_hold_reason TEXT;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'clients_retention_hold_reason_check') THEN
        ALTER TABLE public.clients ADD CONSTRAINT clients_retention_hold_reason_check
            CHECK (retention_hold_reason IS NULL OR char_length(retention_hold_reason) <= 200);
    END IF;
    -- Un cliente anonimizado ya no tiene teléfono ni correo: la regla «al menos un contacto» solo aplica
    -- a clientes no anonimizados.
    ALTER TABLE public.clients DROP CONSTRAINT IF EXISTS clients_check;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'clients_contact_check') THEN
        ALTER TABLE public.clients ADD CONSTRAINT clients_contact_check
            CHECK (anonymized_at IS NOT NULL
                   OR COALESCE(btrim(phone), '') <> '' OR COALESCE(btrim(email), '') <> '');
    END IF;
END;
$$;

-- Las columnas de privacidad solo las cambian las funciones de este script. Un cliente anonimizado no
-- se puede volver a identificar editándolo (se crea uno nuevo si vuelve).
CREATE OR REPLACE FUNCTION private.guard_client_privacy()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_api BOOLEAN := current_user IN ('anon', 'authenticated', 'service_role', 'authenticator', 'bizflow_n8n');
BEGIN
    IF NOT v_api THEN
        RETURN NEW;
    END IF;
    IF TG_OP = 'INSERT' THEN
        NEW.anonymized_at := NULL;
        NEW.retention_hold := FALSE;
        NEW.retention_hold_reason := NULL;
        RETURN NEW;
    END IF;
    IF NEW.anonymized_at IS DISTINCT FROM OLD.anonymized_at
       OR NEW.retention_hold IS DISTINCT FROM OLD.retention_hold
       OR NEW.retention_hold_reason IS DISTINCT FROM OLD.retention_hold_reason THEN
        RAISE EXCEPTION 'Usa las acciones de privacidad para anonimizar o conservar un cliente.' USING ERRCODE = '42501';
    END IF;
    IF OLD.anonymized_at IS NOT NULL AND (
           NEW.first_name IS DISTINCT FROM OLD.first_name OR NEW.last_name IS DISTINCT FROM OLD.last_name
        OR NEW.phone IS DISTINCT FROM OLD.phone OR NEW.email IS DISTINCT FROM OLD.email
        OR NEW.notes IS DISTINCT FROM OLD.notes) THEN
        RAISE EXCEPTION 'Este cliente está anonimizado y no se puede volver a identificar. Si vuelve, créalo como cliente nuevo.'
            USING ERRCODE = 'BZ002';
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.guard_client_privacy() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS clients_guard_privacy ON public.clients;
CREATE TRIGGER clients_guard_privacy BEFORE INSERT OR UPDATE ON public.clients
FOR EACH ROW EXECUTE FUNCTION private.guard_client_privacy();

-- Registro de acciones de privacidad (sin datos personales: solo ids, acción, autor y motivo)
CREATE TABLE IF NOT EXISTS public.privacy_log (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    client_id UUID,              -- sin FK: debe sobrevivir a la eliminación del cliente
    action TEXT NOT NULL CHECK (action IN ('anonymize', 'auto_anonymize', 'delete', 'hold_on', 'hold_off')),
    actor UUID,                  -- NULL = proceso automático
    at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    reason TEXT CHECK (reason IS NULL OR char_length(reason) <= 300)
);
CREATE INDEX IF NOT EXISTS privacy_log_clinic_idx ON public.privacy_log(clinic_id, at DESC);
ALTER TABLE public.privacy_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.privacy_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.privacy_log TO authenticated;
DROP POLICY IF EXISTS privacy_log_select ON public.privacy_log;
CREATE POLICY privacy_log_select ON public.privacy_log
FOR SELECT TO authenticated USING (private.has_role(clinic_id, ARRAY['admin']));

-- Plazos técnicos por clínica (NULL = no limpiar). No son plazos legales.
ALTER TABLE public.clinic_settings
    ADD COLUMN IF NOT EXISTS email_log_retention_days INTEGER DEFAULT 30,
    ADD COLUMN IF NOT EXISTS notification_retention_days INTEGER DEFAULT 90,
    ADD COLUMN IF NOT EXISTS client_inactivity_anonymize_days INTEGER;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'clinic_settings_retention_check') THEN
        ALTER TABLE public.clinic_settings ADD CONSTRAINT clinic_settings_retention_check CHECK (
            (email_log_retention_days IS NULL OR email_log_retention_days BETWEEN 2 AND 3650)
            AND (notification_retention_days IS NULL OR notification_retention_days BETWEEN 7 AND 3650)
            AND (client_inactivity_anonymize_days IS NULL OR client_inactivity_anonymize_days BETWEEN 30 AND 36500));
    END IF;
END;
$$;
GRANT UPDATE (email_log_retention_days, notification_retention_days, client_inactivity_anonymize_days)
    ON public.clinic_settings TO authenticated;

-- Anonimiza o borra los datos de contacto que aparecen en solicitudes (y sus análisis de IA)
CREATE OR REPLACE FUNCTION private.scrub_client_requests(p_clinic UUID, p_client UUID, p_email TEXT)
RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_ids UUID[];
BEGIN
    SELECT COALESCE(array_agg(r.id), '{}') INTO v_ids
    FROM public.requests r
    WHERE r.clinic_id = p_clinic
      AND (r.client_id = p_client
           OR (COALESCE(p_email, '') <> '' AND lower(btrim(r.email)) = lower(btrim(p_email))));
    IF cardinality(v_ids) = 0 THEN
        RETURN 0;
    END IF;
    -- El análisis de IA resume el mensaje: se elimina
    DELETE FROM public.request_analyses WHERE request_id = ANY (v_ids);
    UPDATE public.requests
    SET first_name = 'Anonimizado', last_name = '', email = 'anonimizado@anonimizado.invalid',
        phone = NULL, message = NULL
    WHERE id = ANY (v_ids);
    RETURN cardinality(v_ids);
END;
$$;
REVOKE ALL ON FUNCTION private.scrub_client_requests(UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated;

-- Núcleo de la anonimización (sin comprobaciones de permisos: lo llaman las funciones de abajo)
CREATE OR REPLACE FUNCTION private.anonymize_client_core(p_client UUID, p_actor UUID, p_action TEXT, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    c public.clients%ROWTYPE;
    v_appts UUID[];
BEGIN
    SELECT * INTO c FROM public.clients WHERE id = p_client FOR UPDATE;
    IF NOT FOUND OR c.anonymized_at IS NOT NULL THEN
        RETURN;
    END IF;
    SELECT COALESCE(array_agg(a.id), '{}') INTO v_appts FROM public.appointments a WHERE a.client_id = c.id;

    PERFORM private.scrub_client_requests(c.clinic_id, c.id, c.email);

    UPDATE public.clients
    SET first_name = 'Cliente', last_name = 'anonimizado', phone = NULL, email = NULL, notes = NULL,
        anonymized_at = NOW(), retention_hold_reason = NULL
    WHERE id = c.id;

    IF cardinality(v_appts) > 0 THEN
        -- Las citas se conservan (agenda y estadísticas) sin texto libre
        UPDATE public.appointments SET notes = NULL, cancel_reason = NULL
        WHERE id = ANY (v_appts) AND (notes IS NOT NULL OR cancel_reason IS NOT NULL);
        -- Historial: se conservan los cambios pero no el texto libre (también el que acaba de registrarse)
        UPDATE public.appointment_history h
        SET changes = (
            SELECT COALESCE(jsonb_object_agg(e.key,
                CASE WHEN e.key IN ('notes', 'cancel_reason')
                     THEN '{"old": "[anonimizado]", "new": "[anonimizado]"}'::JSONB ELSE e.value END), '{}'::JSONB)
            FROM jsonb_each(h.changes) e)
        WHERE h.appointment_id = ANY (v_appts) AND (h.changes ? 'notes' OR h.changes ? 'cancel_reason');
        UPDATE public.notifications SET body = 'Datos del cliente anonimizados'
        WHERE appointment_id = ANY (v_appts);
        -- Cola de correos: sin destinatario ni contenido; lo pendiente ya no sale
        UPDATE public.email_outbox
        SET to_email = '', payload = '{}'::JSONB,
            status = CASE WHEN status = 'pending' THEN 'cancelled' ELSE status END,
            last_error = CASE WHEN status = 'pending' THEN 'Cliente anonimizado' ELSE last_error END
        WHERE appointment_id = ANY (v_appts);
        DELETE FROM public.appointment_cancel_tokens WHERE appointment_id = ANY (v_appts);
        DELETE FROM public.appointment_verify_tokens WHERE appointment_id = ANY (v_appts);
    END IF;

    INSERT INTO public.privacy_log (clinic_id, client_id, action, actor, reason)
    VALUES (c.clinic_id, c.id, p_action, p_actor, left(NULLIF(btrim(p_reason), ''), 300));
END;
$$;
REVOKE ALL ON FUNCTION private.anonymize_client_core(UUID, UUID, TEXT, TEXT) FROM PUBLIC, anon, authenticated;

-- Anonimizar un cliente (solo administrador). Se conservan sus citas, sin datos que lo identifiquen.
CREATE OR REPLACE FUNCTION public.anonymize_client(p_client UUID, p_reason TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    c public.clients%ROWTYPE;
BEGIN
    SELECT * INTO c FROM public.clients WHERE id = p_client FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Cliente no encontrado.' USING ERRCODE = 'P0002';
    END IF;
    PERFORM private.require_role(c.clinic_id, ARRAY['admin']);
    IF c.anonymized_at IS NOT NULL THEN
        RAISE EXCEPTION 'Este cliente ya está anonimizado.' USING ERRCODE = 'BZ002';
    END IF;
    IF c.retention_hold THEN
        RAISE EXCEPTION 'Este cliente está marcado para conservar sus datos. Quita antes la conservación.' USING ERRCODE = 'BZ002';
    END IF;
    IF EXISTS (SELECT 1 FROM public.appointments a
               WHERE a.client_id = c.id AND a.status IN ('pending', 'confirmed') AND a.starts_at > NOW()) THEN
        RAISE EXCEPTION 'El cliente tiene citas futuras activas. Cancélalas o espera a que pasen antes de anonimizarlo.' USING ERRCODE = 'BZ002';
    END IF;
    PERFORM private.anonymize_client_core(c.id, (SELECT auth.uid()), 'anonymize', p_reason);
END;
$$;

-- Eliminar un cliente sin citas (solo administrador). Con citas hay que anonimizarlo.
CREATE OR REPLACE FUNCTION public.delete_client(p_client UUID, p_reason TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    c public.clients%ROWTYPE;
BEGIN
    SELECT * INTO c FROM public.clients WHERE id = p_client FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Cliente no encontrado.' USING ERRCODE = 'P0002';
    END IF;
    PERFORM private.require_role(c.clinic_id, ARRAY['admin']);
    IF c.retention_hold THEN
        RAISE EXCEPTION 'Este cliente está marcado para conservar sus datos. Quita antes la conservación.' USING ERRCODE = 'BZ002';
    END IF;
    IF EXISTS (SELECT 1 FROM public.appointments a WHERE a.client_id = c.id) THEN
        RAISE EXCEPTION 'El cliente tiene citas registradas: no se puede eliminar sin perder el histórico de la agenda. Anonimízalo.' USING ERRCODE = 'BZ002';
    END IF;
    PERFORM private.scrub_client_requests(c.clinic_id, c.id, c.email);
    DELETE FROM public.clients WHERE id = c.id;
    INSERT INTO public.privacy_log (clinic_id, client_id, action, actor, reason)
    VALUES (c.clinic_id, c.id, 'delete', (SELECT auth.uid()), left(NULLIF(btrim(p_reason), ''), 300));
END;
$$;

-- Conservación (legal hold): impide anonimizar o eliminar mientras esté activa
CREATE OR REPLACE FUNCTION public.set_client_retention_hold(p_client UUID, p_hold BOOLEAN, p_reason TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    c public.clients%ROWTYPE;
BEGIN
    SELECT * INTO c FROM public.clients WHERE id = p_client FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Cliente no encontrado.' USING ERRCODE = 'P0002';
    END IF;
    PERFORM private.require_role(c.clinic_id, ARRAY['admin']);
    IF c.anonymized_at IS NOT NULL THEN
        RAISE EXCEPTION 'Este cliente ya está anonimizado.' USING ERRCODE = 'BZ002';
    END IF;
    IF p_hold IS NULL THEN
        RAISE EXCEPTION 'Indica si se conserva o no.' USING ERRCODE = '22023';
    END IF;
    IF p_hold AND COALESCE(btrim(p_reason), '') = '' THEN
        RAISE EXCEPTION 'Indica el motivo de la conservación.' USING ERRCODE = 'BZ001';
    END IF;
    UPDATE public.clients
    SET retention_hold = p_hold,
        retention_hold_reason = CASE WHEN p_hold THEN left(btrim(p_reason), 200) END
    WHERE id = c.id;
    INSERT INTO public.privacy_log (clinic_id, client_id, action, actor, reason)
    VALUES (c.clinic_id, c.id, CASE WHEN p_hold THEN 'hold_on' ELSE 'hold_off' END, (SELECT auth.uid()),
            left(NULLIF(btrim(p_reason), ''), 300));
END;
$$;

-- Clientes candidatos a anonimización automática por inactividad (si la clínica la ha activado)
CREATE OR REPLACE FUNCTION private.inactive_client_ids(p_clinic UUID, p_days INTEGER)
RETURNS SETOF UUID
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT c.id
    FROM public.clients c
    WHERE c.clinic_id = p_clinic AND c.anonymized_at IS NULL AND NOT c.retention_hold
      AND p_days IS NOT NULL
      AND GREATEST(c.created_at, c.updated_at,
                   COALESCE((SELECT max(a.starts_at) FROM public.appointments a WHERE a.client_id = c.id), c.created_at),
                   COALESCE((SELECT max(r.created_at) FROM public.requests r WHERE r.client_id = c.id), c.created_at))
          < NOW() - p_days * INTERVAL '1 day'
      AND NOT EXISTS (SELECT 1 FROM public.appointments a
                      WHERE a.client_id = c.id AND a.status IN ('pending', 'confirmed') AND a.starts_at > NOW())
$$;
REVOKE ALL ON FUNCTION private.inactive_client_ids(UUID, INTEGER) FROM PUBLIC, anon, authenticated;

-- Vista previa (solo administrador): qué limpiaría ahora la tarea de retención
CREATE OR REPLACE FUNCTION public.retention_preview(p_clinic UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    s public.clinic_settings%ROWTYPE;
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin']);
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = p_clinic;
    RETURN jsonb_build_object(
        'email_log_retention_days', s.email_log_retention_days,
        'notification_retention_days', s.notification_retention_days,
        'client_inactivity_anonymize_days', s.client_inactivity_anonymize_days,
        'email_rows', CASE WHEN s.email_log_retention_days IS NULL THEN 0 ELSE (
            SELECT COUNT(*) FROM public.email_outbox o
            WHERE o.clinic_id = p_clinic AND o.status IN ('sent', 'failed', 'cancelled', 'blocked')
              AND COALESCE(o.sent_at, o.claimed_at, o.created_at) < NOW() - s.email_log_retention_days * INTERVAL '1 day') END,
        'read_notifications', CASE WHEN s.notification_retention_days IS NULL THEN 0 ELSE (
            SELECT COUNT(*) FROM public.notifications n
            WHERE n.clinic_id = p_clinic AND n.read_at IS NOT NULL
              AND n.created_at < NOW() - s.notification_retention_days * INTERVAL '1 day') END,
        'clients_to_anonymize', (SELECT COUNT(*) FROM private.inactive_client_ids(p_clinic, s.client_inactivity_anonymize_days)),
        'clients_on_hold', (SELECT COUNT(*) FROM public.clients c WHERE c.clinic_id = p_clinic AND c.retention_hold),
        'clients_anonymized', (SELECT COUNT(*) FROM public.clients c WHERE c.clinic_id = p_clinic AND c.anonymized_at IS NOT NULL)
    );
END;
$$;

-- Tarea de retención: limpieza técnica y, solo donde la clínica lo haya configurado, anonimización
-- por inactividad. Pensada para pg_cron (una vez al día) o service_role. NUNCA borra citas ni clientes.
CREATE OR REPLACE FUNCTION private.run_retention(p_clinic UUID DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    s RECORD;
    v_id UUID;
    v_emails INTEGER := 0;
    v_notif INTEGER := 0;
    v_clients INTEGER := 0;
    v_tokens INTEGER := 0;
    v_rate INTEGER := 0;
    v_n INTEGER;
BEGIN
    FOR s IN SELECT * FROM public.clinic_settings cs WHERE p_clinic IS NULL OR cs.clinic_id = p_clinic LOOP
        IF s.email_log_retention_days IS NOT NULL THEN
            DELETE FROM public.email_outbox o
            WHERE o.clinic_id = s.clinic_id AND o.status IN ('sent', 'failed', 'cancelled', 'blocked')
              AND COALESCE(o.sent_at, o.claimed_at, o.created_at) < NOW() - s.email_log_retention_days * INTERVAL '1 day';
            GET DIAGNOSTICS v_n = ROW_COUNT; v_emails := v_emails + v_n;
        END IF;
        IF s.notification_retention_days IS NOT NULL THEN
            DELETE FROM public.notifications n
            WHERE n.clinic_id = s.clinic_id AND n.read_at IS NOT NULL
              AND n.created_at < NOW() - s.notification_retention_days * INTERVAL '1 day';
            GET DIAGNOSTICS v_n = ROW_COUNT; v_notif := v_notif + v_n;
        END IF;
        IF s.client_inactivity_anonymize_days IS NOT NULL THEN
            FOR v_id IN SELECT * FROM private.inactive_client_ids(s.clinic_id, s.client_inactivity_anonymize_days) LOOP
                PERFORM private.anonymize_client_core(v_id, NULL, 'auto_anonymize',
                    format('Inactividad superior a %s días (configurado por la clínica)', s.client_inactivity_anonymize_days));
                v_clients := v_clients + 1;
            END LOOP;
        END IF;
    END LOOP;

    -- Limpieza técnica global (solo en la ejecución general)
    IF p_clinic IS NULL THEN
        -- Correos en estado final que aún conserven contenido (defensivo)
        UPDATE public.email_outbox SET payload = '{}'::JSONB
        WHERE status IN ('sent', 'failed', 'cancelled', 'blocked') AND payload <> '{}'::JSONB;
        -- Enlaces caducados: ya no sirven (cancelación: 30 días de gracia; verificación: 1 día)
        DELETE FROM public.appointment_cancel_tokens WHERE expires_at < NOW() - INTERVAL '30 days';
        GET DIAGNOSTICS v_n = ROW_COUNT; v_tokens := v_tokens + v_n;
        DELETE FROM public.appointment_verify_tokens WHERE expires_at < NOW() - INTERVAL '1 day';
        GET DIAGNOSTICS v_n = ROW_COUNT; v_tokens := v_tokens + v_n;
        DELETE FROM public.public_rate_events WHERE at < NOW() - INTERVAL '2 days';
        GET DIAGNOSTICS v_rate = ROW_COUNT;
    END IF;

    RETURN jsonb_build_object('email_rows', v_emails, 'read_notifications', v_notif,
                              'clients_anonymized', v_clients, 'tokens', v_tokens, 'rate_events', v_rate);
END;
$$;
REVOKE ALL ON FUNCTION private.run_retention(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.run_retention()
RETURNS JSONB
LANGUAGE sql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$ SELECT private.run_retention(NULL) $$;
REVOKE ALL ON FUNCTION public.run_retention() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.run_retention() TO service_role;

DO $$
DECLARE
    f TEXT;
BEGIN
    FOREACH f IN ARRAY ARRAY[
        'public.anonymize_client(uuid,text)',
        'public.delete_client(uuid,text)',
        'public.set_client_retention_hold(uuid,boolean,text)',
        'public.retention_preview(uuid)'
    ]
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
    END LOOP;
END;
$$;

COMMIT;
