# Auditoría técnica de BizFlow (calendario y gestión de clínicas)

Fecha: 2 de diciembre de 2026. Alcance: SQL 07–13, Edge Functions (`public-booking`, `analyze-request`), workflow de n8n, frontend, documentación y pruebas incluidas en el proyecto.

## 0. Cómo se hizo (y qué no se hizo)

- **Solo lectura sobre el proyecto.** No se ha modificado ningún archivo salvo este informe y `IMPLEMENTATION_STATUS.md` (pedido expresamente). No se ha ejecutado nada contra ningún Supabase real.
- Se ha leído **todo** el código de `docs/sql/07`–`13`, `supabase/functions/public-booking/index.ts`, `supabase/functions/analyze-request/index.ts`, `n8n/*`, y los archivos de frontend relacionados con rutas públicas, clínica, citas, solicitudes y ajustes.
- Los hallazgos marcados **«Reproducido»** se han comprobado ejecutando código real en entornos **locales y desechables fuera del proyecto**: una base PostgreSQL 16 local (con el esquema `auth` y los roles `anon/authenticated/service_role` **simulados**, igual que en las pruebas del proyecto) y el manejador real de `public-booking` ejecutado en **Node** (no en Deno) con un `rpc` simulado. Los guiones de reproducción están fuera del proyecto, en el directorio temporal de la sesión.
- Los hallazgos marcados **«Por lectura de código»** no se han podido ejecutar; se indica por qué.
- También se re-ejecutó la batería existente: pruebas SQL (267 comprobaciones, todas correctas), prueba de migración con datos antiguos e idempotencia (`tests/sql/t_migrate.sh`, correcta) y E2E (171, todas correctas) ejecutadas el mismo día desde el paquete.
- **No se ha probado ningún servicio externo real**: ni Supabase (Auth, Storage, PostgREST hospedado, Edge Functions en Deno), ni Gemini, ni n8n, ni Gmail. Todo lo relativo a ellos es inferencia y está listado en el apartado 6.

## Actualización (2 de diciembre de 2026): primer bloque corregido — A-01, A-02, M-01 y M-04

Corrección en `docs/sql/14-security-hardening.sql`, `supabase/functions/public-booking/index.ts` (+ `_shared/email.ts`), frontend (Turnstile, página `/verificar/<token>`, validación de correo, avisos en Configuración) y el nodo de n8n. Configuración: `docs/seguridad-correo-y-reservas.md`.

| Hallazgo | Estado | Evidencia | Lo que sigue dependiendo de configuración o verificación externa |
|---|---|---|---|
| **A-01** | **Resuelto (probado en local)** | `t_security.sql`: el admin, `service_role` y `bizflow_n8n` no pueden habilitar el envío; solo `private.platform_set_clinic_email` (propietario de la BD), con auditoría; límites por hora/día/cita/destinatario al encolar y al reclamar, incluidos recordatorios. Re-ejecutada la reproducción original: una cuenta nueva **ya no encola ningún correo**. E2E t2: el admin no puede habilitarlo por la API. | Cerrar el registro en Supabase Auth (recomendado; no probado en tu proyecto). Workflow n8n real no probado. |
| **A-02** | **Resuelto (probado en local)** | Turnstile obligatorio y verificado en servidor (falla cerrado); doble *opt-in* con caducidad a 30 min que libera el hueco y conserva historial; tope por clínica solo con activas; una reserva falsa = 1 correo; límites por persona con alias. `t_security.sql`, `tests/unit/public_booking.test.mjs`, E2E t5. | Turnstile real (widget y `siteverify`) **no probado**: se usó un widget simulado y respuestas simuladas de Cloudflare. `pg_cron` real no probado (la caducidad funciona igualmente al reservar y en cada ejecución de n8n). |
| **M-01** | **Resuelto en código; confianza en cabecera pendiente de verificar** | `clientIp` sustituida por `trustedClientIp`: no se usa `x-forwarded-for` ni `cf-connecting-ip` salvo que se configure `TRUSTED_IP_HEADER`. Sin ella, límites conservadores por clínica/token/globales. Prueba: rotar `x-forwarded-for` y `cf-connecting-ip` ya no elude el límite. | No hay documentación oficial de Supabase que garantice una cabecera; la de Cloudflare no afirma expresamente que `CF-Connecting-IP` se sobrescriba siempre. Por eso, por defecto no se confía en ninguna. Procedimiento para comprobarlo en el apartado 5 de la guía. |
| **M-04** | **Resuelto (probado en local)** | Misma regla estricta en SQL, Edge Function, frontend y n8n, comprobada con 41 vectores en las cuatro implementaciones; `queue_email` y `claim_email_outbox` bloquean destinatarios no válidos; n8n deja vacío el destinatario si no es una sola dirección. | El comportamiento interno del nodo Gmail con comas no se ha probado, pero ya no puede recibir ninguna dirección con separadores. Datos antiguos: restricciones `NOT VALID` + consulta de revisión documentada. |

Efectos colaterales verificados: B-04 (`elapsed_ms` declarado por el cliente) queda **mitigado** por el CAPTCHA. Nuevos riesgos residuales aceptados y documentados: sin IP de confianza, solo alguien que resuelva CAPTCHAs puede agotar durante 10 minutos el cupo compartido de reservas de una clínica, y una inundación de consultas (>300/min) puede dejar sin responder la página de esa clínica mientras dure; la reserva online depende de que la clínica tenga el correo habilitado y de la disponibilidad de Cloudflare.

### Revisión final del bloque (2 de diciembre de 2026, noche)

Revisión acotada de lo implementado (SQL 14, `public-booking`, verificación, Turnstile, límites, validación de correo, n8n, compatibilidad con 07–13, C1/C2 y calendario, permisos). Se encontraron y corrigieron cuatro problemas, con prueba de regresión que fallaba antes y pasa después:

1. **Límites compartidos consumidos antes del CAPTCHA** (`public-booking/index.ts`): sin IP de confianza, 20 peticiones con CAPTCHA falso agotaban durante 10 minutos el cupo de reservas de la clínica, y 3 el cupo de un correo ajeno, sin resolver ningún CAPTCHA. Ahora esos cupos se cuentan después de un CAPTCHA válido (el de IP de confianza sigue antes).
2. **Cubo global en verificar/cancelar**: inventando tokens se podía agotar el cupo global e impedir que los clientes reales confirmaran (con lo que sus reservas caducaban). Eliminado: el límite es por token (o por IP de confianza).
3. **Plazo de verificación que sobrevivía a la intervención de la clínica** (`appointments_expire_overlapping`, SQL 14): una reserva sin verificar que la clínica confirmaba y luego devolvía a «pendiente» volvía a caducar por el plazo antiguo. Ahora cualquier cambio de estado hecho por la clínica (salvo cancelar) elimina el plazo.
4. **Enlace de verificación tras la intervención de la clínica**: si la clínica ya había asumido la reserva (sin plazo), el enlace del cliente respondía «caducada, el hueco se ha liberado» aunque la cita seguía activa. Ahora la confirmación se registra (sin repetir el aviso de «nueva reserva»).

