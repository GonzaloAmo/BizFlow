# MigraciÃ³n, configuraciÃ³n y despliegue

> **Importante:** todo lo de este documento lo ejecutas tÃº en tu propio Supabase / n8n / hosting. Nada se ha ejecutado sobre tu proyecto real, y no necesitas darme claves ni credenciales. Haz una **copia de seguridad** (Supabase â†’ Database â†’ Backups, o `pg_dump`) antes de ejecutar los SQL en producciÃ³n. Los scripts no borran datos existentes, pero conviene probarlos primero en un proyecto de pruebas.

## 1. Orden de ejecuciÃ³n de los SQL (SQL Editor de Supabase)

Si ya tenÃ­as la aplicaciÃ³n anterior, los scripts 01â€“06 ya estÃ¡n ejecutados. Ejecuta **solo los nuevos, en este orden** (cada uno en una ejecuciÃ³n distinta, comprobando que termina sin error antes de seguir):

| Orden | Archivo | QuÃ© hace |
|---|---|---|
| 1 | `docs/sql/07-multitenant-core.sql` | ClÃ­nicas, miembros, ajustes, funciones de rol, `create_clinic`. AÃ±ade `clinic_id`/`client_id` a `requests` y **migra tus solicitudes existentes**: crea una clÃ­nica llamada Â«Mi clÃ­nicaÂ» (con una direcciÃ³n provisional `clinica-<id>`) por cada usuario con solicitudes y las asigna a ella. Reemplaza las polÃ­ticas RLS de `requests` |
| 2 | `docs/sql/08-catalog-and-schedules.sql` | Profesionales, servicios, horarios, ausencias |
| 3 | `docs/sql/09-clients-and-appointments.sql` | Clientes, citas, historial, disponibilidad, restricciÃ³n anti-solape |
| 4 | `docs/sql/10-notifications-and-emails.sql` | Notificaciones internas, cola de correos, tokens de cancelaciÃ³n, recordatorios |
| 5 | `docs/sql/11-public-booking.sql` | Funciones de la reserva pÃºblica y lÃ­mites |
| 6 | `docs/sql/12-stats-export-storage.sql` | EstadÃ­sticas, exportaciÃ³n, solicitud de borrado, `replace_working_hours`, bucket `clinic-branding` y sus polÃ­ticas de Storage |
| 7 | `docs/sql/13-n8n-role.sql` | Rol `bizflow_n8n` sin contraseÃ±a ni login |
| 8 (a mano) | `ALTER ROLE bizflow_n8n WITH LOGIN PASSWORD '<contraseÃ±a-larga-y-aleatoria>';` | Solo si vas a usar el workflow de correos de citas |
| 9 | `docs/sql/14-security-hardening.sql` | Endurecimiento de la auditorÃ­a (A-01, A-02, M-04): correo deshabilitado por defecto y lÃ­mites, verificaciÃ³n y caducidad de reservas online, validaciÃ³n estricta de correo. **Deja todas las clÃ­nicas sin envÃ­o de correos** hasta el paso 10 |
| 10 (a mano) | `select private.platform_set_clinic_email('<id-clinica>', true, 40, 200, 'nota');` | Habilita el correo de tu clÃ­nica. Ver `docs/seguridad-correo-y-reservas.md` |
| 11 (opcional) | `select cron.schedule('bizflow-caducar-reservas', '* * * * *', $$ select public.expire_unverified_bookings() $$);` | Caducidad puntual de reservas no verificadas (ver el mismo documento) |
| 12 | `docs/sql/15-retention-and-appointments.sql` | Segundo bloque de la auditorÃ­a: recordatorios con revisiÃ³n (M-02), citas existentes gestionables aunque se retire el servicio o el vÃ­nculo (M-03), anonimizaciÃ³n, eliminaciÃ³n, conservaciÃ³n y plazos tÃ©cnicos de retenciÃ³n (M-06). No borra ni anonimiza nada al aplicarse |
| 13 (opcional) | `select cron.schedule('bizflow-retencion', '17 3 * * *', $$ select private.run_retention() $$);` | Limpieza tÃ©cnica diaria segÃºn los plazos de *ConfiguraciÃ³n â†’ Datos* (ver `docs/privacidad-y-retencion.md`). Sin ella no se borra nada |
| 14 | `docs/sql/16-n8n-and-ai-hardening.sql` | Tercer bloque (M-07, M-08): n8n con mÃ­nimo privilegio (trabajadores registrados, alcance por clÃ­nica, interruptor, rotaciÃ³n), URL de los enlaces fijada por la plataforma, avisos de nueva solicitud por la cola, `service_role` sin acceso a la cola; cuota de IA por clÃ­nica e interruptor de IA |
| 15 (a mano) | `select private.platform_set_public_base_url('https://tu-dominio');` | **Obligatorio** para que los correos lleven enlaces de cancelaciÃ³n/verificaciÃ³n. DespuÃ©s, en n8n, la consulta Â«Reclamar correosÂ» debe pasar `NULL` (o reimporta el workflow). Desactiva el workflow Â«Nueva solicitudÂ». Despliega de nuevo `analyze-request`. Ver `docs/n8n-acceso-y-credenciales.md` y `docs/ia-y-privacidad.md` |
| 16 | `docs/sql/17-low-findings.sql` | Hallazgos bajos (B-01, B-06, B-08, B-10, B-11): el enlace de cancelaciÃ³n caduca al empezar la cita, bloqueos ordenados en la reserva online, logo/portada solo desde el bucket propio, horarios serializados con las citas, borrado de solicitudes solo por el administrador. Ver `docs/REVISION_HALLAZGOS_BAJOS.md` |
| 17 | `docs/sql/18-revoke-unneeded-request-privileges.sql` | Retira los privilegios que los permisos por defecto de Supabase dejaron porque 01 y 05 no los revocaban: en `requests` y `request_analyses`, **todo** para `anon` y `TRUNCATE`, `TRIGGER`, `REFERENCES` (y `MAINTAIN` en PostgreSQL 17) para `authenticated`; y `USAGE/SELECT/UPDATE` de `anon` y `authenticated` en las seis secuencias de identidad de `public`. Conserva `SELECT, INSERT, UPDATE, DELETE` de `authenticated`; no toca RLS ni `service_role`. Idempotente (PostgreSQL 15â€“17); tambiÃ©n sobre la correcciÃ³n manual ya hecha en TEST |

