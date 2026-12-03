-- =====================================================================
-- BIZFLOW - 16: acceso de n8n con mínimo privilegio (M-07) y cuota de IA por clínica (M-08)
-- =====================================================================
-- Ejecutar DESPUÉS de 07–15. Se puede repetir (idempotente). Si vuelves a ejecutar 14 o 15,
-- ejecuta después otra vez este script (16 redefine claim_email_outbox y mark_email_outbox).
--
-- M-07
--   * La URL pública de los enlaces (cancelar / verificar) ya NO la decide quien llama a
--     claim_email_outbox: la fija la plataforma con private.platform_set_public_base_url()
--     (solo el propietario de la base de datos). Si n8n pasa una URL distinta, la llamada falla
--     sin reclamar nada. Validación estricta: https, host en minúsculas, sin usuario, puerto,
--     consulta ni fragmento raros; http solo para localhost (pruebas).
--   * Registro de «trabajadores de correo» (private.email_workers): cada rol de base de datos que
--     puede reclamar correos está registrado, se puede deshabilitar al instante y puede tener un
--     alcance por clínicas (aislamiento: los correos de esas clínicas solo los ve ese rol).
--     bizflow_n8n queda registrado con alcance global (comportamiento anterior).
--   * Rotación sin corte: platform_register_email_worker('bizflow_n8n_2') crea un segundo rol con
--     los mismos permisos; se cambia la credencial de n8n y se retira el anterior.
--   * service_role ya no puede reclamar ni marcar correos (no lo necesita nadie).
--   * Registro de reclamaciones sin datos personales (private.email_worker_log).
--   * Avisos de «nueva solicitud» por la cola de correos (tipo clinic_new_request) al correo de
--     avisos de CADA clínica, con los mismos controles que el resto de correos. El workflow antiguo
--     «Nueva solicitud» (que necesitaba leer la tabla requests con un usuario privilegiado) deja de
--     ser necesario.
-- M-08
--   * Cuota de IA por clínica (además de por usuario) y opción de desactivar la IA por clínica.
--   * Los límites por clínica solo los cambia la plataforma (control de costes).
--   * Un mismo análisis no se paga dos veces si se pide a la vez.
-- =====================================================================

BEGIN;

CREATE SCHEMA IF NOT EXISTS private;

-- =====================================================================
-- M-07 · URL pública de los enlaces
-- =====================================================================
CREATE TABLE IF NOT EXISTS private.platform_settings (
    id BOOLEAN PRIMARY KEY DEFAULT TRUE CHECK (id),
    public_base_url TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_by TEXT
);
INSERT INTO private.platform_settings (id) VALUES (TRUE) ON CONFLICT (id) DO NOTHING;
REVOKE ALL ON TABLE private.platform_settings FROM PUBLIC, anon, authenticated, service_role;

-- Normaliza y valida una URL base. Devuelve NULL si está vacía; error 22023 si no es válida.
CREATE OR REPLACE FUNCTION private.normalize_public_base_url(p_url TEXT)
RETURNS TEXT
LANGUAGE plpgsql IMMUTABLE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v TEXT := regexp_replace(btrim(COALESCE(p_url, '')), '/+$', '');
    v_port TEXT;
BEGIN
    IF v = '' THEN
        RETURN NULL;
    END IF;
    IF length(v) > 200
       OR NOT (
            v ~ '^https://([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$'
         OR v ~ '^http://(localhost|127\.0\.0\.1)(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$')
       OR v ~ '/\.\.?(/|$)' THEN
        RAISE EXCEPTION 'URL pública no válida: usa https://dominio[/ruta], sin usuario, parámetros ni fragmentos.'
            USING ERRCODE = '22023';
    END IF;
    v_port := substring(v FROM '^https?://[^/:]+:([0-9]+)');
    IF v_port IS NOT NULL AND (v_port::INTEGER < 1 OR v_port::INTEGER > 65535) THEN
        RAISE EXCEPTION 'URL pública no válida: puerto fuera de rango.' USING ERRCODE = '22023';
    END IF;
    RETURN v;
END;
$$;
REVOKE ALL ON FUNCTION private.normalize_public_base_url(TEXT) FROM PUBLIC, anon, authenticated, service_role;

