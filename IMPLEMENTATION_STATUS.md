# Estado de la implementación: calendario y gestión de clínicas

Última actualización: 3 de diciembre de 2026 (auditoría técnica; bloque 1 A-01, A-02, M-01, M-04; bloque 2 M-02, M-03, M-05, M-06; bloque 3 M-07, M-08; revisión de hallazgos bajos B-01…B-12).

Leyenda: **Hecho y probado local** = implementado y verificado en el entorno local simulado descrito en `docs/tests.md`. **Requiere tu configuración** = el código está, pero depende de tu Supabase / n8n / hosting y **no se ha probado allí**. Compilar no se considera «probado».

## Resumen honesto

- Todo el alcance pedido está implementado en código, SQL, Edge Function y workflow de n8n (salvo lo marcado como «no incluido»).
- Verificación realizada (última ejecución, tras la migración 18, con los privilegios por defecto de Supabase simulados en todas las pruebas): `npm run build` sin errores; **506 comprobaciones SQL** (t_core 110, t_notify 49, t_public 93, t_hours 11, t_storage 8, t_security 74, t_block2 77, t_block3 61, t_block4 23) + `t_grants.sh` (46, migración 18; 47 en PostgreSQL 17), `t_concurrency.sh`, `t_m07_login.sh`, `t_block4_conc.sh`, `t_block4_bucket.sh`, `t_migrate.sh`, `t_migrate15.sh`, `t_migrate16.sh` y `t_migrate17.sh` correctos; **134 pruebas unitarias** y **257 comprobaciones E2E** en Chromium (t1 13, t2 23, t3 30, t4 37, t5 85, t6 6, t7 27, t8 21, t9 15). Sin secretos en el árbol (solo el secreto JWT ficticio de las pruebas, documentado). Todo en local; nada probado contra Supabase, Gmail, n8n, Cloudflare ni Gemini reales.
- **No se ha probado** contra tu Supabase real, Gemini real, n8n real, Gmail, subida real a Storage, ni en Deno. Ver `docs/tests.md`.
- No se afirma cumplimiento completo del RGPD.

## Fases

| Fase | Estado |
|---|---|
| 1. Multi-clínica y roles (BD, RLS, onboarding, migración de solicitudes existentes) | Hecho y probado local |
| 2. Profesionales, servicios, horarios, descansos, ausencias y festivos | Hecho y probado local |
| 3. Calendario de citas (semana/día/mes, filtros, rejilla 15 min, margen 0/5/10/15, 5 estados, editar/cancelar/reasignar, historial, anti-solape en BD) | Hecho y probado local |
| 4. Clientes e historial | Hecho y probado local |
| 5. Integración con solicitudes («Crear cita» desde una solicitud) | Hecho y probado local |
| 6. Notificaciones internas | Hecho y probado local |
| 7. Correos y recordatorios 24 h (cola en BD + workflow n8n) | Cola, reglas y código de plantillas: probado local. **Envío real: requiere tu configuración** (n8n, Gmail, rol `bizflow_n8n`, URL pública) |
| 8. Reserva pública `/reservas/<slug>` con marca, límites y anti-abuso | Hecho y probado local (manejador en Node, no en Deno). Despliegue de la función: requiere tu configuración |
| 9. Cancelación por el cliente con enlace seguro (hash del token, plazo 24 h configurable) | Hecho y probado local |
| 10. Configuración (general, horario, citas y avisos, reserva online, festivos, datos) | Hecho y probado local (subida de logo/portada a Storage real: no probada) |
| 11. Estadísticas | Hecho y probado local (contra la BD de pruebas) |
| 12. Navegación (Dashboard, Solicitudes, Citas, Clientes, Profesionales, Servicios, Estadísticas, Configuración) | Hecho y probado local |
| 13. Documentación y pruebas | Hecho |

## No incluido (fuera de alcance, tal como se pidió)

Pagos/Stripe/depósitos, WhatsApp, mensajería avanzada, importación CSV/Excel, widget embebible, dominios personalizados, documentos médicos, login individual de profesionales y recepción (los roles existen en BD, pero la interfaz solo se usa con administrador).

## Archivos

