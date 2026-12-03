-- =====================================================
-- BIZFLOW - Reservas públicas
-- =====================================================
--
-- Las reservas públicas NO acceden a las tablas con anon: la página pública llama a la Edge Function
-- `public-booking`, que usa la clave service_role (solo existe en el servidor) para ejecutar estas
-- funciones. Ninguna de ellas es ejecutable por anon ni por authenticated.
--
-- Todas las reglas se validan aquí, en la base de datos:
--   * La clínica debe tener activadas las reservas públicas.
--   * Servicio y profesional deben pertenecer a esa clínica (nunca se confía en los ids del navegador).
--   * Se aplican horario, descansos, ausencias, margen, antelación mínima y máxima, y solapamientos
--     (la misma función private.slot_error que usa el calendario interno).
--   * Controles antiabuso: límite por clave (IP, correo...) y topes por cliente y por clínica.
--
-- Requiere 07-10. Se puede ejecutar varias veces.

BEGIN;

-- -----------------------------------------------------
-- Límite de peticiones (la Edge Function envía claves ya "hasheadas": nunca IP ni correo en claro)
-- -----------------------------------------------------

CREATE TABLE IF NOT EXISTS public.public_rate_events (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    key TEXT NOT NULL CHECK (char_length(key) <= 120),
    at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS public_rate_events_key_idx ON public.public_rate_events(key, at DESC);

ALTER TABLE public.public_rate_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.public_rate_events FROM PUBLIC, anon, authenticated;

-- Devuelve TRUE y registra el evento si no se ha superado el límite; FALSE si se ha superado.
CREATE OR REPLACE FUNCTION public.public_rate_limit(p_key TEXT, p_max INTEGER, p_window_seconds INTEGER)
RETURNS BOOLEAN
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_count INTEGER;
BEGIN
    IF p_key IS NULL OR p_max IS NULL OR p_max < 1 OR p_window_seconds IS NULL OR p_window_seconds < 1 THEN
        RETURN FALSE;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_key, 11));

    IF random() < 0.02 THEN
        DELETE FROM public.public_rate_events WHERE at < NOW() - INTERVAL '2 days';
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM public.public_rate_events
    WHERE key = p_key AND at > NOW() - p_window_seconds * INTERVAL '1 second';

    IF v_count >= p_max THEN
        RETURN FALSE;
    END IF;

    INSERT INTO public.public_rate_events (key) VALUES (p_key);
    RETURN TRUE;
END;
$$;

-- -----------------------------------------------------
-- Información pública de la clínica
-- -----------------------------------------------------

-- Devuelve únicamente datos pensados para ser públicos. Si el slug no existe o las reservas están
-- desactivadas, la respuesta es la misma (no se revela qué clínicas existen).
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
    IF NOT FOUND OR NOT s.public_booking_enabled THEN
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
            'max_advance_days', s.max_advance_days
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

-- -----------------------------------------------------
-- Disponibilidad pública
-- -----------------------------------------------------

-- Franjas libres (cada 15 min) entre dos fechas locales de la clínica (máximo 14 días).
-- Con p_professional NULL ("cualquiera disponible") devuelve las horas en las que al menos un
-- profesional que ofrece el servicio está libre.
CREATE OR REPLACE FUNCTION public.public_availability(
    p_slug TEXT, p_service UUID, p_professional UUID, p_from DATE, p_to DATE
)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    c public.clinics%ROWTYPE;
    v_enabled BOOLEAN;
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
    SELECT public_booking_enabled INTO v_enabled FROM public.clinic_settings WHERE clinic_id = c.id;
    IF NOT COALESCE(v_enabled, FALSE) THEN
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
        SELECT DISTINCT s.slot_start
        FROM private.availability_slots(c.id, p_service, p_professional, p_from, p_to, v_dur, TRUE, NULL) s
    ) x;

    RETURN jsonb_build_object('ok', TRUE, 'timezone', c.timezone, 'duration_minutes', v_dur, 'slots', v_slots);
END;
$$;

-- -----------------------------------------------------
-- Crear una reserva pública
-- -----------------------------------------------------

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
    IF char_length(v_email) > 254 OR v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]{2,}$' THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'invalid', 'error', 'Indica un correo electrónico válido.');
    END IF;
    IF p_starts_at IS NULL OR p_service IS NULL THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'invalid', 'error', 'Datos incompletos.');
    END IF;

    SELECT * INTO c FROM public.clinics WHERE slug = p_slug;
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', FALSE, 'code', 'not_found', 'error', 'Clínica no encontrada.'); END IF;
    SELECT * INTO s FROM public.clinic_settings WHERE clinic_id = c.id;
    IF NOT FOUND OR NOT s.public_booking_enabled THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'not_found', 'error', 'Clínica no encontrada.');
    END IF;

    SELECT * INTO sv FROM public.services WHERE id = p_service AND clinic_id = c.id AND active;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'unavailable', 'error', 'El servicio no está disponible.');
    END IF;

    -- Tope de reservas públicas por clínica y hora (protege frente a inundaciones)
    IF (SELECT COUNT(*) FROM public.appointments a
        WHERE a.clinic_id = c.id AND a.source = 'public' AND a.created_at > NOW() - INTERVAL '1 hour') >= 40 THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'busy',
            'error', 'Estamos recibiendo muchas reservas. Inténtalo de nuevo en unos minutos.');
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
        -- Serializa las reservas simultáneas del mismo profesional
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

    -- Duplicados: un cliente no acumula reservas sin atender
    IF (SELECT COUNT(*) FROM public.appointments a
        WHERE a.client_id = v_client AND a.status IN ('pending', 'confirmed') AND a.starts_at > NOW()) >= 3 THEN
        RETURN jsonb_build_object('ok', FALSE, 'code', 'too_many',
            'error', 'Ya tienes varias reservas activas en esta clínica. Contacta con ella para gestionarlas.');
    END IF;

    BEGIN
        INSERT INTO public.appointments (
            clinic_id, client_id, professional_id, service_id,
            service_name, service_duration_minutes, service_price,
            starts_at, duration_minutes, buffer_minutes, status, source, created_by
        ) VALUES (
            c.id, v_client, v_prof, sv.id,
            sv.name, sv.duration_minutes, sv.price,
            p_starts_at, sv.duration_minutes, s.slot_buffer_minutes, 'pending', 'public', NULL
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
        'clinic_name', c.name,
        'service_name', sv.name,
        'professional_name', v_prof_name,
        'starts_at', p_starts_at,
        'date_text', private.fmt_date_es(p_starts_at, c.timezone),
        'time_text', private.fmt_time(p_starts_at, c.timezone),
        'will_email', s.send_client_emails
    );
END;
$$;

-- -----------------------------------------------------
-- Permisos: solo service_role (Edge Function). Nunca anon ni authenticated.
-- -----------------------------------------------------

REVOKE ALL ON FUNCTION public.public_rate_limit(TEXT, INTEGER, INTEGER) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.public_clinic_info(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.public_availability(TEXT, UUID, UUID, DATE, DATE) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.public_create_booking(TEXT, UUID, UUID, TIMESTAMPTZ, TEXT, TEXT, TEXT, TEXT)
    FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.public_rate_limit(TEXT, INTEGER, INTEGER) TO service_role;
GRANT EXECUTE ON FUNCTION public.public_clinic_info(TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.public_availability(TEXT, UUID, UUID, DATE, DATE) TO service_role;
GRANT EXECUTE ON FUNCTION public.public_create_booking(TEXT, UUID, UUID, TIMESTAMPTZ, TEXT, TEXT, TEXT, TEXT)
    TO service_role;

COMMIT;