Comprobado expresamente: una reserva **ya verificada** no caduca nunca (todas las condiciones de caducidad exigen `client_verified_at IS NULL`), sigue bloqueando su hueco y no se puede reservar encima; la carrera «verificar en el último instante» frente a «reservar el hueco vencido» no produce dobles reservas: **probado con dos sesiones PostgreSQL concurrentes** (la verificación queda abierta; la nueva reserva espera, la caducidad reevalúa la fila ya verificada y la reserva nueva recibe `slot_unavailable`; resultado: una sola cita activa, la verificada). Durante la revisión se estabilizó además una comprobación E2E de t3 que leía el historial antes de que terminara de cargarse (fallo intermitente de la prueba, no de la aplicación). Permisos resultantes revisados: ninguna función nueva es ejecutable por `anon`; las de servicio solo por `service_role` (y `claim/mark` también por `bizflow_n8n`); `authenticated` no puede modificar las columnas de correo.

**Siguen abiertos:** M-02, M-03, M-05, M-06, M-07, M-08 y B-01…B-03, B-05…B-12.

**Veredicto actualizado:** migrar a un Supabase **de pruebas**: sí (registro cerrado, sin datos reales, Turnstile con claves de prueba o reales de un dominio de pruebas, correo habilitado solo para tu clínica y con un Gmail de pruebas). **Producción: todavía no**, hasta resolver al menos M-02, M-03, M-05 y la retención/supresión de datos (M-06), y verificar en la plataforma real Turnstile, el cierre del registro y, si se quiere, una cabecera de IP de confianza.

## Actualización (2 de diciembre de 2026): segundo bloque corregido — M-02, M-03, M-05 y M-06

Migración nueva: `docs/sql/15-retention-and-appointments.sql` (idempotente; se aplica después de 14). Todo **probado en local** (PostgreSQL 16 + PostgREST + Chromium); nada se ha ejecutado contra Supabase, Gmail ni n8n reales.

| Hallazgo | Estado | Evidencia | Pendiente / decisión externa |
|---|---|---|---|
| **M-02** | **Resuelto (probado en local)** | `appointments.reminder_rev` sube en cada cambio de estado, hora, duración o profesional; la clave del recordatorio es `reminder:<id>:r<rev>` (nunca choca con la anterior); el anterior se cancela; `claim_email_outbox` descarta al enviar cualquier recordatorio de una revisión antigua. `t_block2.sql`: confirmada→pendiente→confirmada, cancelada→confirmada, cambio de hora (y vuelta a la hora original), cambios consecutivos, solo notas (no reprograma), revisión no editable. `t_concurrency.sh`: 6 sesiones reclamando a la vez y cambios de estado concurrentes → ningún recordatorio duplicado ni de revisión antigua. `t_migrate15.sh`: recordatorios creados con la 14 siguen válidos y se sustituyen correctamente. | Ninguna. Cambio de diseño: los recordatorios ya no se descartan al encolar por los topes horarios/por destinatario (eso podía perderlos en horas de mucho movimiento); los topes se aplican **al enviar** (hora/día de la clínica: se aplazan; destinatario: 8 en 24 h, se bloquea). |
| **M-03** | **Resuelto (probado en local)** | Validación con tres modos: *nueva* (servicio activo y ofrecido por el profesional; sin cambios), *existente* (misma cita, mismo profesional y servicio: no exige servicio activo, vínculo ni servicio existente) y *reasignación* (el nuevo profesional debe ofrecer el servicio y tener disponibilidad; el servicio puede estar desactivado). `t_block2.sql`: servicio desactivado, vínculo eliminado, servicio borrado, profesional desactivado, reasignación con y sin disponibilidad, reserva pública sin servicios retirados. E2E t7: editar en la interfaz una cita con el servicio desactivado. | Ninguna. Un servicio **borrado** no permite reasignar (no hay forma de saber quién lo ofrece); sí mover con el mismo profesional, reabrir o cancelar. |
| **M-05** | **Resuelto (probado en local)** | El calendario pide ventanas acotadas (día, semana o 6 semanas; máximo 62 días) y las lee completas por páginas de 1000 con recuento exacto y orden estable (`starts_at`, `id`); si algo no cuadra, muestra un aviso en lugar de perder citas. Igual en la ficha del cliente y en las funciones de citas afectadas / fuera de horario. `tests/unit/pagination.test.mjs`; E2E t7 con **1176 citas en una semana**: una sola petición devuelve 1000, la aplicación muestra las 1176 en semana, día, mes y filtrando por profesional. | El `max_rows` del proyecto hospedado no se ha verificado; la paginación funciona con cualquier valor. |
| **M-06** | **Resuelto en lo técnico; plazos legales sin decidir (punto de parada)** | Anonimización de cliente que conserva citas, historial y estadísticas; eliminación solo sin citas; conservación (*legal hold*) con motivo; registro `privacy_log`; plazos técnicos configurables (correos 30 días, notificaciones leídas 90, anonimización por inactividad desactivada); `run_retention` para `pg_cron`. `t_block2.sql` (efectos, búsqueda de restos en todas las tablas, permisos, aislamiento), `t_migrate15.sh`, E2E t7. Ver `docs/privacidad-y-retencion.md`. | **Decisión legal de la clínica**: cuánto conservar citas y clientes. No se borra ninguna cita automáticamente y la anonimización por inactividad viene desactivada; alternativas documentadas en `docs/privacidad-y-retencion.md` §5. `pg_cron` real no probado. |

**Siguen abiertos:** M-07, M-08 y B-01…B-03, B-05…B-12 (no se han tocado en este bloque).

**Veredicto actualizado:** Supabase **de pruebas**: sí, con las mismas condiciones que tras el primer bloque y aplicando también la migración 15. **Producción**: los bloqueos técnicos de M-02, M-03, M-05 y M-06 están resueltos; quedan M-07/M-08, la verificación en la plataforma real (Turnstile, cierre del registro, `pg_cron`, n8n/Gmail) y las decisiones legales de conservación (§5 de `docs/privacidad-y-retencion.md`).

## Actualización (3 de diciembre de 2026): tercer bloque corregido — M-07 y M-08

Migración nueva: `docs/sql/16-n8n-and-ai-hardening.sql` (idempotente; se aplica después de 15). Todo **probado en local**; nada contra Supabase, n8n, Gmail ni Gemini reales (Gemini se simuló).

