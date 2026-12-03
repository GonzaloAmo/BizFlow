-- =====================================================================
-- BIZFLOW - 17: corrección de hallazgos bajos de la auditoría (B-01, B-06, B-08, B-10, B-11)
-- =====================================================================
-- Ejecutar DESPUÉS de 07–16. Se puede repetir (idempotente). No cambia datos existentes.
-- Si vuelves a ejecutar 07, 12 o 14, ejecuta después otra vez 15, 16 y este script.
--
--   B-01  El enlace de cancelación deja de funcionar (y de mostrar datos) al empezar la cita.
--   B-06  La reserva online en modo «cualquiera» bloquea a los profesionales en orden de id.
--   B-08  Logo y portada solo pueden ser imágenes de la carpeta de la propia clínica en el bucket.
--   B-10  Guardar un horario se serializa con la creación/modificación de citas (mismo bloqueo).
--   B-11  Solo el administrador puede borrar solicitudes.
--   (B-09 se corrige en el propio 12: ya no vuelve público un bucket privado existente.)
-- Generado con scratchpad/gen/gen17.py: las funciones largas son copia exacta de 14 y 12 con los
-- cambios marcados «B-06» y «B-10».
-- =====================================================================

BEGIN;

-- ---------------------------------------------------------------------
-- B-01 · el token de cancelación caduca al empezar la cita
-- ---------------------------------------------------------------------
-- Antes seguía siendo válido hasta 30 días después de la cita (y devolvía clínica, servicio,
-- profesional y fecha). Ahora: válido solo si no ha caducado y la cita aún no ha empezado
-- (también cuando la cita se adelanta después de enviar el enlace).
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
      AND t.expires_at > NOW()
      AND x.starts_at > NOW();
    IF NOT FOUND THEN RETURN NULL; END IF;
    RETURN a;
END;
$$;
REVOKE ALL ON FUNCTION private.appointment_by_token(TEXT) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------
-- B-08 · logo y portada: solo imágenes de la carpeta de la clínica en el bucket clinic-branding
-- ---------------------------------------------------------------------
-- Se comprueba al guardar un valor NUEVO (los valores antiguos no se tocan; la página pública,
-- además, solo muestra imágenes del almacenamiento del propio proyecto).
CREATE OR REPLACE FUNCTION private.guard_branding_urls()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_re TEXT := '^https://[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?(:[0-9]{1,5})?'
                 || '/storage/v1/object/public/clinic-branding/' || NEW.clinic_id::TEXT
                 || '/[A-Za-z0-9_-]{1,80}\.(png|jpg|jpeg|webp)$';
BEGIN
    IF NEW.logo_url IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.logo_url IS DISTINCT FROM OLD.logo_url)
       AND NEW.logo_url !~ v_re THEN
        RAISE EXCEPTION 'El logotipo debe ser una imagen subida desde BizFlow.' USING ERRCODE = 'BZ001';
    END IF;
    IF NEW.cover_url IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.cover_url IS DISTINCT FROM OLD.cover_url)
       AND NEW.cover_url !~ v_re THEN
        RAISE EXCEPTION 'La imagen de portada debe ser una imagen subida desde BizFlow.' USING ERRCODE = 'BZ001';
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.guard_branding_urls() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS clinic_settings_guard_branding ON public.clinic_settings;
CREATE TRIGGER clinic_settings_guard_branding
BEFORE INSERT OR UPDATE OF logo_url, cover_url ON public.clinic_settings
FOR EACH ROW EXECUTE FUNCTION private.guard_branding_urls();

-- ---------------------------------------------------------------------
-- B-11 · solo el administrador borra solicitudes (recepción puede verlas y cambiarlas)
-- ---------------------------------------------------------------------
DROP POLICY IF EXISTS requests_delete ON public.requests;
CREATE POLICY requests_delete ON public.requests
FOR DELETE TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin']));

-- ---------------------------------------------------------------------
-- B-06 · reserva online (copia de 14 con bloqueos ordenados)
-- ---------------------------------------------------------------------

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

    -- B-06: se bloquean TODOS los candidatos en orden de id antes de elegir. Todas las funciones que
    -- toman varios bloqueos de profesional lo hacen en este mismo orden, así que no pueden interbloquearse.
    FOR v_candidate IN
        SELECT p.id FROM public.professionals p
        WHERE p.clinic_id = c.id AND p.active
          AND (p_professional IS NULL OR p.id = p_professional)
          AND EXISTS (SELECT 1 FROM public.professional_services ps
                      WHERE ps.professional_id = p.id AND ps.service_id = sv.id)
        ORDER BY p.id
    LOOP
        PERFORM pg_advisory_xact_lock(hashtextextended(v_candidate::TEXT, 7));
    END LOOP;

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

