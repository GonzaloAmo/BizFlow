-- =====================================================
-- BIZFLOW - Estadísticas, exportación de datos, solicitudes → clientes y logotipos
-- =====================================================
--
-- Requiere 07-11. Se puede ejecutar varias veces.

BEGIN;

-- -----------------------------------------------------
-- Solicitud → cliente (evita duplicar clientes al crear citas desde solicitudes)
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
    IF v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]{2,}$' OR char_length(v_email) > 254 THEN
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
-- Estadísticas de citas
-- -----------------------------------------------------
-- Todas las fechas se interpretan en la zona horaria de la clínica. El rango es [p_from, p_to] (ambos incluidos),
-- máximo 366 días. Ocupación = minutos reservados (citas no canceladas) / minutos disponibles
-- (horario laboral menos ausencias y cierres).

CREATE OR REPLACE FUNCTION public.appointment_stats(
    p_clinic UUID, p_from DATE, p_to DATE, p_professional UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_tz TEXT;
    v_start TIMESTAMPTZ;
    v_end TIMESTAMPTZ;
    v_result JSONB;
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin']);
    IF p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 365 THEN
        RAISE EXCEPTION 'El rango de fechas no es válido (máximo 366 días).' USING ERRCODE = 'BZ001';
    END IF;
    IF p_professional IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.professionals WHERE id = p_professional AND clinic_id = p_clinic) THEN
        RAISE EXCEPTION 'Profesional no válido.' USING ERRCODE = 'BZ001';
    END IF;

    v_tz := private.clinic_timezone(p_clinic);
    v_start := p_from::TIMESTAMP AT TIME ZONE v_tz;
    v_end := (p_to + 1)::TIMESTAMP AT TIME ZONE v_tz;

    WITH appts AS (
        SELECT a.*, (a.starts_at AT TIME ZONE v_tz) AS local_start
        FROM public.appointments a
        WHERE a.clinic_id = p_clinic
          AND a.starts_at >= v_start AND a.starts_at < v_end
          AND (p_professional IS NULL OR a.professional_id = p_professional)
    ),
    active AS (SELECT * FROM appts WHERE status <> 'cancelled'),
    -- Disponibilidad: cada día del rango x cada intervalo laboral, menos ausencias
    days AS (
        SELECT d::DATE AS day FROM generate_series(p_from, p_to, INTERVAL '1 day') d
    ),
    avail AS (
        SELECT p.id AS professional_id,
               tstzrange((dd.day + make_interval(mins => w.start_minute)) AT TIME ZONE v_tz,
                         (dd.day + make_interval(mins => w.end_minute)) AT TIME ZONE v_tz) AS r
        FROM public.professionals p
        JOIN public.professional_working_hours w ON w.professional_id = p.id
        JOIN days dd ON extract(isodow FROM dd.day)::INTEGER = w.weekday
        WHERE p.clinic_id = p_clinic AND (p_professional IS NULL OR p.id = p_professional)
    ),
    avail_net AS (
        SELECT av.professional_id,
               COALESCE(SUM(extract(epoch FROM upper(m) - lower(m)) / 60), 0) AS minutes
        FROM avail av
        CROSS JOIN LATERAL unnest(
            tstzmultirange(av.r) - COALESCE((
                SELECT range_agg(tstzrange(t.starts_at, t.ends_at))
                FROM public.time_off t
                WHERE t.clinic_id = p_clinic
                  AND (t.professional_id IS NULL OR t.professional_id = av.professional_id)
                  AND tstzrange(t.starts_at, t.ends_at) && av.r
            ), '{}'::TSTZMULTIRANGE)
        ) AS m
        GROUP BY av.professional_id
    ),
    booked AS (
        SELECT professional_id, SUM(duration_minutes) AS minutes FROM active GROUP BY professional_id
    )
    SELECT jsonb_build_object(
        'range', jsonb_build_object('from', p_from, 'to', p_to, 'timezone', v_tz),
        'totals', jsonb_build_object(
            'all', (SELECT COUNT(*) FROM appts),
            'pending', (SELECT COUNT(*) FROM appts WHERE status = 'pending'),
            'confirmed', (SELECT COUNT(*) FROM appts WHERE status = 'confirmed'),
            'completed', (SELECT COUNT(*) FROM appts WHERE status = 'completed'),
            'cancelled', (SELECT COUNT(*) FROM appts WHERE status = 'cancelled'),
            'no_show', (SELECT COUNT(*) FROM appts WHERE status = 'no_show'),
            'cancelled_by_client', (SELECT COUNT(*) FROM appts WHERE status = 'cancelled' AND cancelled_by = 'client'),
            'cancelled_by_clinic', (SELECT COUNT(*) FROM appts WHERE status = 'cancelled' AND cancelled_by = 'clinic')
        ),
        'by_day', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('day', x.day, 'total', x.total, 'active', x.active) ORDER BY x.day)
            FROM (SELECT local_start::DATE AS day, COUNT(*) AS total,
                         COUNT(*) FILTER (WHERE status <> 'cancelled') AS active
                  FROM appts GROUP BY 1) x), '[]'::JSONB),
        'by_week', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('week', x.wk, 'total', x.total, 'active', x.active) ORDER BY x.wk)
            FROM (SELECT date_trunc('week', local_start)::DATE AS wk, COUNT(*) AS total,
                         COUNT(*) FILTER (WHERE status <> 'cancelled') AS active
                  FROM appts GROUP BY 1) x), '[]'::JSONB),
        'by_month', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('month', to_char(x.mo, 'YYYY-MM'), 'total', x.total, 'active', x.active) ORDER BY x.mo)
            FROM (SELECT date_trunc('month', local_start)::DATE AS mo, COUNT(*) AS total,
                         COUNT(*) FILTER (WHERE status <> 'cancelled') AS active
                  FROM appts GROUP BY 1) x), '[]'::JSONB),
        'bookings_created_by_day', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('day', x.day, 'count', x.n) ORDER BY x.day)
            FROM (SELECT (a.created_at AT TIME ZONE v_tz)::DATE AS day, COUNT(*) AS n
                  FROM public.appointments a
                  WHERE a.clinic_id = p_clinic
                    AND a.created_at >= v_start AND a.created_at < v_end
                    AND (p_professional IS NULL OR a.professional_id = p_professional)
                  GROUP BY 1) x), '[]'::JSONB),
        'top_services', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('name', x.name, 'count', x.n) ORDER BY x.n DESC, x.name)
            FROM (SELECT service_name AS name, COUNT(*) AS n FROM active GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 8) x),
            '[]'::JSONB),
        'by_hour', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('hour', x.h, 'count', x.n) ORDER BY x.h)
            FROM (SELECT extract(hour FROM local_start)::INTEGER AS h, COUNT(*) AS n FROM active GROUP BY 1) x),
            '[]'::JSONB),
        'by_weekday', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('weekday', x.d, 'count', x.n) ORDER BY x.d)
            FROM (SELECT extract(isodow FROM local_start)::INTEGER AS d, COUNT(*) AS n FROM active GROUP BY 1) x),
            '[]'::JSONB),
        'occupancy', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'professional_id', p.id,
                'name', btrim(p.first_name || ' ' || p.last_name),
                'color', p.color,
                'booked_minutes', COALESCE(b.minutes, 0),
                'available_minutes', COALESCE(an.minutes, 0),
                'percent', CASE WHEN COALESCE(an.minutes, 0) > 0
                                THEN round(LEAST(COALESCE(b.minutes, 0) * 100.0 / an.minutes, 999), 1)
                                ELSE NULL END
            ) ORDER BY p.first_name, p.last_name)
            FROM public.professionals p
            LEFT JOIN booked b ON b.professional_id = p.id
            LEFT JOIN avail_net an ON an.professional_id = p.id
            WHERE p.clinic_id = p_clinic AND (p_professional IS NULL OR p.id = p_professional)
        ), '[]'::JSONB)
    ) INTO v_result;

    RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.appointment_stats(UUID, DATE, DATE, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.appointment_stats(UUID, DATE, DATE, UUID) TO authenticated;

-- -----------------------------------------------------
-- Exportación y eliminación de datos de la clínica
-- -----------------------------------------------------
-- La exportación es inmediata (solo administradores). La eliminación NO es automática: se registra
-- una solicitud para que el responsable de BizFlow la gestione, respetando las obligaciones legales de
-- conservación. Borrar una clínica elimina en cascada todos sus datos (ON DELETE CASCADE).

CREATE TABLE IF NOT EXISTS public.clinic_data_requests (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    clinic_id UUID NOT NULL REFERENCES public.clinics(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('export', 'erasure')),
    status TEXT NOT NULL DEFAULT 'requested' CHECK (status IN ('requested', 'in_progress', 'completed', 'rejected')),
    note TEXT CHECK (char_length(note) <= 500),
    requested_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    requested_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    resolved_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS clinic_data_requests_clinic_idx ON public.clinic_data_requests(clinic_id, requested_at DESC);

ALTER TABLE public.clinic_data_requests ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS clinic_data_requests_select ON public.clinic_data_requests;
CREATE POLICY clinic_data_requests_select ON public.clinic_data_requests
FOR SELECT TO authenticated
USING (private.has_role(clinic_id, ARRAY['admin']));

REVOKE ALL ON TABLE public.clinic_data_requests FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.clinic_data_requests TO authenticated;

CREATE OR REPLACE FUNCTION public.request_clinic_data_action(p_clinic UUID, p_kind TEXT, p_note TEXT DEFAULT NULL)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_id UUID;
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin']);
    IF p_kind NOT IN ('export', 'erasure') THEN
        RAISE EXCEPTION 'Tipo de solicitud no válido.' USING ERRCODE = 'BZ001';
    END IF;
    IF EXISTS (SELECT 1 FROM public.clinic_data_requests
               WHERE clinic_id = p_clinic AND kind = p_kind AND status IN ('requested', 'in_progress')) THEN
        RAISE EXCEPTION 'Ya hay una solicitud de este tipo en curso.' USING ERRCODE = 'BZ001';
    END IF;
    INSERT INTO public.clinic_data_requests (clinic_id, kind, note, requested_by)
    VALUES (p_clinic, p_kind, left(NULLIF(btrim(p_note), ''), 500), (SELECT auth.uid()))
    RETURNING id INTO v_id;
    RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.export_clinic_data(p_clinic UUID)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    PERFORM private.require_role(p_clinic, ARRAY['admin']);
    RETURN jsonb_build_object(
        'exported_at', NOW(),
        'clinic', (SELECT to_jsonb(c) FROM public.clinics c WHERE c.id = p_clinic),
        'settings', (SELECT to_jsonb(s) FROM public.clinic_settings s WHERE s.clinic_id = p_clinic),
        'members', COALESCE((SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'role', m.role, 'active', m.active, 'created_at', m.created_at))
                             FROM public.clinic_members m WHERE m.clinic_id = p_clinic), '[]'::JSONB),
        'professionals', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.professionals x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'services', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.services x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'professional_services', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.professional_services x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'professional_working_hours', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.professional_working_hours x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'clinic_working_hours', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.clinic_working_hours x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'time_off', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.time_off x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'clients', COALESCE((SELECT jsonb_agg(to_jsonb(x) - 'phone_digits') FROM public.clients x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'appointments', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.appointments x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'appointment_history', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.appointment_history x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'requests', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.requests x WHERE x.clinic_id = p_clinic), '[]'::JSONB),
        'request_analyses', COALESCE((SELECT jsonb_agg(to_jsonb(a)) FROM public.request_analyses a
                                      JOIN public.requests r ON r.id = a.request_id WHERE r.clinic_id = p_clinic), '[]'::JSONB),
        'notifications', COALESCE((SELECT jsonb_agg(to_jsonb(x)) FROM public.notifications x WHERE x.clinic_id = p_clinic), '[]'::JSONB)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.request_clinic_data_action(UUID, TEXT, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.export_clinic_data(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_clinic_data_action(UUID, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.export_clinic_data(UUID) TO authenticated;

-- -----------------------------------------------------
-- Guardar un horario semanal completo de forma atómica
-- -----------------------------------------------------
-- p_hours: [{"weekday":1,"start_minute":540,"end_minute":840}, ...]. Con p_professional NULL se guarda el
-- horario general de la clínica. Sustituye todo el horario anterior en una sola transacción.

CREATE OR REPLACE FUNCTION public.replace_working_hours(p_clinic UUID, p_professional UUID, p_hours JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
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

REVOKE ALL ON FUNCTION public.replace_working_hours(UUID, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.replace_working_hours(UUID, UUID, JSONB) TO authenticated;

-- -----------------------------------------------------
-- Logotipo e imagen de portada (Supabase Storage)
-- -----------------------------------------------------
-- Bucket público de solo lectura (las imágenes se muestran en la página pública). Solo el administrador
-- de la clínica puede subir, reemplazar o borrar archivos de SU carpeta: <clinic_id>/<archivo>.
-- Solo PNG, JPG o WebP de hasta 2 MB (no se admite SVG por seguridad).

DO $$
BEGIN
    IF to_regclass('storage.buckets') IS NULL OR to_regclass('storage.objects') IS NULL THEN
        RAISE NOTICE 'Storage no está disponible en esta base de datos: se omite la configuración del bucket.';
        RETURN;
    END IF;

    -- B-09: se crea público; si ya existía, NO se cambia su visibilidad (un bucket privado previo
    -- con este nombre no se vuelve público); solo se ajustan el tamaño y los tipos permitidos.
    INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    VALUES ('clinic-branding', 'clinic-branding', TRUE, 2097152, ARRAY['image/png', 'image/jpeg', 'image/webp'])
    ON CONFLICT (id) DO UPDATE
    SET file_size_limit = 2097152, allowed_mime_types = ARRAY['image/png', 'image/jpeg', 'image/webp'];
    IF NOT (SELECT b.public FROM storage.buckets b WHERE b.id = 'clinic-branding') THEN
        RAISE NOTICE 'El bucket clinic-branding ya existía y es PRIVADO: no se ha cambiado. Las imágenes de la página pública no se verán hasta que lo revises.';
    END IF;

    DROP POLICY IF EXISTS clinic_branding_select ON storage.objects;
    DROP POLICY IF EXISTS clinic_branding_insert ON storage.objects;
    DROP POLICY IF EXISTS clinic_branding_update ON storage.objects;
    DROP POLICY IF EXISTS clinic_branding_delete ON storage.objects;

    CREATE POLICY clinic_branding_select ON storage.objects FOR SELECT TO authenticated
    USING (bucket_id = 'clinic-branding'
           AND (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
           AND private.has_role(((storage.foldername(name))[1])::UUID, ARRAY['admin']));

    CREATE POLICY clinic_branding_insert ON storage.objects FOR INSERT TO authenticated
    WITH CHECK (bucket_id = 'clinic-branding'
           AND (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
           AND private.has_role(((storage.foldername(name))[1])::UUID, ARRAY['admin']));

    CREATE POLICY clinic_branding_update ON storage.objects FOR UPDATE TO authenticated
    USING (bucket_id = 'clinic-branding'
           AND (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
           AND private.has_role(((storage.foldername(name))[1])::UUID, ARRAY['admin']))
    WITH CHECK (bucket_id = 'clinic-branding'
           AND (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
           AND private.has_role(((storage.foldername(name))[1])::UUID, ARRAY['admin']));

    CREATE POLICY clinic_branding_delete ON storage.objects FOR DELETE TO authenticated
    USING (bucket_id = 'clinic-branding'
           AND (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
           AND private.has_role(((storage.foldername(name))[1])::UUID, ARRAY['admin']));
END;
$$;

COMMIT;