**SQL nuevos (ejecutar en orden tras 01–06):** `docs/sql/07-multitenant-core.sql`, `08-catalog-and-schedules.sql`, `09-clients-and-appointments.sql`, `10-notifications-and-emails.sql`, `11-public-booking.sql`, `12-stats-export-storage.sql`, `13-n8n-role.sql`, `14-security-hardening.sql` (auditoría A-01/A-02/M-04), `15-retention-and-appointments.sql` (auditoría M-02/M-03/M-06), `16-n8n-and-ai-hardening.sql` (auditoría M-07/M-08), `17-low-findings.sql` (hallazgos bajos), `18-revoke-unneeded-request-privileges.sql` (permisos sobrantes en `requests`/`request_analyses` detectados en Supabase TEST).

**Corrección del primer bloque de la auditoría:** nuevos `docs/sql/14-security-hardening.sql`, `supabase/functions/_shared/email.ts`, `src/lib/email.ts`, `src/lib/turnstile.ts`, `src/views/PublicVerifyView.vue`, `docs/seguridad-correo-y-reservas.md`, `tests/sql/t_security.sql`, `tests/unit/*`; modificados `supabase/functions/public-booking/index.ts`, `src/App.vue`, `src/env.d.ts`, `src/style.css`, `src/types/clinic.ts`, `src/services/publicBooking.ts`, `src/views/PublicBookingView.vue`, `src/views/SettingsView.vue`, `src/views/ClientsView.vue`, `src/views/ProfessionalsView.vue`, `src/components/ClientPicker.vue`, `src/components/NewRequestModal.vue`, `src/components/AppointmentDetailModal.vue`, `n8n/preparar-correo.js`, `n8n/BizFlow-Correos-de-Citas.json`, `tests/sql/run_all.sh`, `tests/sql/t_notify.sql`, `tests/sql/t_public.sql`, `tests/e2e/server.mjs`, `tests/e2e/t2.py`, `tests/e2e/t5.py` y la documentación.

**Corrección del segundo bloque de la auditoría:** nuevos `docs/sql/15-retention-and-appointments.sql`, `src/lib/pagination.ts`, `docs/privacidad-y-retencion.md`, `tests/sql/t_block2.sql`, `tests/sql/t_concurrency.sh`, `tests/sql/t_conc_setup.sql`, `tests/sql/t_migrate15.sh`, `tests/sql/t_migrate15_seed.sql`, `tests/unit/pagination.test.mjs`, `tests/e2e/t7.py`; modificados `src/composables/useAppointments.ts`, `src/composables/useClients.ts`, `src/views/AppointmentsView.vue`, `src/views/ClientsView.vue`, `src/views/SettingsView.vue`, `src/components/AppointmentFormModal.vue`, `src/components/AppointmentDetailModal.vue`, `src/types/clinic.ts`, `src/style.css`, `tests/sql/run_all.sh`, `tests/sql/t_security.sql`, `tests/unit/run.sh` y la documentación.

**Corrección del tercer bloque de la auditoría:** nuevos `docs/sql/16-n8n-and-ai-hardening.sql`, `supabase/functions/_shared/ai_privacy.ts`, `docs/n8n-acceso-y-credenciales.md`, `docs/ia-y-privacidad.md`, `tests/sql/t_block3.sql`, `tests/sql/t_m07_login.sh`, `tests/sql/t_migrate16.sh`, `tests/unit/analyze_request.test.mjs`, `tests/e2e/t8.py`; modificados `supabase/functions/analyze-request/index.ts`, `n8n/preparar-correo.js`, `n8n/BizFlow-Correos-de-Citas.json`, `src/views/SettingsView.vue`, `src/views/Dashboard.vue`, `src/components/RequestsTable.vue`, `src/types/clinic.ts`, `tests/sql/run_all.sh`, `tests/sql/t_helpers.sql`, `tests/sql/t_notify.sql`, `tests/sql/t_security.sql`, `tests/sql/t_block2.sql`, `tests/sql/t_concurrency.sh`, `tests/unit/run.sh`, `tests/unit/email.test.mjs`, `tests/unit/n8n_correo.test.mjs`, `tests/e2e/server.mjs`, `tests/e2e/reset.sh` y la documentación.

