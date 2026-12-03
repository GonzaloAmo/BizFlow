# Seguridad del correo y de la reserva online (auditoría: A-01, A-02, M-01, M-04)

Este documento explica qué cambia con `docs/sql/14-security-hardening.sql` y la nueva versión de la Edge Function `public-booking`, y **qué tienes que configurar tú** fuera del código. Nada de esto se ha ejecutado en tu Supabase, tu Cloudflare ni tu n8n: lo que está probado y cómo está en `docs/tests.md`.

> **Aviso antes de los pasos con secretos (apartados 3 y 4):** esos pasos los haces tú, en tu terminal o en los paneles de Supabase y Cloudflare. No me envíes las claves, ni a mí ni a ninguna otra IA, y no las guardes en el repositorio ni en `.env.local` del frontend (salvo la *site key* pública de Turnstile, que sí es pública).

## 1. Resumen de lo que cambia

| Hallazgo | Qué se ha hecho |
|---|---|
| A-01 Correo compartido | El envío de correos de **cada clínica está deshabilitado por defecto** (también las ya existentes). Solo lo habilita una operación de plataforma ejecutable únicamente por el propietario de la base de datos (`postgres`, SQL Editor). Ni el administrador de una clínica, ni la clave `service_role`, ni el rol de n8n pueden habilitarlo (lo impide un *trigger*, no solo los permisos). Límites por clínica (por hora y por día), por cita (10/día) y por destinatario (8/día, con alias de Gmail agrupados), aplicados **al encolar y al enviar**; cubren todos los tipos (confirmaciones, verificación…). Lo que se pasa del límite queda como `blocked`, sin contenido. **Recordatorios (desde la migración 15, M-02):** no se descartan al encolar (cada reprogramación sustituye al anterior, así que no se acumulan); los límites se les aplican **al enviar**: si la clínica ha llegado a su tope por hora o por día se aplazan, y si el destinatario ya recibió 8 correos en 24 h se bloquean. |
| A-02 Reservas públicas | Cloudflare Turnstile verificado **en el servidor** (Edge Function). Cada reserva online queda pendiente de que el **cliente la confirme con un enlace** que recibe por correo (doble *opt-in*); si no lo hace en 30 minutos (configurable 10–120 por la clínica) **caduca**: se cancela con `cancelled_by = 'system'`, libera el hueco y queda en el historial. Una reserva falsa genera **un único correo** (el de verificación) y nada para la clínica. El tope por clínica (40/hora) solo cuenta reservas activas. Límites por correo revisados (alias, 3/hora y 5/día) y una sola reserva sin verificar por persona y clínica. |
| M-01 IP falsificable | La función **ya no lee `x-forwarded-for` ni ninguna otra cabecera por defecto**. Solo usa la cabecera que configures en `TRUSTED_IP_HEADER` y únicamente si contiene una IP válida. Sin ella, aplica límites conservadores (por clínica, por token y globales) documentados en el apartado 5. |
| M-04 Validación de correo | Una sola regla estricta en SQL (`private.is_valid_email`), Edge Function, frontend y el nodo de n8n: rechaza comas, punto y coma, espacios, comillas, `<>`, paréntesis y saltos de línea. Se aplica en clientes, correo de avisos de la clínica, reservas públicas, solicitudes y en `queue_email`/`claim_email_outbox`. n8n vuelve a comprobarlo antes del nodo Gmail. |

Consecuencia importante: **la página `/reservas/<slug>` no aparece** mientras la clínica no tenga el correo habilitado (sin correo no se puede verificar al cliente). La interfaz lo explica en *Configuración → Reserva online* y *Citas y avisos*.

## 2. Supabase Auth: cerrar el registro abierto

Ocultar el botón «Crear cuenta» del frontend **no basta**: cualquiera puede llamar a la API de registro directamente. Aunque A-01 ya impide que una cuenta nueva envíe correos, conviene cerrar el registro si solo vas a usarlo tú:

1. Panel de Supabase → *Authentication* → *Sign In / Providers* (o *Settings*, según la versión del panel) → desactiva **«Allow new users to sign up»**.
2. Mantén activada la **confirmación de correo** para cualquier alta que crees.
3. Para dar acceso a alguien, créalo tú desde *Authentication → Users → Add user / Invite*.

Con el registro desactivado, la pantalla de acceso sigue mostrando «Crear cuenta», pero Supabase responde `signup_disabled` y la app muestra el error. **No se ha probado contra tu Supabase**: el nombre exacto de la opción puede variar con la versión del panel.