-- Operación de plataforma (SQL Editor, propietario de la base de datos):
--   SELECT private.platform_set_public_base_url('https://citas.tudominio.es');
CREATE OR REPLACE FUNCTION private.platform_set_public_base_url(p_url TEXT)
RETURNS TEXT
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    v TEXT;
BEGIN
    IF current_user IN ('anon', 'authenticated', 'service_role', 'authenticator') OR current_user LIKE 'bizflow\_n8n%' THEN
        RAISE EXCEPTION 'Operación reservada a la plataforma.' USING ERRCODE = '42501';
    END IF;
    v := private.normalize_public_base_url(p_url);
    UPDATE private.platform_settings SET public_base_url = v, updated_at = NOW(), updated_by = current_user;
    RETURN COALESCE(v, '(sin URL: no se generarán enlaces)');
END;
$$;
REVOKE ALL ON FUNCTION private.platform_set_public_base_url(TEXT) FROM PUBLIC, anon, authenticated, service_role;

-- =====================================================================
-- M-07 · Registro de trabajadores de correo (roles que pueden reclamar la cola)
-- =====================================================================
CREATE TABLE IF NOT EXISTS private.email_workers (
    worker_role TEXT PRIMARY KEY,
    clinic_ids UUID[],                -- NULL = global (todas las clínicas sin trabajador propio)
    enabled BOOLEAN NOT NULL DEFAULT TRUE,
    note TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    last_claim_at TIMESTAMPTZ,
    CHECK (clinic_ids IS NULL OR cardinality(clinic_ids) > 0)
);
REVOKE ALL ON TABLE private.email_workers FROM PUBLIC, anon, authenticated, service_role;
-- El rol de 13 conserva su comportamiento (global) salvo que la plataforma lo cambie
INSERT INTO private.email_workers (worker_role, clinic_ids, note)
VALUES ('bizflow_n8n', NULL, 'Rol de n8n creado por 13-n8n-role.sql')
ON CONFLICT (worker_role) DO NOTHING;