**Permisos sobrantes en `requests`/`request_analyses` (detectado en Supabase TEST, 3 dic 2026):** `anon` y `authenticated` tenían `TRUNCATE`, `TRIGGER` y `REFERENCES`. Causa: los privilegios por defecto de Supabase (`GRANT ALL ON TABLES` para las tablas que crea `postgres` en `public`) y que 01 y 05 crean esas tablas sin `REVOKE ALL` (03 y 05 solo añaden `SELECT, INSERT, UPDATE, DELETE`); el resto de tablas (07–17) sí revocan. Corregido en `docs/sql/18-revoke-unneeded-request-privileges.sql` (idempotente en PostgreSQL 15–17; no toca RLS, `service_role` ni los permisos que usa la app). Tras la revisión final, la 18 retira además todo lo de `anon` en esas dos tablas, `MAINTAIN` de PostgreSQL 17 (que `information_schema` no muestra) y los permisos de `anon`/`authenticated` en seis secuencias de identidad que nadie usa; su comprobación final usa `has_table_privilege`/`has_sequence_privilege` y `has_any_column_privilege` (también `REFERENCES` de columna de `authenticated`, añadido en la revisión técnica final). Casos límite en `tests/sql/t_grants_casos.sh`. Las pruebas locales ahora **simulan los privilegios por defecto de Supabase** (`tests/sql/pre.sql`), con `tests/sql/t_grants.sh` (reproducción, idempotencia, datos existentes, RLS sin cambios y operaciones de solicitudes y análisis con dos clínicas). Con la 18 definitiva, las comprobaciones originales de «permiso denegado» para `anon` en `requests` (`t_core.sql`, E2E `t5.py`) vuelven a cumplirse también con los privilegios de Supabase simulados. Probado en PostgreSQL 15, 16 y 17.

**Revisión de hallazgos bajos:** nuevos `docs/sql/17-low-findings.sql`, `supabase/functions/_shared/input.ts`, `src/lib/branding.ts`, `public/_headers`, `docs/REVISION_HALLAZGOS_BAJOS.md`, `tests/sql/t_block4.sql`, `tests/sql/t_block4_conc.sh`, `tests/sql/t_block4_bucket.sh`, `tests/sql/t_migrate17.sh`, `tests/unit/branding.test.mjs`, `tests/e2e/t9.py`; modificados `docs/sql/12-stats-export-storage.sql` (B-09), `supabase/functions/public-booking/index.ts`, `src/views/PublicBookingView.vue`, `index.html`, `tests/sql/run_all.sh`, `tests/sql/t_migrate15.sh`, `tests/sql/t_migrate16.sh`, `tests/unit/run.sh`, `tests/unit/public_booking.test.mjs` y la documentación.

**Frontend nuevo:** `src/views/` AppLayout, OnboardingView, AppointmentsView, ClientsView, ProfessionalsView, ServicesView, StatsView, SettingsView, PublicBookingView, PublicCancelView · `src/components/` NotificationsPanel, ConfirmModal, ClientPicker, AppointmentFormModal, AppointmentDetailModal, WorkingHoursEditor, TimeOffManager · `src/composables/` useClinic, useCatalog, useAppointments, useClients, useNotifications, useToast, useRoute · `src/lib/` dates, errors, intervals · `src/types/clinic.ts` · `src/services/publicBooking.ts`.

**Frontend modificado (existente):** `src/App.vue`, `src/style.css`, `src/views/Dashboard.vue`, `src/components/Sidebar.vue`, `src/components/RequestsTable.vue`, `src/composables/useRequests.ts`.

**Supabase:** nueva `supabase/functions/public-booking/` (index.ts, deno.json); modificados `supabase/config.jsonc` y `supabase/functions/analyze-request/index.ts` (autorización por RLS de clínica en lugar de `user_id`).

**n8n:** nuevo `n8n/BizFlow-Correos-de-Citas.json` y `n8n/preparar-correo.js`. `n8n/BizFlow-Nueva-Solicitud.json` no cambia.

**Docs:** `IMPLEMENTATION_STATUS.md`, `docs/calendario-y-clinicas.md`, `docs/migracion-y-despliegue.md`, `docs/n8n-citas.md`, `docs/tests.md`, `tests/README.md`; ampliados `README.md`, `docs/architecture.md`, `docs/database.md`, `docs/n8n-automation.md`, `docs/security-analyze-request.md`.

**Pruebas:** `tests/sql/` y `tests/e2e/`.

## Qué tienes que hacer tú (orden)