| Hallazgo | Estado | Evidencia | Límite / pendiente externo |
|---|---|---|---|
| **M-07** | **Mitigado (probado en local); aislamiento completo por clínica no posible con un único n8n/Gmail** | URL de los enlaces fijada por la plataforma (`private.platform_set_public_base_url`, validación estricta; una URL distinta hace fallar la reclamación sin efectos); el nodo de n8n solo acepta `<base>/cancelar|verificar/<token>`. Trabajadores registrados (`private.email_workers`) con interruptor inmediato, alcance opcional por clínica (exclusivo frente al global), rotación sin corte con dos roles y retirada; registro sin datos personales. `service_role` ya no puede reclamar ni marcar la cola. Los avisos de nueva solicitud pasan por la cola al correo de **cada** clínica (sin mensaje ni contacto) y el workflow «Nueva solicitud» con credencial privilegiada deja de ser necesario. `t_block3.sql`, `t_m07_login.sh` (conexiones reales), `t_migrate16.sh`, unitarias de n8n, E2E t8. | Con un solo n8n, una credencial y un Gmail compartidos, quien obtenga la credencial puede reclamar los correos pendientes de las clínicas de ese trabajador hasta que se revoque (no puede leer tablas, crear correos ni cambiar URL o destinatarios). Aislamiento real: un trabajador (y Gmail) por clínica. **No verificado**: el `session_user` que ve PostgreSQL a través del *pooler* de Supabase, SSL y restricciones de red. Ver `docs/n8n-acceso-y-credenciales.md`. |
| **M-08** | **Resuelto en lo técnico (probado en local); requisitos legales sin decidir** | Cuota **por clínica** (100/día, 10/min por defecto; solo la plataforma la cambia, con guardia frente a admin y `service_role`) **más** la de usuario (5/min, 30/día); la clínica sale de la solicitud en la BD, serialización por clínica, mismo análisis simultáneo rechazado; interruptor de IA por clínica (solo admin) en *Configuración → Datos*; a Gemini ya no llega el nombre y se sustituyen correos, teléfonos, DNI/NIE, IBAN, números largos y enlaces. C1/C2, límites de tamaño, timeout y validación de la respuesta intactos. `t_block3.sql`, `analyze_request.test.mjs` (manejador real, Gemini simulado), E2E t8 (dos usuarios de la misma clínica, otra clínica). | Los datos de salud escritos con palabras en el mensaje **se siguen enviando** (es lo que se analiza). Base jurídica, contrato/términos de tratamiento con Google, información a los interesados y evaluación de impacto **no se han verificado ni se afirman** (ver `docs/ia-y-privacidad.md` §5). API real de Gemini no probada. |

**Separación pedida (M-08):** seguridad técnica (C1/C2, RLS, fallo cerrado, secretos solo en la función), minimización (solo servicio y mensaje filtrado), control de costes (cuotas por clínica/usuario, plataforma, caché, peticiones simultáneas) y requisitos legales (documentados como pendientes, sin inventar).

**Siguen abiertos:** B-01…B-03, B-05…B-12 (no tocados en ese bloque; revisados después, ver la actualización siguiente). Verificación en Supabase TEST pendiente.

**Veredicto actualizado:** todos los hallazgos altos y medios tienen corrección técnica probada en local. Siguiente paso: Supabase **de pruebas** aplicando 07–16, configurando la URL pública, Turnstile, el correo de una clínica, `bizflow_n8n` con SSL y comprobando `session_user` desde n8n. **Producción**: después de esa verificación y de las decisiones legales (conservación, IA).

## Actualización (3 de diciembre de 2026): revisión de los hallazgos bajos B-01 … B-12

Detalle, evidencia y riesgo residual de cada uno en `docs/REVISION_HALLAZGOS_BAJOS.md`. Migración nueva `docs/sql/17-low-findings.sql` (idempotente; después de 16) y cambio en `12` (B-09). Cada hallazgo se reprodujo con una prueba sobre el código anterior y se comprobó después la corrección; todo en local.

| ID | Estado | ID | Estado |
|---|---|---|---|
| B-01 | Resuelto (17) | B-07 | Pendiente, aceptado (impacto acotado) |
| B-02 | Resuelto (Edge Function) | B-08 | Resuelto (17 + página pública) |
| B-03 | Resuelto (Edge Function) | B-09 | Parcial: bucket privado respetado; sin cuota por clínica |
| B-04 | Resuelto indirectamente (A-02) | B-10 | Resuelto (17) |
| B-05 | Pendiente, aceptado (cambio de hora de otoño) | B-11 | Resuelto (17) |
| B-06 | Resuelto preventivamente (17; no reproducible) | B-12 | a–d resueltos; e parcial (CSP y subdominio público pendientes) |

**Siguen abiertos (aceptados para Supabase TEST):** B-05, B-07, la cuota de almacenamiento de B-09 y la CSP / separación de origen de B-12e.

**Veredicto:** no quedan hallazgos que bloqueen el paso a un Supabase **de pruebas** (aplicando 07–17). Producción, después de verificar allí lo indicado en las actualizaciones anteriores y de las decisiones legales pendientes.

## Actualización (3 de diciembre de 2026): permisos sobrantes detectados en Supabase TEST

En el proyecto de pruebas, `anon` y `authenticated` tenían `TRUNCATE`, `TRIGGER` y `REFERENCES` sobre `public.requests` y `public.request_analyses`. **Causa:** los privilegios por defecto de Supabase (`ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated, service_role`) y que `01-create-requests-table.sql` y `05-create-request-analyses.sql` crean esas tablas sin `REVOKE ALL` (03 y 05 solo añaden `SELECT, INSERT, UPDATE, DELETE` a `authenticated`). Todas las tablas de 07–17 sí lo hacen. No había ningún `GRANT` explícito de esos permisos. **Corrección:** `docs/sql/18-revoke-unneeded-request-privileges.sql` (idempotente en PostgreSQL 15–17; sin cambios en RLS ni en `service_role`). Tras la revisión final retira también todo lo de `anon` en esas dos tablas, `MAINTAIN` (PostgreSQL 17, invisible en `information_schema`) de `anon`/`authenticated`, y `USAGE/SELECT/UPDATE` de `anon`/`authenticated` en seis secuencias de identidad no usadas. **Prevención:** las pruebas locales simulan ahora esos privilegios por defecto y `tests/sql/t_grants.sh` falla si reaparecen; regla documentada en `docs/migracion-y-despliegue.md` §1. Sin pendientes en este punto: `anon` no conserva ningún privilegio de tabla ni de secuencia en `public`.

## 1. Resumen y veredicto (estado inicial de la auditoría)

| Gravedad | Nº | Hallazgos |
|---|---|---|
| Crítica | 0 | — |
| Alta | 2 | A-01 correo a terceros desde el Gmail compartido por cualquier usuario registrado · A-02 reserva pública sin verificación/captcha y con citas pendientes que no caducan |
| Media | 8 | M-01 … M-08 |
| Baja | 12 | B-01 … B-12 |

**Veredicto: sí es razonable empezar a migrar a un Supabase de PRUEBAS, con condiciones; NO es seguro pasar a producción todavía.**

Condiciones para el proyecto de pruebas:

1. Proyecto de Supabase **nuevo y separado**, con **copia de seguridad** previa si reutilizas datos. No uses datos reales de pacientes.
2. En *Authentication → Providers → Email* **desactiva los registros abiertos** (o usa solo cuentas creadas por ti) hasta resolver A-01. Antes de ejecutar el SQL 07, ejecuta `select tablename, policyname from pg_policies where schemaname='public' and tablename in ('requests','request_analyses');` y comprueba que solo existen las políticas que el script 07 elimina (ver apartado 3).
3. **No actives el workflow de n8n de correos de citas** (o hazlo con un Gmail de pruebas) mientras A-01 y A-02 estén abiertos. Las notificaciones internas funcionan sin n8n.
4. No expongas públicamente `/reservas/<slug>` a Internet abierta hasta resolver A-02/M-01.

No he encontrado fallos que filtren datos entre clínicas, ni que permitan escribir citas fuera de las funciones transaccionales, ni dobles reservas. Lo verificado y correcto se resume en el apartado 4.

## 2. Hallazgos

Formato: ubicación exacta · estado de verificación · riesgo · cómo reproducirlo · solución recomendada.

### ALTOS