-- Registro de reclamaciones (sin datos personales): quién, cuándo, cuántos y de cuántas clínicas
CREATE TABLE IF NOT EXISTS private.email_worker_log (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    worker TEXT NOT NULL,
    claimed INTEGER NOT NULL,
    clinics INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS email_worker_log_at_idx ON private.email_worker_log (at);
REVOKE ALL ON TABLE private.email_worker_log FROM PUBLIC, anon, authenticated, service_role;

-- Identidad real de quien llama (dentro de una función SECURITY DEFINER current_user es el
-- propietario): el rol activado con SET ROLE (PostgREST, pruebas) o, si no, el usuario de la conexión.
CREATE OR REPLACE FUNCTION private.email_worker_identity()
RETURNS TEXT
LANGUAGE sql STABLE
SET search_path = pg_catalog, pg_temp
AS $$
    SELECT CASE WHEN COALESCE(current_setting('role', TRUE), 'none') NOT IN ('none', '')
                THEN current_setting('role', TRUE) ELSE session_user::TEXT END
$$;
REVOKE ALL ON FUNCTION private.email_worker_identity() FROM PUBLIC, anon, authenticated, service_role;

-- Alcance del trabajador: allowed, ámbito (NULL = global) y clínicas excluidas del global
CREATE OR REPLACE FUNCTION private.email_worker_scope(OUT worker TEXT, OUT scope UUID[], OUT excluded UUID[])
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
    w private.email_workers%ROWTYPE;
BEGIN
    worker := private.email_worker_identity();
    excluded := '{}';
    IF worker IN ('postgres', 'supabase_admin') THEN
        scope := NULL;                -- propietario: mantenimiento y pruebas, sin restricción
        RETURN;
    END IF;
    SELECT * INTO w FROM private.email_workers ew WHERE ew.worker_role = worker;
    IF NOT FOUND OR NOT w.enabled THEN
        RAISE EXCEPTION 'Este acceso no está autorizado para enviar correos (trabajador «%» no registrado o deshabilitado).', worker
            USING ERRCODE = '42501';
    END IF;
    scope := w.clinic_ids;
    IF scope IS NULL THEN
        SELECT COALESCE(array_agg(DISTINCT c), '{}') INTO excluded
        FROM private.email_workers ew, unnest(ew.clinic_ids) c
        WHERE ew.clinic_ids IS NOT NULL;
    END IF;
END;
$$;
REVOKE ALL ON FUNCTION private.email_worker_scope() FROM PUBLIC, anon, authenticated, service_role;

-- Alta (o actualización) de un trabajador. Crea el rol SIN login: la contraseña la pones tú a mano.
--   SELECT private.platform_register_email_worker('bizflow_n8n_2');                       -- global
--   SELECT private.platform_register_email_worker('bizflow_n8n_aurora', ARRAY['<id>']::uuid[]);
CREATE OR REPLACE FUNCTION private.platform_register_email_worker(p_role TEXT, p_clinics UUID[] DEFAULT NULL, p_note TEXT DEFAULT NULL)
RETURNS TEXT
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    r RECORD;
BEGIN
    IF current_user IN ('anon', 'authenticated', 'service_role', 'authenticator') OR current_user LIKE 'bizflow\_n8n%' THEN
        RAISE EXCEPTION 'Operación reservada a la plataforma.' USING ERRCODE = '42501';
    END IF;
    IF p_role IS NULL OR p_role !~ '^bizflow_n8n(_[a-z0-9]{1,30})?$' THEN
        RAISE EXCEPTION 'Nombre de rol no válido: debe ser bizflow_n8n o bizflow_n8n_<sufijo> (minúsculas y números).'
            USING ERRCODE = '22023';
    END IF;
    IF p_clinics IS NOT NULL AND (cardinality(p_clinics) = 0
        OR EXISTS (SELECT 1 FROM unnest(p_clinics) c WHERE NOT EXISTS (SELECT 1 FROM public.clinics k WHERE k.id = c))) THEN
        RAISE EXCEPTION 'Alguna de las clínicas indicadas no existe.' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO r FROM pg_roles WHERE rolname = p_role;
    IF NOT FOUND THEN
        EXECUTE format('CREATE ROLE %I NOLOGIN NOINHERIT NOBYPASSRLS NOSUPERUSER NOCREATEDB NOCREATEROLE', p_role);
    ELSIF r.rolsuper OR r.rolbypassrls OR r.rolcreaterole OR r.rolcreatedb THEN
        RAISE EXCEPTION 'El rol % tiene privilegios elevados: no se puede usar para n8n.', p_role USING ERRCODE = '42501';
    END IF;
    EXECUTE format('GRANT USAGE ON SCHEMA public TO %I', p_role);
    EXECUTE format('REVOKE ALL ON ALL TABLES IN SCHEMA public FROM %I', p_role);
    EXECUTE format('GRANT EXECUTE ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) TO %I', p_role);
    EXECUTE format('GRANT EXECUTE ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) TO %I', p_role);
    INSERT INTO private.email_workers (worker_role, clinic_ids, enabled, note)
    VALUES (p_role, p_clinics, TRUE, left(p_note, 300))
    ON CONFLICT (worker_role) DO UPDATE
    SET clinic_ids = EXCLUDED.clinic_ids, enabled = TRUE, note = COALESCE(EXCLUDED.note, email_workers.note), updated_at = NOW();
    RETURN format('Trabajador %s registrado (%s). Define su contraseña a mano con ALTER ROLE ... LOGIN PASSWORD.',
                  p_role, CASE WHEN p_clinics IS NULL THEN 'global' ELSE cardinality(p_clinics) || ' clínica(s)' END);
END;
$$;
REVOKE ALL ON FUNCTION private.platform_register_email_worker(TEXT, UUID[], TEXT) FROM PUBLIC, anon, authenticated, service_role;

-- Interruptor inmediato (sin tocar n8n): un trabajador deshabilitado no puede reclamar ni marcar
CREATE OR REPLACE FUNCTION private.platform_set_email_worker_enabled(p_role TEXT, p_enabled BOOLEAN)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
    IF current_user IN ('anon', 'authenticated', 'service_role', 'authenticator') OR current_user LIKE 'bizflow\_n8n%' THEN
        RAISE EXCEPTION 'Operación reservada a la plataforma.' USING ERRCODE = '42501';
    END IF;
    UPDATE private.email_workers SET enabled = COALESCE(p_enabled, FALSE), updated_at = NOW() WHERE worker_role = p_role;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Trabajador no registrado.' USING ERRCODE = 'P0002';
    END IF;
END;
$$;
REVOKE ALL ON FUNCTION private.platform_set_email_worker_enabled(TEXT, BOOLEAN) FROM PUBLIC, anon, authenticated, service_role;

-- Retirada definitiva (tras una rotación): sin permisos, sin login y fuera del registro
CREATE OR REPLACE FUNCTION private.platform_retire_email_worker(p_role TEXT)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
    IF current_user IN ('anon', 'authenticated', 'service_role', 'authenticator') OR current_user LIKE 'bizflow\_n8n%' THEN
        RAISE EXCEPTION 'Operación reservada a la plataforma.' USING ERRCODE = '42501';
    END IF;
    IF p_role IS NULL OR p_role !~ '^bizflow_n8n(_[a-z0-9]{1,30})?$' THEN
        RAISE EXCEPTION 'Nombre de rol no válido.' USING ERRCODE = '22023';
    END IF;
    DELETE FROM private.email_workers WHERE worker_role = p_role;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = p_role) THEN
        EXECUTE format('REVOKE EXECUTE ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) FROM %I', p_role);
        EXECUTE format('REVOKE EXECUTE ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) FROM %I', p_role);
        EXECUTE format('ALTER ROLE %I NOLOGIN', p_role);
    END IF;