Precauciones:

- El script 07 convierte tu usuario actual en administrador de una clÃ­nica creada automÃ¡ticamente con el nombre Â«Mi clÃ­nicaÂ»; podrÃ¡s cambiar nombre y direcciÃ³n de reservas en *ConfiguraciÃ³n â†’ General*. Si aÃºn no tienes solicitudes, la clÃ­nica se crea desde la pantalla de bienvenida de la aplicaciÃ³n.
- DespuÃ©s de 07, la aplicaciÃ³n antigua **sigue funcionando de forma transitoria** para usuarios con una sola clÃ­nica: las polÃ­ticas de `requests` filtran por clÃ­nica y el *trigger* `requests_default_clinic` asigna la clÃ­nica a las solicitudes que crea sin `clinic_id` (comprobado en `tests/sql/t_block4.sql`). Con varias clÃ­nicas, o para usar citas, clientes, IA por clÃ­nica, etc., hace falta el frontend nuevo: despliÃ©galo justo despuÃ©s de ejecutar los SQL.
- Los scripts estÃ¡n escritos para poder repetirse, pero no los ejecutes fuera de orden. Si vuelves a ejecutar alguno de 07â€“17, ejecuta despuÃ©s **otra vez los posteriores hasta 18, en orden** (14â€“17 reemplazan funciones definidas antes; en particular, 16 redefine `claim_email_outbox` y `mark_email_outbox`, y 17 redefine `public_create_booking`, `replace_working_hours`, `appointment_by_token` y la polÃ­tica de borrado de `requests`).
- **Permisos por defecto de Supabase (migraciÃ³n 18).** En Supabase, toda tabla que crea `postgres` en `public` recibe `ALL` para `anon`, `authenticated` y `service_role` (`ALTER DEFAULT PRIVILEGES â€¦ GRANT ALL ON TABLES`). Por eso **cada tabla nueva** de una migraciÃ³n debe ir seguida de `REVOKE ALL ON TABLE â€¦ FROM PUBLIC, anon, authenticated;` y de los `GRANT` concretos que necesite (como hacen 07â€“17). Las pruebas locales (`tests/sql/pre.sql`) simulan esos privilegios por defecto y `tests/sql/t_grants.sh` falla si `anon` recupera algÃºn privilegio en una tabla de `public` o si alguna concede `TRUNCATE`, `TRIGGER`, `REFERENCES` o `MAINTAIN` a `authenticated`. Las tablas con columnas de identidad no necesitan dar permisos sobre su secuencia a nadie. ComprobaciÃ³n en tu proyecto (usa `has_table_privilege`: `information_schema` **no muestra `MAINTAIN`** de PostgreSQL 17 ni lo heredado de `PUBLIC`):
  ```sql
  select c.relname, r.rol, p.priv
  from pg_class c
  cross join unnest(array['anon','authenticated']) r(rol)
  cross join unnest(array['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER']
                    || case when current_setting('server_version_num')::int >= 170000 then array['MAINTAIN'] else '{}'::text[] end) p(priv)
  where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and has_table_privilege(r.rol, c.oid, p.priv)
  order by 1, 2, 3;
  ```
  Tras la 18, `anon` no debe aparecer y `authenticated` solo con los permisos que conceden 03, 05 y 07â€“17.