## 3. Habilitar el correo de una clínica (operación de plataforma)

Solo tú, como propietario del proyecto, en el **SQL Editor** de Supabase (rol `postgres`):

```sql
-- 1) Localiza la clínica
select c.id, c.name, c.slug, s.email_sending_enabled, s.email_max_per_hour, s.email_max_per_day
from public.clinics c join public.clinic_settings s on s.clinic_id = c.id;

-- 2) Habilita (o deshabilita) y fija límites: (id, habilitado, máx/hora, máx/día, nota)
select private.platform_set_clinic_email('<id-de-la-clinica>', true, 40, 200, 'Alta revisada');

-- Deshabilitar (lo pendiente en cola queda bloqueado):
select private.platform_set_clinic_email('<id-de-la-clinica>', false, null, null, 'Baja');

-- Historial de estas operaciones:
select * from private.platform_email_audit order by at desc;
```

- Límites permitidos: 1–1000 por hora, 1–10000 por día, y hora ≤ día. Por defecto 40/hora y 200/día.
- Revisar bloqueos: `select kind, status, last_error, count(*) from public.email_outbox where clinic_id = '<id>' group by 1,2,3;`

## 4. Cloudflare Turnstile

1. Panel de Cloudflare → *Turnstile* → *Add widget*: dominio(s) de tu aplicación, modo *Managed*. Obtendrás una **site key** (pública) y una **secret key** (secreta).
2. **Site key → frontend**: variable de build `VITE_TURNSTILE_SITE_KEY` (en local, en tu `.env.local`; en el hosting, en sus variables de entorno). Es pública por diseño. Sin ella, el botón «Solicitar cita» queda deshabilitado con un aviso.
3. **Secret key → solo Edge Function** (nunca en el frontend). En tu terminal, con la CLI autenticada:
   ```
   supabase secrets set TURNSTILE_SECRET_KEY=<tu-secret-key> TURNSTILE_ALLOWED_HOSTNAMES=tu-dominio.com
   ```
   Sin `TURNSTILE_SECRET_KEY` la acción «book» responde 503 (falla cerrado).
4. La función exige `action = "book"` (el widget la envía). Para un entorno de pruebas con las **claves de prueba** de Cloudflare (página oficial «Testing» de Turnstile), esas claves no devuelven `action` y su `hostname` es `example.com`: en ese entorno define `TURNSTILE_EXPECTED_ACTION=` (vacío) y no definas `TURNSTILE_ALLOWED_HOSTNAMES`. En producción, déjalas como se indica arriba.
5. Si algún día añades una CSP, permite `https://challenges.cloudflare.com` en `script-src` y `frame-src`.
6. Vuelve a desplegar: `supabase functions deploy public-booking` (la función importa `supabase/functions/_shared/email.ts`).

**No probado:** el widget real ni `siteverify` de Cloudflare (en las pruebas se usa un widget simulado y un verificador falso; el código del verificador real se prueba con respuestas simuladas de Cloudflare).

## 5. IP del cliente (`TRUSTED_IP_HEADER`) y límites

**Por defecto no se confía en ninguna cabecera.** No he encontrado documentación oficial de Supabase que garantice qué cabecera de IP recibe una Edge Function ni que el cliente no pueda falsificarla. La documentación de Cloudflare indica que `X-Forwarded-For` **conserva** lo que envía el cliente y añade entradas, y no afirma expresamente que `CF-Connecting-IP` se sobrescriba en todos los casos; por eso no se usa ninguna de las dos sin comprobarlo.

Límites aplicados (claves con sal `RATE_LIMIT_SALT`, obligatoria: sin ella la función responde 503):

| Acción | Con IP de confianza | Sin IP de confianza (por defecto) |
|---|---|---|
| clinic / availability | 60/min por IP | 300/min por clínica |
| book | 5 cada 10 min y 20/día por IP (antes del CAPTCHA) | 20 cada 10 min y 100/día **por clínica** (compartido), contados **después** de un CAPTCHA válido |
| book (siempre) | CAPTCHA + 3/hora y 5/día por persona (correo normalizado), contados **después** del CAPTCHA | igual |
| verify_info / cancel_info | 30/min por IP | 10/min por token |
| verify / cancel | 10 cada 10 min por IP | 5 cada 10 min por token |