END;
$$;
REVOKE ALL ON FUNCTION private.platform_retire_email_worker(TEXT) FROM PUBLIC, anon, authenticated, service_role;

-- =====================================================================
-- M-07 · Avisos de nueva solicitud por la cola de correos (sustituye al workflow «Nueva solicitud»)
-- =====================================================================
ALTER TABLE public.email_outbox DROP CONSTRAINT IF EXISTS email_outbox_kind_check;
ALTER TABLE public.email_outbox ADD CONSTRAINT email_outbox_kind_check CHECK (kind IN (
    'clinic_requested', 'clinic_confirmed', 'clinic_modified', 'clinic_cancelled', 'clinic_new_request',
    'client_received', 'client_confirmed', 'client_modified', 'client_cancelled', 'client_reminder', 'client_verify'));

-- Se encola al registrar la solicitud. Contenido mínimo: nombre, servicio y fecha. El mensaje (que
-- puede contener datos de salud), el teléfono y el correo NO viajan por correo: se leen en BizFlow.
CREATE OR REPLACE FUNCTION private.requests_notify_clinic()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    s public.clinic_settings%ROWTYPE;
    c public.clinics%ROWTYPE;
    v_to TEXT;
    v_hour INTEGER;
    v_day INTEGER;
BEGIN
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = NEW.clinic_id;
    v_to := NULLIF(btrim(COALESCE(s.notification_email, '')), '');
    IF NOT FOUND OR NOT s.email_sending_enabled OR v_to IS NULL OR NOT private.is_valid_email(v_to) THEN
        RETURN NEW;   -- sin aviso por correo (la solicitud se ve igualmente en BizFlow)
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('bizflow-email:' || NEW.clinic_id::TEXT, 0));
    SELECT COUNT(*) FILTER (WHERE o.created_at > NOW() - INTERVAL '1 hour'), COUNT(*) INTO v_hour, v_day
    FROM public.email_outbox o
    WHERE o.clinic_id = NEW.clinic_id AND o.created_at > NOW() - INTERVAL '24 hours'
      AND o.status NOT IN ('blocked', 'cancelled') AND o.kind <> 'client_reminder';
    IF v_hour >= s.email_max_per_hour OR v_day >= s.email_max_per_day THEN
        RETURN NEW;   -- A-01: límite de la clínica; el aviso interno de la app sigue existiendo
    END IF;
    SELECT * INTO c FROM public.clinics WHERE id = NEW.clinic_id;
    INSERT INTO public.email_outbox (clinic_id, appointment_id, kind, to_email, payload, dedupe_key)
    VALUES (NEW.clinic_id, NULL, 'clinic_new_request', v_to,
            jsonb_build_object(
                'clinic_name', c.name,
                'client_name', left(btrim(COALESCE(NEW.first_name, '') || ' ' || COALESCE(NEW.last_name, '')), 160),
                'service_name', left(NEW.service, 100),
                'date_text', private.fmt_date_es(COALESCE(NEW.created_at, NOW()), c.timezone),
                'time_text', private.fmt_time(COALESCE(NEW.created_at, NOW()), c.timezone)),
            'request:' || NEW.id)
    ON CONFLICT (dedupe_key) DO NOTHING;
    NEW.notified_at := NOW();
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.requests_notify_clinic() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS requests_notify_clinic ON public.requests;
CREATE TRIGGER requests_notify_clinic BEFORE INSERT ON public.requests
FOR EACH ROW EXECUTE FUNCTION private.requests_notify_clinic();