#### A-01 · Cualquier usuario registrado puede hacer que el Gmail compartido de n8n envíe correos a terceros con texto suyo
- **Estado (2 dic 2026): RESUELTO** — ver «Actualización» al principio.
- **Dónde:** `docs/sql/08-catalog-and-schedules.sql` (`create_clinic`, l. 357–418); `docs/sql/10-notifications-and-emails.sql` (`queue_email` l. 144–164; trigger `appointments_notify` l. 266–289); `n8n/BizFlow-Correos-de-Citas.json` (un único nodo Gmail para todas las clínicas); `src/views/AuthView.vue` / `src/composables/useAuth.ts` (registro abierto con `supabase.auth.signUp`).
- **Verificación:** **Reproducido** (SQL local).
- **Riesgo:** el sistema es multi-clínica, pero **todos los correos salen de una única cuenta Gmail**. Cualquiera que se registre (la pantalla de acceso permite «Crear cuenta») puede crear su clínica, crear clientes con correos ajenos y citas confirmadas: cada cita encola un correo al cliente y un recordatorio. El contenido incluye texto que controla el atacante (nombre de la clínica, dirección, servicio, profesional), por ejemplo un aviso de «verifique su cuenta» con un enlace. No hay tope de correos por clínica. Consecuencias: suplantación/phishing desde el remitente de la clínica propietaria, **suspensión de tu cuenta Gmail** por spam, consumo de cuota. Ojo: el nodo de n8n escapa HTML (no hay inyección de HTML), pero los textos y las URLs en texto plano llegan igualmente.
- **Cómo reproducirlo:** en una base con 07–13 aplicados: usuario nuevo → `create_clinic('Aviso de seguridad: verifique su cuenta en http://evil.example/login')` → crear 30 clientes con correos `victimaN@tercero.test` → `create_appointment(..., 'confirmed')` para cada uno. Resultado observado: **30 correos `client_confirmed` + 30 `client_reminder` en `email_outbox`**, con el nombre de la clínica del atacante en el payload.
- **Solución recomendada (combinar):**
  1. Desactivar el registro abierto en Supabase Auth, o restringirlo (invitación/lista permitida/alta manual por ti). Es la mitigación más rápida.
  2. Tope por clínica en `queue_email` (p. ej. máx. N correos/hora y M/día por `clinic_id`; cancelar o dejar en `failed` el exceso) y alerta.
  3. Opcional: «verificación de clínica» (flag `email_enabled` en `clinic_settings` que solo activas tú) o remitente por clínica.
  4. En el correo, no mostrar enlaces ni texto libre de la clínica sin acotarlos (p. ej. limitar caracteres/URLs en `name`, `address`, `description`).

#### A-02 · Reserva pública sin verificación de correo ni captcha; las citas pendientes nunca caducan; el tope por clínica cuenta las canceladas
- **Estado (2 dic 2026): RESUELTO** — ver «Actualización» al principio.
- **Dónde:** `docs/sql/11-public-booking.sql` (`public_create_booking` l. 208–360: tope l. 268–273, alta de cliente l. 303–317, inserción l. 326–335); `supabase/functions/public-booking/index.ts` (límites l. 211–214).
- **Verificación:** **Reproducido** (tope contando canceladas); el resto, por lectura de código (no existe ningún proceso que caduque las pendientes: no hay función ni trabajo programado).
- **Riesgo:**
  - **Acaparamiento de agenda:** cada reserva pública ocupa el hueco como *pendiente* y no caduca. Con varias IPs (5 por 10 min, 20 por día y por IP) se pueden bloquear muchos huecos.
  - **Denegación del servicio de reservas:** el tope «40 reservas públicas por hora y clínica» (l. 269–270) cuenta **todas** las citas públicas creadas, también las canceladas: tras 40 cancelaciones/reservas falsas, durante una hora nadie puede reservar (reproducido: tras 40 canceladas devuelve `busy`).
  - **Correos a terceros:** el correo no se verifica; la reserva dispara «Hemos recibido tu solicitud» (con enlace de cancelación) a cualquier dirección. El límite por correo (3/h) se elude con alias (`victima+1@gmail.com`, ver M-04). El texto del correo al cliente no contiene datos del atacante, pero sí marca la reputación del remitente (ver A-01).
  - Se crean clientes «basura» (datos personales no verificados) en la clínica.
- **Cómo reproducirlo:** ver arriba. Para el tope: insertar 40 citas `source='public'` canceladas creadas hace menos de una hora y llamar a `public_create_booking` → `{"code":"busy"}`.
- **Solución recomendada:** (1) captcha (Turnstile/hCaptcha) validado en la Edge Function; (2) confirmación por correo (doble opt-in) antes de reservar el hueco, o caducidad automática de pendientes públicas (p. ej. 30–60 min sin confirmar → cancelar y liberar; puede hacerlo una función SQL invocada por n8n o `pg_cron`); (3) contar en el tope solo citas no canceladas y añadir un tope por correo/dominio a nivel SQL; (4) aviso a la clínica cuando salte `busy`.

### MEDIOS

#### M-01 · La IP del cliente puede falsearse si falta `cf-connecting-ip`
- **Estado (2 dic 2026): RESUELTO EN CÓDIGO** (por defecto no se confía en ninguna cabecera; la cabecera de confianza queda pendiente de verificar en la plataforma).
- **Dónde:** `supabase/functions/public-booking/index.ts` l. 70–73 (`clientIp`).
- **Verificación:** **Reproducido en Node con un `rpc` simulado** (la lógica del código); el comportamiento real de las cabeceras en Supabase **no está verificado**.
- **Riesgo:** si `cf-connecting-ip` no llega, se usa la **primera** entrada de `x-forwarded-for`, que es la que aporta el cliente (las plataformas añaden la IP real al final). Rotando esa primera entrada, el límite por IP no actúa: con una IP fija, a la 6.ª reserva devuelve 429; rotando la primera entrada, **8 de 8 peticiones pasaron**. Una discusión pública de Supabase (sin respuesta oficial, y sobre PostgREST, no sobre Edge Functions) indica que `x-forwarded-for` recibe la IP real *añadida* a la del cliente y que `cf-connecting-ip` contiene la real; por eso, si `cf-connecting-ip` existe, el código es correcto, pero el *fallback* es débil.
- **Solución:** no hacer fallback a la primera entrada de XFF. Usar solo `cf-connecting-ip`; o la **última** entrada de XFF que añade tu proxy de confianza; y, si no hay ninguna fiable, usar una clave compartida estricta. Comprobar en tu proyecto qué cabeceras recibe realmente (registrando solo su presencia, no su valor, en una prueba controlada).