Riesgos aceptados sin IP de confianza: (1) solo alguien que **resuelva CAPTCHAs** repetidamente puede agotar el cupo compartido de reservas de una clínica durante 10 minutos (sin CAPTCHA válido no se consume ningún cupo compartido, ni el de la clínica ni el de un correo); (2) las consultas de la página (clinic/availability) no pueden llevar CAPTCHA: una inundación de más de 300 peticiones por minuto contra una clínica deja su página de reservas sin responder mientras dure. Los enlaces de verificación y cancelación no tienen cupo global: inventar tokens no impide que un cliente real confirme o cancele.

**Cómo activar una cabecera de confianza (solo tras comprobarlo):** en un proyecto de pruebas, envía a la función peticiones con la cabecera candidata **falsificada** (por ejemplo `curl -H "cf-connecting-ip: 1.2.3.4" …`) desde tu equipo y comprueba, con una versión temporal de prueba que devuelva solo si el valor recibido coincide con el falsificado (sin registrar IPs reales), que la plataforma la sobrescribe. Si y solo si nunca llega el valor falsificado:
```
supabase secrets set TRUSTED_IP_HEADER=cf-connecting-ip
```
Valores de lista (con comas) o que no sean una IP se ignoran.

## 6. Caducidad automática de reservas no verificadas

El hueco se libera **exactamente al vencer el plazo** aunque no haya ninguna tarea programada: la disponibilidad y las reservas ignoran las reservas vencidas y las caducan al ocupar su hueco. Además, `claim_email_outbox` (n8n, cada minuto) caduca todas las vencidas. Para que el estado «Cancelada» aparezca puntual en la agenda aunque n8n esté parado, programa la tarea en Supabase (Integraciones → *Cron* / extensión `pg_cron`):

```sql
select cron.schedule('bizflow-caducar-reservas', '* * * * *', $$ select public.expire_unverified_bookings() $$);
-- ver ejecuciones:
select * from cron.job_run_details where jobid = (select jobid from cron.job where jobname = 'bizflow-caducar-reservas') order by start_time desc limit 10;
-- quitarla:
select cron.unschedule('bizflow-caducar-reservas');
```
La caducidad no envía correos ni notificaciones; la cita queda cancelada «por el sistema» con su historial. **Solo caduca la fase de verificación:** una reserva que el cliente ya ha confirmado no caduca nunca, y si la clínica cambia el estado de una reserva aún sin verificar (la confirma, la marca como realizada o la reabre) la asume ella y deja de tener plazo (si después el cliente pulsa su enlace, la confirmación se registra sin repetir avisos). **No probado** con `pg_cron` real (se ha probado la función que llama).

## 7. n8n

Vuelve a importar `n8n/BizFlow-Correos-de-Citas.json` (o pega `n8n/preparar-correo.js` en el nodo «Preparar correo»): añade la plantilla `client_verify` (botón «Confirmar mi reserva») y comprueba que el destinatario es **una sola dirección**; si no, lo deja vacío y el envío falla y queda registrado. La consulta del nodo «Reclamar correos» no cambia, pero la **URL pública** que pones en ella es ahora también la base de los enlaces `/verificar/<token>`: sin ella, los correos de verificación se cancelan.

Hosting: añade `/verificar/<token>` a las rutas que devuelven `index.html` (ya lo hace el *fallback* general de SPA).

## 8. Si vuelves a ejecutar scripts anteriores

El 14 reemplaza funciones creadas en 09–12 (`queue_email`, `appointments_notify`, `claim_email_outbox`, `slot_error`, `public_create_booking`…). Si en el futuro vuelves a ejecutar cualquiera de los scripts 07–13, **vuelve a ejecutar el 14 justo después**; si no, esas funciones volverían a su versión sin las protecciones.

## 9. Datos antiguos con correos no válidos

Las nuevas restricciones se crean `NOT VALID`: no fallan por datos existentes, pero sí al modificar esos registros. Para revisarlos:

```sql
select id, clinic_id, email from public.clients where email <> '' and not private.is_valid_email(email);
select clinic_id, notification_email from public.clinic_settings where notification_email <> '' and not private.is_valid_email(notification_email);
```
Corrige los datos y, cuando no quede ninguno: `alter table public.clients validate constraint clients_email_strict;` (y lo mismo con `clinic_settings_notification_email_strict`). La regla no admite direcciones con caracteres no ASCII (por ejemplo `josé@…`).