-- M-06 + M-07: al anonimizar, el aviso de nueva solicitud pendiente también se vacía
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
    UPDATE public.email_outbox
    SET payload = '{}'::JSONB,
        status = CASE WHEN status = 'pending' THEN 'cancelled' ELSE status END,
        last_error = CASE WHEN status = 'pending' THEN 'Cliente anonimizado' ELSE last_error END
    WHERE clinic_id = p_clinic AND dedupe_key = ANY (SELECT 'request:' || x FROM unnest(v_ids) x);
    RETURN cardinality(v_ids);
END;
$$;
REVOKE ALL ON FUNCTION private.scrub_client_requests(UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated;

-- =====================================================================
-- M-07 · claim / mark con alcance, URL de plataforma y registro
-- =====================================================================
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
    v_base TEXT;
    v_payload JSONB;
    v_hour INTEGER;
    v_day INTEGER;
    v_worker TEXT;
    v_scope UUID[];
    v_excluded UUID[];
    v_claimed INTEGER := 0;
    v_clinics UUID[] := '{}';
BEGIN
    -- Quién llama y qué clínicas puede ver (error si no es un trabajador registrado y habilitado)
    SELECT w.worker, w.scope, w.excluded INTO v_worker, v_scope, v_excluded FROM private.email_worker_scope() w;

    -- M-07: la URL de los enlaces es la de la plataforma. Quien llama no puede elegir otra.
    SELECT ps.public_base_url INTO v_base FROM private.platform_settings ps WHERE ps.id;
    IF p_base_url IS NOT NULL AND btrim(p_base_url) <> ''
       AND private.normalize_public_base_url(p_base_url) IS DISTINCT FROM v_base THEN
        RAISE EXCEPTION 'La URL pública indicada no coincide con la configurada en la plataforma (private.platform_set_public_base_url). No se ha reclamado ningún correo.'
            USING ERRCODE = '42501';
    END IF;

    IF p_limit IS NULL OR p_limit < 1 OR p_limit > 50 THEN p_limit := 10; END IF;

    -- Una sola reclamación a la vez: los recuentos de envío por clínica son exactos
    PERFORM pg_advisory_xact_lock(hashtextextended('bizflow-claim', 0));

    -- Caducidad de reservas no verificadas (operación del sistema, no devuelve datos)
    PERFORM private.expire_public_bookings(NULL);

    -- Recupera envíos que quedaron colgados (solo los de su ámbito)
    UPDATE public.email_outbox o
    SET status = CASE WHEN o.attempts >= 5 THEN 'failed' ELSE 'pending' END,
        last_error = 'Envío sin confirmar tras 15 minutos'
    WHERE o.status = 'sending' AND o.claimed_at < NOW() - INTERVAL '15 minutes'
      AND (CASE WHEN v_scope IS NOT NULL THEN o.clinic_id = ANY (v_scope) ELSE NOT (o.clinic_id = ANY (v_excluded)) END);

    FOR r IN
        SELECT o.* FROM public.email_outbox o
        WHERE o.status = 'pending' AND o.send_after <= NOW()
          AND (CASE WHEN v_scope IS NOT NULL THEN o.clinic_id = ANY (v_scope) ELSE NOT (o.clinic_id = ANY (v_excluded)) END)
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

        -- Límite de ENVÍO por clínica (cubre todos los tipos)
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
            -- La cita siempre es la de la fila de la cola y de su misma clínica
            SELECT * INTO a FROM public.appointments x WHERE x.id = r.appointment_id AND x.clinic_id = r.clinic_id;
            v_found := FOUND;
        END IF;

        IF r.kind = 'client_reminder' AND (
               NOT v_found OR a.status <> 'confirmed' OR a.starts_at <= NOW()
               OR a.starts_at IS DISTINCT FROM (r.payload ->> 'starts_at')::TIMESTAMPTZ
               OR (r.payload ? 'reminder_rev' AND a.reminder_rev IS DISTINCT FROM (r.payload ->> 'reminder_rev')::INTEGER)) THEN
            UPDATE public.email_outbox SET status = 'cancelled', payload = '{}'::JSONB,
                last_error = 'La cita ya no requiere recordatorio' WHERE email_outbox.id = r.id;
            CONTINUE;
        END IF;

        IF r.kind = 'client_verify' THEN
            IF NOT v_found OR a.status <> 'pending' OR a.client_verified_at IS NOT NULL
               OR a.verify_deadline IS NULL OR a.verify_deadline <= NOW() OR v_base IS NULL THEN
                UPDATE public.email_outbox SET status = 'cancelled', payload = '{}'::JSONB,
                    last_error = CASE WHEN v_base IS NULL THEN 'Falta la URL pública de la plataforma' ELSE 'La reserva ya no requiere verificación' END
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

        v_claimed := v_claimed + 1;
        IF NOT (r.clinic_id = ANY (v_clinics)) THEN v_clinics := v_clinics || r.clinic_id; END IF;
        id := r.id; kind := r.kind; to_email := r.to_email; payload := v_payload;
        RETURN NEXT;
    END LOOP;

    UPDATE private.email_workers SET last_claim_at = NOW() WHERE worker_role = v_worker;
    IF v_claimed > 0 THEN
        INSERT INTO private.email_worker_log (worker, claimed, clinics) VALUES (v_worker, v_claimed, cardinality(v_clinics));
    END IF;
    DELETE FROM private.email_worker_log WHERE at < NOW() - INTERVAL '180 days';
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_email_outbox(p_id BIGINT, p_ok BOOLEAN, p_error TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_scope UUID[];
    v_excluded UUID[];
BEGIN
    SELECT w.scope, w.excluded INTO v_scope, v_excluded FROM private.email_worker_scope() w;
    IF p_ok THEN
        UPDATE public.email_outbox o
        SET status = 'sent', sent_at = NOW(), payload = '{}'::JSONB, last_error = NULL
        WHERE o.id = p_id AND o.status = 'sending'
          AND (CASE WHEN v_scope IS NOT NULL THEN o.clinic_id = ANY (v_scope) ELSE NOT (o.clinic_id = ANY (v_excluded)) END);
    ELSE
        UPDATE public.email_outbox o
        SET status = CASE WHEN o.attempts >= 5 THEN 'failed' ELSE 'pending' END,
            payload = CASE WHEN o.attempts >= 5 THEN '{}'::JSONB ELSE o.payload END,
            send_after = NOW() + (o.attempts * INTERVAL '5 minutes'),
            last_error = left(COALESCE(p_error, 'Error de envío'), 300)
        WHERE o.id = p_id AND o.status = 'sending'
          AND (CASE WHEN v_scope IS NOT NULL THEN o.clinic_id = ANY (v_scope) ELSE NOT (o.clinic_id = ANY (v_excluded)) END);
    END IF;
END;
$$;

-- Permisos: solo los trabajadores registrados (y el propietario). service_role ya no los necesita.
REVOKE ALL ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) FROM PUBLIC, anon, authenticated, service_role;
DO $$
DECLARE
    w TEXT;
BEGIN
    FOR w IN SELECT ew.worker_role FROM private.email_workers ew JOIN pg_roles r ON r.rolname = ew.worker_role LOOP
        EXECUTE format('GRANT EXECUTE ON FUNCTION public.claim_email_outbox(INTEGER, TEXT) TO %I', w);
        EXECUTE format('GRANT EXECUTE ON FUNCTION public.mark_email_outbox(BIGINT, BOOLEAN, TEXT) TO %I', w);
    END LOOP;
END;
$$;

-- =====================================================================
-- M-08 · IA: interruptor por clínica y cuota por clínica
-- =====================================================================
ALTER TABLE public.clinic_settings
    ADD COLUMN IF NOT EXISTS ai_enabled BOOLEAN NOT NULL DEFAULT TRUE,
    ADD COLUMN IF NOT EXISTS ai_max_per_day INTEGER NOT NULL DEFAULT 100,
    ADD COLUMN IF NOT EXISTS ai_max_per_minute INTEGER NOT NULL DEFAULT 10;
ALTER TABLE public.clinic_settings DROP CONSTRAINT IF EXISTS clinic_settings_ai_limits_check;
ALTER TABLE public.clinic_settings ADD CONSTRAINT clinic_settings_ai_limits_check
    CHECK (ai_max_per_day BETWEEN 0 AND 10000 AND ai_max_per_minute BETWEEN 1 AND 100);
-- La clínica puede activar o desactivar la IA; los límites (coste) solo la plataforma
GRANT UPDATE (ai_enabled) ON public.clinic_settings TO authenticated;

CREATE OR REPLACE FUNCTION private.guard_ai_settings()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF COALESCE(current_setting('bizflow.platform_op', TRUE), '') = 'on'
       AND current_user NOT IN ('anon', 'authenticated', 'service_role', 'authenticator') AND current_user NOT LIKE 'bizflow\_n8n%' THEN
        RETURN NEW;
    END IF;
    IF TG_OP = 'INSERT' THEN
        NEW.ai_max_per_day := 100;
        NEW.ai_max_per_minute := 10;
    ELSIF NEW.ai_max_per_day IS DISTINCT FROM OLD.ai_max_per_day
       OR NEW.ai_max_per_minute IS DISTINCT FROM OLD.ai_max_per_minute THEN
        RAISE EXCEPTION 'Solo la plataforma puede cambiar los límites de IA de una clínica.' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS clinic_settings_guard_ai ON public.clinic_settings;
CREATE TRIGGER clinic_settings_guard_ai BEFORE INSERT OR UPDATE ON public.clinic_settings
FOR EACH ROW EXECUTE FUNCTION private.guard_ai_settings();

--   SELECT private.platform_set_clinic_ai('<id-clinica>', 200, 10);
CREATE OR REPLACE FUNCTION private.platform_set_clinic_ai(p_clinic UUID, p_max_per_day INTEGER, p_max_per_minute INTEGER DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
    IF current_user IN ('anon', 'authenticated', 'service_role', 'authenticator') OR current_user LIKE 'bizflow\_n8n%' THEN
        RAISE EXCEPTION 'Operación reservada a la plataforma.' USING ERRCODE = '42501';
    END IF;
    PERFORM set_config('bizflow.platform_op', 'on', TRUE);
    UPDATE public.clinic_settings
    SET ai_max_per_day = COALESCE(p_max_per_day, ai_max_per_day),
        ai_max_per_minute = COALESCE(p_max_per_minute, ai_max_per_minute)
    WHERE clinic_id = p_clinic;
    PERFORM set_config('bizflow.platform_op', 'off', TRUE);
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Clínica no encontrada.' USING ERRCODE = 'P0002';
    END IF;
END;
$$;
REVOKE ALL ON FUNCTION private.platform_set_clinic_ai(UUID, INTEGER, INTEGER) FROM PUBLIC, anon, authenticated, service_role;

-- Uso de IA: ahora también por clínica y por solicitud
ALTER TABLE public.ai_usage
    ADD COLUMN IF NOT EXISTS clinic_id UUID REFERENCES public.clinics(id) ON DELETE CASCADE,
    ADD COLUMN IF NOT EXISTS request_id UUID;
CREATE INDEX IF NOT EXISTS ai_usage_clinic_created_idx ON public.ai_usage (clinic_id, created_at DESC);
CREATE INDEX IF NOT EXISTS ai_usage_request_idx ON public.ai_usage (request_id, created_at DESC);

-- Núcleo: devuelve 'ok' o el motivo del rechazo. Serializa por clínica: varios usuarios de la misma
-- clínica no pueden superar el límite combinando cuentas ni peticiones simultáneas.
CREATE OR REPLACE FUNCTION private.ai_consume(p_user UUID, p_clinic UUID, p_request UUID)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    s public.clinic_settings%ROWTYPE;
    v_user_min INTEGER;
    v_user_day INTEGER;
    v_clinic_min INTEGER;
    v_clinic_day INTEGER;
BEGIN
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = p_clinic;
    IF NOT FOUND OR NOT s.ai_enabled THEN
        RETURN 'disabled';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('bizflow-ai:' || p_clinic::TEXT, 0));
    PERFORM pg_advisory_xact_lock(hashtextextended(p_user::TEXT, 0));   -- mismo cerrojo que 06 (por usuario)
    DELETE FROM public.ai_usage WHERE (clinic_id = p_clinic OR user_id = p_user) AND created_at < NOW() - INTERVAL '7 days';

    -- El mismo análisis pedido dos veces a la vez no se paga dos veces
    IF p_request IS NOT NULL AND EXISTS (
        SELECT 1 FROM public.ai_usage u WHERE u.request_id = p_request AND u.created_at > NOW() - INTERVAL '30 seconds') THEN
        RETURN 'in_progress';
    END IF;

    -- Segunda barrera: por usuario (5/min, 30/día, como en 06)
    SELECT COUNT(*) FILTER (WHERE created_at > NOW() - INTERVAL '1 minute'), COUNT(*) INTO v_user_min, v_user_day
    FROM public.ai_usage WHERE user_id = p_user AND created_at > NOW() - INTERVAL '24 hours';
    IF v_user_min >= 5 OR v_user_day >= 30 THEN
        RETURN 'user_limit';
    END IF;

    -- Barrera principal: por clínica (todas las cuentas de la clínica juntas)
    SELECT COUNT(*) FILTER (WHERE created_at > NOW() - INTERVAL '1 minute'), COUNT(*) INTO v_clinic_min, v_clinic_day
    FROM public.ai_usage WHERE clinic_id = p_clinic AND created_at > NOW() - INTERVAL '24 hours';
    IF v_clinic_min >= s.ai_max_per_minute OR v_clinic_day >= s.ai_max_per_day THEN
        RETURN 'clinic_limit';
    END IF;

    INSERT INTO public.ai_usage (user_id, clinic_id, request_id) VALUES (p_user, p_clinic, p_request);
    RETURN 'ok';
END;
$$;
REVOKE ALL ON FUNCTION private.ai_consume(UUID, UUID, UUID) FROM PUBLIC, anon, authenticated, service_role;

-- Lo usa la Edge Function analyze-request (con el token del usuario). La clínica sale de la
-- solicitud, nunca de un parámetro: no se puede gastar la cuota de otra clínica.
CREATE OR REPLACE FUNCTION public.consume_ai_quota_for_request(p_request UUID)
RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user UUID := auth.uid();
    v_clinic UUID;
    v_code TEXT;
BEGIN
    IF v_user IS NULL THEN
        RETURN jsonb_build_object('allowed', FALSE, 'code', 'auth');
    END IF;
    SELECT r.clinic_id INTO v_clinic FROM public.requests r WHERE r.id = p_request;
    -- Misma regla que la RLS de requests: admin o recepción de la clínica (si no, «no encontrada»)
    IF v_clinic IS NULL OR NOT private.has_role(v_clinic, ARRAY['admin', 'receptionist']) THEN
        RETURN jsonb_build_object('allowed', FALSE, 'code', 'not_found');
    END IF;
    v_code := private.ai_consume(v_user, v_clinic, p_request);
    RETURN jsonb_build_object('allowed', v_code = 'ok', 'code', v_code);
END;
$$;
REVOKE ALL ON FUNCTION public.consume_ai_quota_for_request(UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.consume_ai_quota_for_request(UUID) TO authenticated;

-- Compatibilidad con una analyze-request antigua aún desplegada: también aplica la cuota y el
-- interruptor de la clínica (la del usuario; si pertenece a varias o a ninguna, se deniega).
CREATE OR REPLACE FUNCTION public.consume_ai_quota()
RETURNS BOOLEAN
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user UUID := auth.uid();
    v_clinic UUID;
    v_n INTEGER;
BEGIN
    IF v_user IS NULL THEN
        RETURN FALSE;
    END IF;
    SELECT COUNT(*), min(m.clinic_id::TEXT)::UUID INTO v_n, v_clinic
    FROM public.clinic_members m WHERE m.user_id = v_user AND m.role IN ('admin', 'receptionist');
    IF v_n <> 1 THEN
        RETURN FALSE;
    END IF;
    RETURN private.ai_consume(v_user, v_clinic, NULL) = 'ok';
END;
$$;
REVOKE ALL ON FUNCTION public.consume_ai_quota() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.consume_ai_quota() TO authenticated;

-- Estado de la IA para la pantalla de configuración (admin o recepción de la clínica)
CREATE OR REPLACE FUNCTION public.ai_usage_status(p_clinic UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    s public.clinic_settings%ROWTYPE;
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin', 'receptionist']);
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = p_clinic;
    RETURN jsonb_build_object(
        'enabled', s.ai_enabled,
        'clinic_used_today', (SELECT COUNT(*) FROM public.ai_usage u WHERE u.clinic_id = p_clinic AND u.created_at > NOW() - INTERVAL '24 hours'),
        'clinic_max_per_day', s.ai_max_per_day,
        'clinic_max_per_minute', s.ai_max_per_minute,
        'user_used_today', (SELECT COUNT(*) FROM public.ai_usage u WHERE u.user_id = auth.uid() AND u.created_at > NOW() - INTERVAL '24 hours'),
        'user_max_per_day', 30);
END;
$$;
REVOKE ALL ON FUNCTION public.ai_usage_status(UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.ai_usage_status(UUID) TO authenticated;

COMMIT;