#### M-02 · El recordatorio de 24 h no se vuelve a programar tras `confirmada → pendiente → confirmada` (ni al volver a una hora anterior)
- **Estado (2 dic 2026): RESUELTO (segundo bloque)** — ver «Actualización: segundo bloque» al principio.
- **Dónde:** `docs/sql/10-notifications-and-emails.sql` l. 277–289 (clave `dedupe_key` = `reminder:<id>:<epoch>`) y l. 160–162 (`ON CONFLICT (dedupe_key) DO NOTHING`).
- **Verificación:** **Reproducido** (SQL local).
- **Riesgo:** al pasar a pendiente, el recordatorio se invalida (`status='cancelled'`) pero la fila sigue existiendo con la misma clave; al reconfirmar la misma cita a la misma hora, el nuevo recordatorio choca con la clave y se descarta. El cliente **no recibe el recordatorio**. Igual si se mueve la cita y se vuelve a la hora original.
- **Cómo reproducirlo:** cita confirmada a >24 h → `set_appointment_status(id,'pending')` → `set_appointment_status(id,'confirmed')` → 0 recordatorios pendientes (esperado: 1).
- **Solución:** incluir en la clave un contador/versión (p. ej. `now()` o `confirmed_at` en epoch) o reactivar la fila cancelada (`UPDATE … SET status='pending', payload=…`) en lugar de `DO NOTHING`.

#### M-03 · Citas existentes que no se pueden reprogramar ni reabrir si el profesional deja de ofrecer el servicio (o el servicio se borra)
- **Estado (2 dic 2026): RESUELTO (segundo bloque)** — ver «Actualización: segundo bloque» al principio.
- **Dónde:** `docs/sql/09-clients-and-appointments.sql`: `slot_error` l. 397–404 (exige servicio existente y vínculo profesional–servicio); `update_appointment` l. 709–716; `set_appointment_status` (reabrir) l. 793–800; `reassign_appointment` l. 838–839.
- **Verificación:** **Reproducido** (SQL local).
- **Riesgo:** (a) Si en *Profesionales* se quita un servicio a un profesional (acción disponible en la interfaz), sus citas futuras de ese servicio ya **no pueden cambiar de hora** («El profesional no ofrece este servicio.»). (b) Si un servicio se borra por la API (la interfaz solo lo desactiva, pero la política RLS lo permite), `service_id` queda `NULL` y la cita no se puede reprogramar, reabrir ni reasignar («Servicio no encontrado.»). El administrador queda bloqueado salvo cancelar o reasignar.
- **Cómo reproducirlo:** crear cita → `DELETE FROM professional_services …` → `update_appointment` con otra hora → `ERROR: El profesional no ofrece este servicio.`. Con `DELETE FROM services` → `ERROR: Servicio no encontrado.`
- **Solución:** en `update_appointment`, `set_appointment_status` (reabrir) y `reassign_appointment` pasar a `slot_error` un modo «cita existente» que **no** exija el vínculo profesional–servicio ni servicio existente cuando no cambian; y/o bloquear en SQL el borrado de servicios con citas (usar solo desactivar).

#### M-04 · Validación de correo demasiado laxa
- **Estado (2 dic 2026): RESUELTO** — ver «Actualización» al principio.
- **Dónde:** `docs/sql/11-public-booking.sql` l. 249; `docs/sql/09-clients-and-appointments.sql` l. 36; `docs/sql/12-stats-export-storage.sql` l. 37.
- **Verificación:** **Reproducido** el patrón (SQL). El efecto en el nodo Gmail **no está verificado**.
- **Riesgo:** el patrón `^[^@\s]+@[^@\s]+\.[^@\s]{2,}$` acepta `a,victim@x.com`, `"x"<v@x.com>`, `a;b@x.com`, `<script>@x.com`. Si el nodo Gmail interpreta la coma como separador de destinatarios (no comprobado), se enviaría a una dirección distinta de la validada y se elude el límite por correo (la clave del límite sería la cadena completa). Los alias `+` y los puntos de Gmail ya eluden hoy el límite por correo de forma trivial (un límite por correo no es una barrera contra el spam; la barrera real son A-02 y los límites por IP).
- **Solución:** patrón estricto (`^[A-Za-z0-9._%+'-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}$`) aplicado a lo que se guarda y a `to_email` en `queue_email`; rechazar `,;<>"` y espacios.

#### M-05 · El calendario puede truncar resultados en silencio a 1000 filas
- **Estado (2 dic 2026): RESUELTO (segundo bloque)** — ver «Actualización: segundo bloque» al principio.
- **Dónde:** `src/composables/useAppointments.ts` l. 25 (`.limit(2000)`); `supabase/config.jsonc` (`max_rows: 1000`).
- **Verificación:** por lectura de código y configuración local (`max_rows=1000`); el valor del proyecto hospedado **no está verificado** (el valor por defecto de Supabase también es 1000).
- **Riesgo:** el servidor aplica su máximo aunque el cliente pida 2000. En una vista mensual de una clínica con >1000 citas (p. ej. 5 profesionales × 10 citas/día × 22 días) las citas de los últimos días **no aparecen** y no hay aviso. Lo mismo, con otros límites, en otras listas.
- **Solución:** paginar con `.range()` hasta agotar, o avisar cuando `data.length >= 1000`; pedir menos rango en la vista de mes.

#### M-06 · Retención y supresión de datos personales (RGPD) sin implementar
- **Estado (2 dic 2026): RESUELTO EN LO TÉCNICO (segundo bloque); plazos legales pendientes de decisión de la clínica** — ver «Actualización: segundo bloque» al principio.
- **Dónde:** `docs/sql/10-…` (`email_outbox` l. 75–97: no hay purga; `mark_email_outbox` l. 384–388 deja el `payload` de los envíos `failed`); `docs/sql/09-…` (`appointment_history.changes` guarda notas antiguas/nuevas, l. 267–270; `clients` ← `appointments` `ON DELETE RESTRICT`, l. 120–121); `notifications`.
- **Verificación:** **Reproducido** (un cliente con citas no se puede borrar: `violates foreign key constraint "appointments_client_id_clinic_id_fkey"`); el resto, por lectura de código.
- **Riesgo:** no hay forma, desde la API ni la interfaz, de borrar a un cliente que tenga citas (ni las citas: no hay `DELETE` concedido), y los correos enviados conservan `to_email` y metadatos indefinidamente; los fallidos conservan nombre/teléfono. No hay periodo de conservación definido. Esto dificulta atender derecho de supresión y minimización.
- **Solución:** función de «anonimización de cliente» (nombre/teléfono/correo/notas → valores neutros, conservando estadísticas) y/o borrado en cascada controlado; purga programada de `email_outbox` (`sent`/`cancelled` >30 días, `failed` >7 días con payload vaciado), de `notifications` y de `public_rate_events`; definir y documentar plazos.

#### M-07 · Alcance de un compromiso del rol `bizflow_n8n` o de la clave `service_role` (riesgo residual de diseño)
- **Estado (3 dic 2026): MITIGADO (tercer bloque); aislamiento completo por clínica no posible con un único n8n/Gmail — límite documentado** — ver «Actualización: tercer bloque» al principio.
- **Dónde:** `docs/sql/13-n8n-role.sql`; `docs/sql/10-…` (`claim_email_outbox` l. 306–370).
- **Verificación:** permisos **comprobados en local** (el rol no lee tablas ni ejecuta funciones de reserva; las pruebas del proyecto lo cubren). El alcance real en Supabase **no está verificado** (ver apartado 6).
- **Riesgo:** por diseño, quien tenga esa credencial puede leer los correos pendientes de **todas** las clínicas (nombres, teléfonos, correos) y acuñar enlaces de cancelación (la función recibe una URL base arbitraria). La contraseña es una credencial de larga duración almacenada en n8n.
- **Solución:** contraseña larga y rotada; SSL obligatorio; limitar el acceso de red si es posible; no reutilizar credencial; `ALTER ROLE bizflow_n8n NOLOGIN` si se sospecha filtración; validar `p_base_url` contra una lista permitida en SQL (tabla o constante) en lugar de aceptar cualquier URL.