1. Backup de tu base de datos.
2. Ejecutar `docs/sql/07` → `18` en el SQL Editor, uno a uno (`docs/migracion-y-despliegue.md`). El 14 deja todas las clínicas sin envío de correos. Tras el 16, fijar la URL pública: `select private.platform_set_public_base_url('https://tu-dominio');`.
3. Cerrar el registro abierto en Supabase Auth y habilitar el correo de tu clínica con `private.platform_set_clinic_email` (`docs/seguridad-correo-y-reservas.md`).
4. Definir tú la contraseña del rol `bizflow_n8n` (paso manual descrito en `docs/n8n-citas.md`) — solo si usarás correos de citas.
5. Crear el widget de Cloudflare Turnstile; *site key* en `VITE_TURNSTILE_SITE_KEY` (frontend) y configurar los secretos de la función (`RATE_LIMIT_SALT` y `TURNSTILE_SECRET_KEY` obligatorios; opcionales `TURNSTILE_ALLOWED_HOSTNAMES`, `ALLOWED_ORIGINS`; `TRUSTED_IP_HEADER` solo tras verificarla). Desplegar `public-booking` y `analyze-request`.
6. Desplegar el frontend con SPA fallback (`/reservas/...`, `/verificar/...`, `/cancelar/...`).
7. Opcional: programar `public.expire_unverified_bookings()` cada minuto y `private.run_retention()` una vez al día con `pg_cron`; revisar los plazos de *Configuración → Datos* y decidir los plazos legales de conservación (`docs/privacidad-y-retencion.md`).
8. Importar (de nuevo) y configurar el workflow de correos de n8n (credencial Postgres con `bizflow_n8n` y SSL, Gmail; la URL ya no va en n8n) y activarlo. **Desactivar el workflow «Nueva solicitud»** (ya no es necesario). Ver `docs/n8n-acceso-y-credenciales.md`.
9. Decidir si cada clínica usa la IA (*Configuración → Datos*) y fijar un presupuesto/alerta de gasto de la clave de Gemini en Google (`docs/ia-y-privacidad.md`).
10. Seguir la comprobación manual del apartado 6 de `docs/migracion-y-despliegue.md`.

## Auditoría técnica (2 de diciembre de 2026)

Informe completo: `docs/AUDITORIA_TECNICA.md`. Auditoría de **solo lectura** del código y de las pruebas, con reproducciones en una base PostgreSQL local desechable y el manejador de `public-booking` en Node. No se ha probado nada contra Supabase, Gemini, n8n ni Gmail reales.

| Gravedad | Nº | Resumen |
|---|---|---|
| Crítica | 0 | — |
| Alta | 2 | A-01: cualquier usuario registrado puede encolar correos a terceros desde el Gmail compartido de n8n (reproducido). A-02: reserva pública sin verificación de correo ni captcha, pendientes sin caducidad y tope de 40/h que cuenta las canceladas (reproducido). |
| Media | 8 | IP falseable sin `cf-connecting-ip`; recordatorio que no se reprograma tras `confirmada→pendiente→confirmada`; citas no reprogramables si se quita el servicio al profesional; validación de correo laxa; calendario truncado a 1000 filas; retención/supresión RGPD; alcance del rol `bizflow_n8n`; datos de salud a Gemini y cuota por usuario. |
| Baja | 12 | Token válido 30 días tras la cita (la documentación dice «al empezar»), fechas imposibles → 500, DST de otoño, documentación inconsistente, etc. |

**Estado de la corrección (2 dic 2026):**

| Hallazgo | Estado |
|---|---|
| A-01 Correo compartido | **Resuelto y probado en local** (SQL 14: correo deshabilitado por defecto, operación de plataforma auditada, límites por clínica/cita/destinatario al encolar y enviar). Falta tu configuración: cerrar el registro en Supabase Auth y habilitar tu clínica. |
| A-02 Reservas públicas | **Resuelto y probado en local** (Turnstile verificado en servidor, doble *opt-in* con caducidad a 30 min, tope solo con activas, 1 correo por reserva falsa). Turnstile real y `pg_cron` real **sin probar**. |
| M-01 IP falsificable | **Resuelto en código**: por defecto no se confía en ninguna cabecera (límites conservadores). Usar una cabecera concreta requiere verificarla en la plataforma (no documentado oficialmente). |
| M-04 Validación de correo | **Resuelto y probado en local** en SQL, Edge Function, frontend y n8n (41 vectores). |
| M-02 Recordatorios | **Resuelto y probado en local** (SQL 15: revisión por cita, clave `reminder:<id>:r<rev>`, validación al enviar; concurrencia probada). |
| M-03 Citas existentes | **Resuelto y probado en local** (modos nueva/existente/reasignación; interfaz con avisos). |
| M-05 Truncado a 1000 | **Resuelto y probado en local** (paginación con recuento y ventanas acotadas; E2E con 1176 citas en una semana). |
| M-06 Retención/supresión | **Resuelto en lo técnico** (anonimización, eliminación sin citas, conservación, plazos configurables, `run_retention`). **Plazos legales sin decidir** (decisión de la clínica, ver `docs/privacidad-y-retencion.md` §5). |
| M-07 Acceso de n8n | **Mitigado y probado en local** (SQL 16: URL de enlaces fijada por la plataforma, trabajadores registrados con interruptor, alcance por clínica y rotación sin corte, `service_role` sin acceso a la cola, avisos de nueva solicitud por la cola). **Límite:** con un único n8n/Gmail no hay aislamiento completo por clínica; documentado. |
| M-08 IA y cuotas | **Resuelto en lo técnico y probado en local** (cuota por clínica + por usuario, interruptor por clínica, minimización de lo enviado a Gemini). Requisitos legales sin decidir (`docs/ia-y-privacidad.md` §5). |
| Hallazgos bajos B-01…B-12 | Revisados (`docs/REVISION_HALLAZGOS_BAJOS.md`). **Resueltos:** B-01, B-02, B-03, B-08, B-10, B-11; B-06 preventivo; B-04 por A-02; B-12 a–d. **Parciales:** B-09 (sin cuota de archivos por clínica), B-12e (sin CSP ni subdominio público). **Aceptados:** B-05 (hora repetida del cambio de hora de otoño), B-07 (oráculos de existencia de impacto bajo). |