- El script 12 crea un bucket de Storage. Si tu proyecto no permite ejecutarlo desde el SQL Editor, crÃ©alo en Storage con el nombre `clinic-branding` (pÃºblico, 2 MB, PNG/JPG/WebP) y vuelve a ejecutar solo la parte de polÃ­ticas.

## 2. Variables y secretos

**Frontend** (variables de build): `VITE_SUPABASE_URL`, `VITE_SUPABASE_PUBLISHABLE_KEY` (clave *publishable/anon*) y `VITE_TURNSTILE_SITE_KEY` (site key **pÃºblica** de Turnstile). **Nunca** pongas `service_role` ni una clave `secret` en el frontend. En local van en `.env.local` (no se sube a Git ni estÃ¡ en el ZIP).

**Edge Functions** (se definen con la CLI o el panel de Supabase, nunca en el cÃ³digo):

| Secreto | FunciÃ³n | Para quÃ© |
|---|---|---|
| `GEMINI_API_KEY` | analyze-request | Ya existente |
| `RATE_LIMIT_SALT` | public-booking | **Obligatoria** (sin ella la funciÃ³n responde 503). Cadena aleatoria larga para hashear IP/correo/token en los lÃ­mites. GenÃ©rala tÃº: `openssl rand -hex 32` |
| `TURNSTILE_SECRET_KEY` | public-booking | **Obligatoria** para reservar (secret key de Cloudflare Turnstile). La *site key* pÃºblica va al frontend como `VITE_TURNSTILE_SITE_KEY` |
| `TURNSTILE_ALLOWED_HOSTNAMES`, `TURNSTILE_EXPECTED_ACTION` | public-booking | Opcionales. Ver `docs/seguridad-correo-y-reservas.md` |
| `TRUSTED_IP_HEADER` | public-booking | Opcional y vacÃ­a por defecto. Solo tras comprobar que la plataforma no deja falsificar esa cabecera |
| `ALLOWED_ORIGINS` | public-booking | Opcional. Dominios permitidos separados por comas (p. ej. `https://app.tudominio.com`). Recomendado en producciÃ³n |
| `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` | public-booking | Los inyecta Supabase automÃ¡ticamente en la funciÃ³n; no los copies a ningÃºn sitio |

Ejemplo (en tu terminal, con la CLI ya autenticada):
```
supabase secrets set RATE_LIMIT_SALT=<valor-aleatorio> TURNSTILE_SECRET_KEY=<secret-de-turnstile> ALLOWED_ORIGINS=https://tu-dominio
```

## 3. Despliegue de las funciones