#### M-08 · Datos de salud en el mensaje libre enviado a Gemini; cuota de IA por usuario
- **Estado (3 dic 2026): RESUELTO EN LO TÉCNICO (tercer bloque); requisitos legales pendientes** — ver «Actualización: tercer bloque» al principio.
- **Dónde:** `supabase/functions/analyze-request/index.ts` l. 312–316 y 395–398; `docs/sql/06-ai-usage-quota.sql`.
- **Verificación:** por lectura de código.
- **Riesgo:** el `message` que escribe el solicitante (puede contener información de salud) se envía a Gemini (`store:false` reduce, no elimina, el riesgo) sin base jurídica/contrato documentados. La cuota es **por usuario**, no por clínica: una clínica con varios miembros multiplica el consumo de Gemini.
- **Solución:** contrato de encargado/DPA con Google, aviso en el formulario de solicitudes, opción de desactivar el análisis por clínica y cuota por `clinic_id`.

### BAJOS

> **Estado (3 dic 2026):** ver «revisión de los hallazgos bajos» al principio y `docs/REVISION_HALLAZGOS_BAJOS.md`. La tabla siguiente es la descripción original.

| ID | Ubicación | Descripción y solución |
|---|---|---|
| B-01 | `docs/sql/10-…` l. 411 (`appointment_by_token`: `expires_at > NOW() - INTERVAL '30 days'`); `docs/calendario-y-clinicas.md` l. 99 | El token sigue siendo válido (y `public_cancel_info` devuelve clínica, servicio, profesional y fecha) **hasta 30 días después de la cita**, mientras la documentación dice «caduca al empezar la cita». **Reproducido** (datos devueltos 20 días después). Los tokens además se acumulan sin limpieza (uno nuevo por cada correo reclamado, l. 352–355). Solución: decidir la caducidad real, alinear documentación y código, y purgar tokens caducados. |
| B-02 | `public-booking/index.ts` l. 96–101 (`requireDate`) | `2026-02-31` pasa la validación de JS (`Date.parse` lo acepta) pero la base devuelve error y la función responde **500** en lugar de 400. **Reproducido** (el manejador deja pasar la fecha; `'2026-02-31'::date` falla en PostgreSQL). Solución: validar con comprobación de ida y vuelta (`toISOString().slice(0,10) === value`). |
| B-03 | `public-booking/index.ts` l. 142–147 | Se lee el cuerpo completo (`req.text()`) antes de comprobar el tamaño si no hay `content-length`; `analyze-request` sí lo lee en streaming con tope. Con cuerpo de 10 KB devuelve 413 (**comprobado**), pero tras leerlo entero. Solución: lector con límite como en `analyze-request`. |
| B-04 (mitigado por A-02) | `public-booking/index.ts` l. 194–195 | `elapsed_ms` lo declara el cliente: un bot que envía `99999` supera la trampa de tiempo (**comprobado**). Ya estaba documentado como control blando; no cuenta como protección real. Solución: captcha (A-02). |
| B-05 | `docs/sql/09-…` `availability_slots` l. 490–500 | En el día de cambio de hora de otoño la hora local repetida (02:00–02:59) se ofrece solo una vez (la segunda pasada, CET); la primera no es reservable. **Comprobado** (2027-10-31). El de primavera (2027-03-28) se comporta bien (no ofrece 02:00–02:45). Impacto mínimo. |
| B-06 | `docs/sql/11-…` l. 276–296 | En el modo «cualquiera disponible» los bloqueos consultivos de varios profesionales se toman en el orden de carga de cada sesión; dos sesiones con orden distinto podrían interbloquearse (PostgreSQL abortaría una con `40P01`). **No reproducido**; teórico. 24 reservas simultáneas al mismo hueco dieron 1 éxito y 23 `slot_unavailable`, sin dobles reservas (**comprobado**). Solución: ordenar los bloqueos por `id`. |
| B-07 | `docs/sql/11-…` l. 320–324, 338; `docs/sql/09-…` l. 685–689; `docs/sql/12-…` l. 24 | Pequeños oráculos de existencia: «ya tienes varias reservas» / «ya tienes una reserva a esa hora» revelan que un correo es cliente de la clínica; `update_appointment`/`request_to_client` distinguen «no encontrada» de «sin permiso» y toman el bloqueo de fila antes de comprobar el rol. Requiere conocer UUID o el correo; impacto bajo. |
| B-08 | `docs/sql/07-…` l. 77–78; `src/views/PublicBookingView.vue` l. 152 | `logo_url` y `cover_url` admiten cualquier URL `https://` (no solo el bucket propio): el visitante de la página pública cargaría una imagen de un tercero (rastreo/IP). La portada se pinta con `url(${…})` mediante el objeto de estilo de Vue (no permite inyectar otras propiedades CSS). Solución: aceptar solo URLs de tu bucket de Storage. |
| B-09 | `docs/sql/12-…` l. 378–381 | `ON CONFLICT … DO UPDATE SET public = TRUE` volvería público un bucket `clinic-branding` previo que fuera privado; no hay cuota de almacenamiento por clínica (2 MB por archivo, sin límite de archivos). |
| B-10 | `docs/sql/10-…`/`09-…` (sin bloqueo) | `replace_working_hours` no se serializa con `create_appointment`: una cita puede crearse justo antes de que se guarde un horario que la deja fuera; quedaría visible en el aviso «fuera de horario» (no hay corrupción). |
| B-11 | `docs/sql/07-…` l. 375–377 | Los recepcionistas (si algún día se añaden) pueden **borrar** solicitudes (sin borrado lógico ni auditoría). Decisión de producto. |
| B-12 | Documentación y pruebas | (a) `docs/migracion-y-despliegue.md` l. 23 dice que la app antigua «deja de ser compatible», pero el encabezado de `07` y el *trigger* `requests_default_clinic` la mantienen compatible para usuarios con una sola clínica: contradictorio. (b) `docs/migracion-y-despliegue.md` §7 (l. 74–80) afirma que hay que borrar las citas antes que la clínica por las FK `RESTRICT`; **en una prueba local `DELETE FROM clinics` con citas funcionó sin ese paso** (con `ROLLBACK`), así que la afirmación es incorrecta o al menos innecesaria. (c) `tests/sql/run_all.sh` no incluye `t_migrate.sh`. (d) `index.html` mantiene `lang="en"` y título «bizflow» también en las páginas públicas. (e) Las páginas públicas comparten origen con el panel (un XSS en ellas afectaría a la sesión de administración) y no hay cabeceras de seguridad (`Referrer-Policy`, CSP): el token de cancelación va en la ruta de la URL. Se escapa todo el texto con Vue (no hay `v-html`), pero conviene `Referrer-Policy: no-referrer` en el hosting. |

## 3. Revisión por áreas