-- ---------------------------------------------------------------------
-- B-10 · horarios (copia de 12 con el bloqueo por profesional)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.replace_working_hours(p_clinic UUID, p_professional UUID, p_hours JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_p UUID;
    h JSONB;
    v_wd INTEGER;
    v_s INTEGER;
    v_e INTEGER;
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin']);
    IF p_hours IS NULL OR jsonb_typeof(p_hours) <> 'array' OR jsonb_array_length(p_hours) > 70 THEN
        RAISE EXCEPTION 'El horario no es válido.' USING ERRCODE = 'BZ001';
    END IF;
    IF p_professional IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.professionals WHERE id = p_professional AND clinic_id = p_clinic) THEN
        RAISE EXCEPTION 'Profesional no válido.' USING ERRCODE = 'BZ001';
    END IF;

    FOR h IN SELECT * FROM jsonb_array_elements(p_hours) LOOP
        IF jsonb_typeof(h -> 'weekday') <> 'number' OR jsonb_typeof(h -> 'start_minute') <> 'number'
           OR jsonb_typeof(h -> 'end_minute') <> 'number' THEN
            RAISE EXCEPTION 'El horario no es válido.' USING ERRCODE = 'BZ001';
        END IF;
        v_wd := (h ->> 'weekday')::NUMERIC::INTEGER;
        v_s := (h ->> 'start_minute')::NUMERIC::INTEGER;
        v_e := (h ->> 'end_minute')::NUMERIC::INTEGER;
        IF v_wd NOT BETWEEN 1 AND 7 OR v_s < 0 OR v_e > 1440 OR v_e <= v_s OR v_s % 15 <> 0 OR v_e % 15 <> 0 THEN
            RAISE EXCEPTION 'Cada intervalo debe terminar después de empezar y usar tramos de 15 minutos.'
                USING ERRCODE = 'BZ001';
        END IF;
    END LOOP;

    -- B-10: mismo bloqueo por profesional que create_appointment / update / reasignar / reserva online:
    -- una cita no puede validarse contra el horario antiguo mientras se guarda el nuevo.
    -- Horario general: todos los profesionales de la clínica, en orden de id (sin interbloqueos).
    FOR v_p IN
        SELECT p.id FROM public.professionals p
        WHERE p.clinic_id = p_clinic AND (p_professional IS NULL OR p.id = p_professional)
        ORDER BY p.id
    LOOP
        PERFORM pg_advisory_xact_lock(hashtextextended(v_p::TEXT, 7));
    END LOOP;

    BEGIN
        IF p_professional IS NULL THEN
            DELETE FROM public.clinic_working_hours WHERE clinic_id = p_clinic;
            INSERT INTO public.clinic_working_hours (clinic_id, weekday, start_minute, end_minute)
            SELECT p_clinic, (x ->> 'weekday')::INTEGER, (x ->> 'start_minute')::INTEGER, (x ->> 'end_minute')::INTEGER
            FROM jsonb_array_elements(p_hours) x;
        ELSE
            DELETE FROM public.professional_working_hours WHERE professional_id = p_professional AND clinic_id = p_clinic;
            INSERT INTO public.professional_working_hours (clinic_id, professional_id, weekday, start_minute, end_minute)
            SELECT p_clinic, p_professional, (x ->> 'weekday')::INTEGER, (x ->> 'start_minute')::INTEGER, (x ->> 'end_minute')::INTEGER
            FROM jsonb_array_elements(p_hours) x;
        END IF;
    EXCEPTION
        WHEN exclusion_violation THEN
            RAISE EXCEPTION 'Los intervalos de un mismo día no pueden solaparse.' USING ERRCODE = 'BZ001';
    END;
END;
$$;

-- CREATE OR REPLACE conserva los permisos de 11/12/14; se reafirman por claridad.
REVOKE ALL ON FUNCTION public.public_create_booking(TEXT, UUID, UUID, TIMESTAMPTZ, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.public_create_booking(TEXT, UUID, UUID, TIMESTAMPTZ, TEXT, TEXT, TEXT, TEXT) TO service_role;
REVOKE ALL ON FUNCTION public.replace_working_hours(UUID, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.replace_working_hours(UUID, UUID, JSONB) TO authenticated;

COMMIT;