```
supabase functions deploy public-booking
supabase functions deploy analyze-request
```
`supabase/config.jsonc` ya declara `public-booking` con `verify_jwt = false` (es pÃºblica a propÃ³sito; valida y limita todo en su cÃ³digo). `analyze-request` cambiÃ³: ahora autoriza por clÃ­nica a travÃ©s de RLS en lugar de `user_id`, por lo que **debe volver a desplegarse**.

## 4. Hosting (SPA)

La aplicaciÃ³n usa rutas con `#/` para el panel, pero las pÃ¡ginas pÃºblicas usan rutas reales: `/reservas/<slug>`, `/verificar/<token>` y `/cancelar/<token>`. El hosting debe devolver `index.html` para cualquier ruta (SPA fallback).

- Netlify: archivo `public/_redirects` con `/* /index.html 200`
- Vercel: `vercel.json` con `{"rewrites":[{"source":"/(.*)","destination":"/index.html"}]}`
- Cloudflare Pages: lo hace por defecto si no hay `404.html`.
- Nginx: `try_files $uri /index.html;`

**Cabeceras de seguridad (B-12).** `index.html` fija `<meta name="referrer" content="strict-origin-when-cross-origin">`: la ruta con el token (`/cancelar/â€¦`, `/verificar/â€¦`) nunca se envÃ­a como *Referer* a otros dominios (solo el origen; no se usa `no-referrer` para no arriesgar el widget de Turnstile, cuya documentaciÃ³n no aclara si lo necesita). `public/_headers` (Netlify y Cloudflare Pages lo leen; se copia a `dist/`) aÃ±ade `Referrer-Policy`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY` y `Permissions-Policy`. En Vercel o Nginx configura esas mismas cabeceras en `vercel.json`/`add_header`. Una *Content-Security-Policy* estricta es recomendable pero **no se incluye**: debe permitir tu URL de Supabase (`connect-src`, `img-src`) y `https://challenges.cloudflare.com` (`script-src`, `frame-src`) y hay que probarla en tu dominio antes de activarla (por ejemplo primero como `Content-Security-Policy-Report-Only`).

## 5. n8n

Ver `docs/n8n-citas.md`.

## 6. Primera puesta en marcha (comprobaciÃ³n manual recomendada)

1. Entra con tu usuario â†’ crea/revisa la clÃ­nica.
2. *Servicios*: crea uno. *Profesionales*: crea uno, asÃ­gnale el servicio y horario semanal.
3. *ConfiguraciÃ³n â†’ Reserva online*: activa la reserva, abre `/reservas/<tu-slug>` en una ventana privada y reserva con un correo tuyo.
4. Comprueba que la cita aparece como pendiente en *Citas* y que suena la campana.
5. ConfÃ­rmala; con n8n activo, comprueba el correo recibido y el enlace de cancelaciÃ³n.

## 7. Borrado de una clÃ­nica (manual, no probado)

El borrado no es automÃ¡tico y **este procedimiento no se ha probado**: pruÃ©balo primero en un proyecto de pruebas. Primero exporta los datos (*ConfiguraciÃ³n â†’ Datos*). DespuÃ©s, como `postgres` en el SQL Editor y solo tras verificar el id de la clÃ­nica:
```
BEGIN;
DELETE FROM public.appointments WHERE clinic_id = '<id-de-la-clinica>';
DELETE FROM public.clinics WHERE id = '<id-de-la-clinica>';
-- revisa que no hay errores y confirma con COMMIT; (o ROLLBACK;)
```
Borrar las citas antes **no es imprescindible**: `DELETE FROM clinics` con citas funciona porque todo cuelga de la clÃ­nica en cascada (comprobado en `tests/sql/t_block4.sql`, B-12b); se mantiene como paso explÃ­cito para revisar el nÃºmero de filas antes del `COMMIT`. El resto de tablas de la clÃ­nica (clientes, profesionales, servicios, **solicitudes**, notificaciones, etc.) tienen borrado en cascada: si quieres conservar las solicitudes, expÃ³rtalas antes. Elimina ademÃ¡s los archivos de la carpeta `<id-de-la-clinica>/` del bucket `clinic-branding`. Es irreversible: haz backup.