### 3.1 Arquitectura multi-tenant y aislamiento (área 1)
**Correcto (verificado):** todas las tablas de negocio llevan `clinic_id`; claves foráneas **compuestas** `(id, clinic_id)` impiden referenciar datos de otra clínica (profesional/servicio/cliente/solicitud); `clinic_id` inmutable por *trigger*; `private.has_role/is_member` usan `auth.uid()` del token; no hay `INSERT/UPDATE/DELETE` directo sobre `appointments`. Pruebas SQL con dos clínicas (usuarios U1/U2) no encontraron lecturas ni escrituras cruzadas, y en E2E tampoco (t5/t6). Las funciones `SECURITY DEFINER` fijan `search_path = public, pg_temp` y empiezan con `private.require_role` (la excepción de orden está en B-07). **Pendiente:** A-01 y M-07 son los riesgos cruzados reales (recurso compartido: el Gmail y el rol de n8n).

### 3.2 RLS y permisos (área 2)
- Todas las tablas nuevas tienen RLS activado y `REVOKE ALL … FROM PUBLIC, anon, authenticated` seguido de concesiones mínimas por columna (`clinics`, `clinic_settings`, `notifications.read_at`).
- Las funciones de servicio (`public_*`, `claim/mark_email_outbox`, `public_cancel_*`) están revocadas a `PUBLIC, anon, authenticated` y concedidas solo a `service_role`; las de panel, solo a `authenticated` (con comprobación de rol dentro).
- `email_outbox`, `appointment_cancel_tokens`, `public_rate_events` no tienen políticas ni permisos (solo funciones).
- `requests` y `request_analyses`: políticas por clínica (admin y recepción), `WITH CHECK user_id = auth.uid()` para escribir; el rol `professional` no ve solicitudes (probado).
- **Observación:** en Supabase los privilegios por defecto sobre funciones de `public` pueden conceder `EXECUTE` a `anon/authenticated/service_role`; los scripts los revocan explícitamente por función, pero **cualquier función futura** necesita su propio `REVOKE`. **No he podido comprobar los privilegios reales de un proyecto Supabase** (apartado 6).

### 3.3 Migraciones 07–13 (área 3)
- **Operaciones destructivas:** ninguna sobre datos. El 07 elimina y recrea políticas RLS de `requests` y `request_analyses` (los nombres coinciden con los de 02 y 05, comprobado). `ALTER COLUMN clinic_id SET NOT NULL` no falla con datos antiguos porque `requests.user_id` es `NOT NULL` (01) y todo usuario con solicitudes recibe clínica. El 12 puede cambiar a público un bucket homónimo (B-09). Si en el panel de Supabase se crearon **políticas con otros nombres** sobre `requests`/`request_analyses`, el 07 no las elimina y seguirían concediendo acceso por usuario (se suman por OR): comprobar antes con `pg_policies`.
- **Idempotencia:** `tests/sql/t_migrate.sh` (re-ejecutado hoy) aplica 01–06 con datos, luego 07–13, luego los vuelve a aplicar: 3 solicitudes conservadas, 2 clínicas, `notified_at` y análisis intactos, sin duplicar clínicas. Correcto.
- **Compatibilidad con datos anteriores:** correcta en la prueba (cada usuario con solicitudes recibe su clínica «Mi clínica» con dirección provisional `clinica-<id>`). Falta probar con un volumen real y con usuarios con rol distinto.
- **Orden de ejecución y transacciones:** cada script va en `BEGIN … COMMIT` (un fallo revierte el script entero).
- **No verificado:** ejecución en Supabase real (extensiones `btree_gist`, `pgcrypto` en el esquema `extensions`, permisos del SQL Editor, `storage.*`).

### 3.4 Sistema de citas (área 4)
- **Solapamientos:** tres capas (bloqueo consultivo por profesional, `slot_error`, restricción `EXCLUDE USING gist` con `blocked_until`). Comprobado con **24 sesiones PostgreSQL simultáneas** reservando el mismo hueco: 1 éxito, 23 rechazadas, 1 única cita activa. E2E (t5) también cubre reservas simultáneas.
- **Disponibilidad/horarios/ausencias/descansos:** `availability_slots` y `slot_error` aplican las mismas reglas (horario del profesional, horario general, festivos, ausencias, margen, antelación). Rendimiento: 14 días × 10 profesionales (644 franjas) en ≈25 ms. Cambios de hora: primavera correcto; otoño, ver B-05.
- **Defectos:** M-03, M-02 y M-05 (resueltos en el segundo bloque), B-06, B-10.
- Citas canceladas, historial y reapertura funcionan según las pruebas.

### 3.5 Reservas públicas (área 5)
**Correcto:** `anon` y `authenticated` no ejecutan ninguna función `public_*`; los ids de servicio/profesional se validan contra la clínica del *slug*; clínica inexistente y reservas desactivadas dan la misma respuesta; la respuesta no devuelve ids internos ni datos de otros clientes; el token de cancelación son 43 caracteres base64url (256 bits), solo se guarda su hash SHA-256 y no se almacena en claro; `public_cancel_info` no devuelve datos personales del cliente; la cancelación respeta el plazo y es idempotente. **Defectos:** A-02, M-01, M-04, B-01…B-04, B-07.

### 3.6 Edge Functions (área 6)
- `public-booking`: pública por diseño (`verify_jwt=false`), sin autenticación; la autorización es «solo se puede hacer lo que permiten las funciones SQL de `service_role`». La clave `service_role` solo se lee de `Deno.env` en el servidor (no está en el código ni en el ZIP). CORS abierto (`*`) si `ALLOWED_ORIGINS` está vacío; CORS no es una barrera de seguridad, solo evita usos desde otros navegadores si se define. Límites por IP y por correo con hashes con sal (`RATE_LIMIT_SALT`); si el RPC de límite falla, la petición falla (cerrado). **Si `RATE_LIMIT_SALT` queda vacío**, solo se emite un aviso y el hash deja de tener sal (pasa a ser un SHA-256 simple de la IP): conviene hacerlo obligatorio. Defectos: M-01, B-02, B-03, B-04.
- `analyze-request`: ver 3.7.

### 3.7 `analyze-request` y compatibilidad con C1/C2 (área 7)
- **C1 (autenticación):** intacta: `validateUser` exige `Authorization: Bearer`, valida con `auth.getUser`, rechaza anónimos y devuelve 401.
- **C2 (entrada y cuotas):** intactos: cuerpo ≤ 2 KB leído en *streaming*, `request_id` UUID, límites de mensaje/servicio/nombre, `consume_ai_quota` (falla cerrado), timeout y tope de tokens a Gemini, validación de la salida.
- **Cambio multi-clínica:** se quitó el filtro `user_id` y se delega en RLS de `requests` (miembro admin/recepción de la clínica); la prueba E2E t6 comprueba que un usuario de otra clínica recibe 404 y que no puede escribir análisis ajenos. **Nota:** t6 prueba las consultas/políticas que usa la función, **no** la función desplegada ni Gemini.
- **Riesgos menores:** dos análisis simultáneos de la misma solicitud pueden llamar dos veces a Gemini (el último `upsert` gana); la cuota es por usuario (M-08); CORS `*` (ya existente, no regresión).

### 3.8 Clientes, solicitudes y conservación de datos (área 8)
- Las solicitudes y análisis anteriores se conservan y se asignan a clínica (probado en `t_migrate.sh`). `request_to_client` evita duplicados por correo/teléfono dentro de la clínica y vincula la solicitud.
- Un correo identifica a un cliente en la clínica (índice único por `lower(email)`); las reservas públicas **no sobrescriben** los datos del cliente existente (probado).
- Defectos: M-06 (supresión), M-04, B-07.