**Veredicto:** es razonable empezar a migrar a un Supabase **de pruebas** (registros abiertos desactivados, sin datos reales, sin activar el workflow de correos o con un Gmail de pruebas, comprobando antes las políticas existentes de `requests`/`request_analyses`). **No** es seguro pasar a producción hasta resolver al menos A-01, A-02, M-01 a M-04 y definir la retención/supresión de datos.

Pruebas re-ejecutadas durante la auditoría: SQL 267/267, `t_migrate.sh` (migración con datos antiguos e idempotencia) correcta, E2E 171/171, y 24 reservas simultáneas al mismo hueco → 1 sola cita. Los huecos de cobertura están en el apartado 4 del informe.

## Errores y limitaciones conocidos

- La reserva online exige: correo de la clínica habilitado por la plataforma, Turnstile configurado (site key + secret) y que el cliente confirme desde su correo en 30 min. Sin cabecera de IP de confianza, el límite de reservas es compartido por clínica y solo se consume tras un CAPTCHA válido (alguien que resuelva CAPTCHAs podría agotarlo 10 minutos); una inundación de consultas puede dejar sin responder la página de una clínica mientras dure.
- La anonimización/eliminación de clientes y la limpieza técnica están implementadas; el borrado de una clínica completa sigue siendo manual (procedimiento no probado). Ninguna cita se borra automáticamente.
- Una cuenta = una clínica. Solo interfaz de administrador.
- El workflow antiguo «Nueva solicitud» queda obsoleto (debe desactivarse): los avisos de nueva solicitud los envía ahora el workflow de correos, por clínica.
- Con un único n8n, credencial y Gmail compartidos no hay aislamiento completo por clínica en el envío de correos (M-07, mitigado).
- El mensaje libre de una solicitud se envía a Gemini (sin nombre y con datos de contacto sustituidos) y podría contener datos de salud escritos por quien solicita; la base jurídica, los términos de tratamiento con Google y el aviso legal están sin revisar. La IA se puede desactivar por clínica.
- RGPD pendiente: registro de tratamientos, política de privacidad, plazos legales de conservación (decisión de la clínica), contratos con proveedores.
- Móvil: solo se comprobó ausencia de desbordamiento horizontal; el calendario se desplaza horizontalmente.
- `tests/e2e` incluye un secreto JWT ficticio solo para pruebas locales.

## Siguiente paso exacto

1. Probar en un Supabase **de pruebas**: cerrar el registro, comprobar las políticas existentes de `requests`/`request_analyses`, ejecutar `docs/sql/07` → `17`, fijar la URL pública, habilitar el correo solo de tu clínica, configurar Turnstile (puede ser con las claves de prueba de Cloudflare, ver `docs/seguridad-correo-y-reservas.md`) y desplegar `public-booking`; n8n con un Gmail de pruebas.
2. Decidir los plazos legales de conservación (`docs/privacidad-y-retencion.md` §5) y, si se quiere, programar `run_retention`.
3. Revisar con un asesor los requisitos legales de la IA (`docs/ia-y-privacidad.md` §5).
4. Siguiente paso (cuando lo indiques): verificación en Supabase TEST con 07–17.
5. Hacer la comprobación manual del apartado 6 de `docs/migracion-y-despliegue.md` y anotar qué comportamientos reales de Supabase difieren de la simulación local.