### 3.9 Workflow n8n y rol `bizflow_n8n` (área 9)
- **Correcto:** el JSON no contiene credenciales ni contraseñas (`"credentials"` ausente); el nodo *Code* escapa todo el contenido y valida enlaces `http(s)`; tipo desconocido → destinatario vacío → error registrado; fallo del envío → `mark_email_outbox(false)` con reintento diferido y estado `failed` tras 5 intentos; envíos colgados >15 min se recuperan; `FOR UPDATE SKIP LOCKED` evita que dos ejecuciones tomen el mismo correo; el recordatorio se revalida al reclamar. El rol no tiene `LOGIN` ni contraseña en el script y solo ejecuta `claim_email_outbox`/`mark_email_outbox` (probado en local).
- **Observaciones:** la entrega es **al menos una vez**: si `Marcar enviado` falla tras enviar, a los 15 minutos se reenvía (duplicado posible). Un único Gmail para todas las clínicas (A-01). La URL base (`TU-DOMINIO-PUBLICO`) debe sustituirse a mano; si queda el texto de ejemplo, el enlace de cancelación sería inválido (aunque `safeUrl` lo aceptaría) — comprobar en la prueba. Que el nodo Gmail trate el campo `message` como HTML depende del valor por defecto de la versión del nodo (`emailType` no está fijado explícitamente en el JSON): **no verificado**.

### 3.10 Seguridad, privacidad y RGPD (área 10)
- Sin `service_role` ni claves secretas en el frontend (hay una comprobación activa que rechaza claves privilegiadas en `src/lib/supabase.ts`); el escaneo del proyecto no encontró credenciales reales (el único secreto es el JWT ficticio de `tests/e2e`).
- Sin `v-html`/`innerHTML` en el código; los textos de la clínica se muestran con interpolación escapada.
- Notas de clientes: texto administrativo, con aviso de no escribir datos clínicos (no hay forma técnica de impedirlo).
- **Riesgos RGPD abiertos** (ya documentados en `docs/calendario-y-clinicas.md` §9, ahora con detalle): M-06 (retención/supresión), M-08 (Gemini y datos de salud), M-07 (credencial con alcance global), A-01/A-02 (datos personales no verificados, correos a terceros), ausencia de política de privacidad, registro de tratamientos y contratos de encargado. **No se afirma cumplimiento del RGPD.**

## 4. Cobertura de las pruebas incluidas

**Cubierto y correcto:** aislamiento entre dos clínicas (lectura/escritura/funciones), permisos de `anon`/`authenticated`/`service_role`/`bizflow_n8n`, roles `receptionist` y `professional`, claves foráneas compuestas, inmutabilidad de `clinic_id`, solapes, descansos, ausencias, margen entre citas, historial, estados, reasignación, recordatorios (creación, invalidación al modificar/cancelar), cola de correos, token (solo hash, sin PII, formato, inyección SQL, plazo), reserva pública (validaciones, ids de otra clínica, límite, tope por clínica), migración con datos antiguos e idempotencia (script aparte), estadísticas y exportación, Storage (con simulación), y flujos completos en navegador (t1–t6, 171 comprobaciones).

**Huecos críticos detectados (no hay prueba que los detecte):**

1. Nada prueba A-01 (tope/abuso de correos por clínica ni registro abierto).
2. Nada prueba la caducidad de citas pendientes, el tope contando canceladas ni el acaparamiento (A-02).
3. Nada prueba el *fallback* de IP ni cabeceras reales (M-01); el manejador se prueba con un gateway propio, no en Deno ni tras la plataforma.
4. Recordatorio tras `confirmada → pendiente → confirmada` (M-02): sin prueba (hoy pasa el test «modificar: recordatorio antiguo invalidado y uno nuevo pendiente», que cambia de hora, no recorre el ciclo de estados).
5. Citas con servicio retirado/borrado o profesional desactivado (M-03).
6. Validación de correo con caracteres especiales (M-04) y fechas imposibles en la función (B-02).
7. Más de 1000 citas en el rango (M-05); cambios de hora (DST) en general (B-05); concurrencia en `update_appointment`/`reassign_appointment` (solo se prueban altas simultáneas).
8. Purga/anonimización/borrado de cliente (M-06) y borrado de clínica.
9. El rol `professional` y `receptionist` solo se prueban a nivel SQL; la interfaz solo se ejercita con administrador.
10. `t_migrate.sh` no se ejecuta desde `run_all.sh`.
11. Las pruebas usan una simulación de Supabase (`auth.uid()` simulado, `storage` simulado, PostgREST propio): no detectan diferencias de privilegios por defecto, extensiones o límites del servicio real.

Las pruebas de la Edge Function se hacen sobre el manejador en Node con un gateway de pruebas, **no** sobre Deno ni sobre la plataforma.

## 5. Acciones recomendadas por prioridad

1. **Antes de abrir nada a Internet:** A-01 (desactivar registros abiertos + tope de correos por clínica), A-02 (captcha + caducidad de pendientes + tope sin canceladas), M-01 (IP), M-04 (correo).
2. **Antes de uso real con clientes:** M-02, M-03, M-05, M-06 (anonimización/purga), B-01 (alinear caducidad del token), documentación (B-12).
3. **Mejoras:** B-02…B-11, ampliar pruebas con los casos del apartado 4.

## 6. Qué no he podido verificar

- Comportamiento real en **Supabase hospedado**: privilegios por defecto sobre funciones/tablas, extensiones (`btree_gist`, `pgcrypto`) en el esquema `extensions`, `max_rows` real del proyecto, políticas de Storage reales, ajustes de Auth (registro abierto, confirmación de correo).
- **Cabeceras de IP** que recibe la Edge Function (`cf-connecting-ip`, `x-forwarded-for`) y su fiabilidad.
- Ejecución de las Edge Functions en **Deno** y los límites de tamaño de cuerpo de la plataforma.
- **Gemini** (respuestas reales, retención de datos) y las condiciones contractuales.
- **n8n y Gmail**: ejecución del workflow, tipo de correo por defecto del nodo Gmail (HTML/texto), manejo de destinatarios con comas, límites de envío diarios, conexión con el rol `bizflow_n8n` a través del *pooler* (formato del usuario).
- Privilegios efectivos del rol `bizflow_n8n` en Supabase (herencia de `PUBLIC`, privilegios por defecto).
- Interbloqueo B-06 (solo razonado).
- Navegadores distintos de Chromium, accesibilidad, rendimiento a escala y concurrencia con múltiples instancias reales.
- Cumplimiento legal (RGPD, LOPDGDD): no es una evaluación jurídica.

## 7. Veredicto

- **Migrar a un Supabase de pruebas: SÍ**, siguiendo las condiciones del apartado 1 (registros cerrados, sin datos reales, n8n de correos desactivado o con cuenta de pruebas, comprobación previa de políticas existentes, copia de seguridad).
- **Producción: NO por ahora.** Hay que resolver al menos A-01, A-02, M-01, M-02, M-03 y M-04, definir la retención/supresión (M-06) y cerrar los puntos de RGPD pendientes. No he encontrado fallos críticos de aislamiento entre clínicas ni de integridad de las citas.
