# Calendario y gestión de clínicas

Este documento describe la evolución de BizFlow de «gestor de solicitudes» a un sistema de gestión de clínicas con calendario, clientes, reservas online y avisos. Es una evolución de la aplicación existente: las solicitudes, el análisis con IA y la autenticación siguen funcionando.

> Estado real de cada parte (qué está probado y qué necesita configuración externa): `IMPLEMENTATION_STATUS.md` y `docs/tests.md`.

## 1. Arquitectura

```text
Navegador (Vue 3, anónimo o con sesión)
   |                         |
   | con sesión              | sin sesión (/reservas/<slug>, /cancelar/<token>)
   v                         v
Supabase API (PostgREST)     Edge Function public-booking  (valida, limita, llama con service_role)
   |  RLS por clínica               |
   v                                v
PostgreSQL  <---- funciones SQL (SECURITY DEFINER) ----+
   |
   | claim_email_outbox / mark_email_outbox (rol bizflow_n8n)
   v
n8n  --->  Gmail
```

Principios:

- **Multi-clínica desde la base de datos.** Todas las tablas de negocio llevan `clinic_id`; el aislamiento lo hace RLS, no el frontend. El frontend filtra por clínica solo por comodidad.
- **Las operaciones críticas viven en PostgreSQL** (funciones RPC): crear/modificar/cancelar/reasignar citas, disponibilidad, reservas públicas. Las comprobaciones de horario, ausencias, descansos, antelación y solapamientos se hacen dentro de una transacción, con un bloqueo por profesional y una restricción de exclusión (`EXCLUDE USING gist`) como última barrera.
- **La reserva pública no toca tablas.** Solo la Edge Function (con `service_role` en su entorno) ejecuta las funciones `public_*`; `anon` y `authenticated` no tienen permiso sobre ellas.
- **Fechas:** `timestamptz` (UTC) en base de datos; la zona horaria de cada clínica decide el horario local (incluye cambios de hora de verano).

## 2. Roles

`clinic_members.role` admite `admin`, `receptionist` y `professional`. En esta fase **solo se usa la cuenta administradora** (la que crea la clínica). Los roles `receptionist` puede gestionar citas/clientes/solicitudes en la base de datos; `professional` está preparado pero no tiene pantallas. No hay login individual para profesionales ni recepción (fuera de alcance).

## 3. Modelo de datos

| Tabla | Contenido |
|---|---|
| `clinics` | Nombre, `slug` único (dirección de reservas), zona horaria, contacto, dirección, descripción |
| `clinic_members` | Usuario ↔ clínica con rol (`admin`/`receptionist`/`professional`) |
| `clinic_settings` | Margen entre citas (0/5/10/15), antelación mínima y máxima, plazo de cancelación, política, correo de avisos, envío de correos a clientes, reservas online, marca (logo, portada, colores) |
| `professionals` | Datos de contacto, especialidad, color, activo |
| `services` | Nombre, duración (múltiplos de 5), precio, activo |
| `professional_services` | Qué servicios hace cada profesional |
| `professional_working_hours` | Tramos semanales por profesional (los huecos entre tramos son los descansos) |
| `clinic_working_hours` | Horario general opcional (limita al de los profesionales) |
| `time_off` | Vacaciones, baja, permiso, ausencia puntual (por profesional) y festivos/cierres (toda la clínica) |
| `clients` | Nombre, teléfono, correo, notas administrativas. Único `(clínica, correo)` |
| `appointments` | Cita con copia (*snapshot*) de servicio, duración y precio, estado, origen (interna/pública/solicitud), enlace opcional a solicitud |
| `appointment_history` | Registro de creación, cambios, reasignaciones, cancelaciones y cambios de estado (quién y qué cambió) |
| `notifications` | Notificaciones internas |
| `email_outbox` | Cola de correos (clínica y cliente) |
| `appointment_cancel_tokens` | Hash SHA-256 de los enlaces de cancelación (el token en claro no se guarda) |
| `public_rate_events` | Contadores para limitar abusos de la reserva pública |
| `clinic_data_requests` | Solicitudes de exportación/borrado registradas |
| `requests` | (existente) ahora con `clinic_id` y `client_id` |

Garantías de integridad: claves foráneas compuestas `(id, clinic_id)` (un registro no puede apuntar a datos de otra clínica), `clinic_id` inmutable por trigger, restricciones de horario (múltiplos de 15 min, sin solapes), duración y precio, y exclusión por profesional para citas no canceladas.

## 4. Citas

- **Estados:** Pendiente de confirmación, Confirmada, Realizada, Cancelada, No presentado.
- **Rejilla:** inicio cada 15 minutos. Margen entre citas configurable (0/5/10/15): se aplica *después* de cada cita (la «zona bloqueada» llega hasta `fin + margen`).
- **Crear:** desde el calendario (clic en un hueco), desde una solicitud («Crear cita») o desde un cliente. El selector de huecos sale de `get_availability`; el backend vuelve a comprobarlo al guardar.
- **Modificar:** `update_appointment` (re-comprueba disponibilidad excluyendo la propia cita) y escribe el historial.
- **Cancelar:** `set_appointment_status(..., 'cancelled', motivo)`. La cita deja de bloquear el hueco; se conserva para estadísticas e historial. Una cita cancelada se puede reactivar si el hueco sigue libre.
- **Reasignar:** `reassign_appointment` solo ofrece profesionales que hacen ese servicio y están libres a esa hora; queda en el historial.
- **Ausencias:** al registrar vacaciones/baja/permiso/festivo se avisa de las citas activas afectadas **y no se borran**; la agenda muestra el aviso «N citas quedan fuera de horario o en una ausencia» con la lista, para reasignarlas o cancelarlas.
- **Cambios de horario** (p. ej. quitar un tramo): las citas existentes se conservan y aparecen en ese mismo aviso.
- **Solapamientos:** un `pg_advisory_xact_lock` por profesional serializa las operaciones y la restricción `EXCLUDE` rechaza cualquier solape residual.

## 5. Clientes y datos personales

Solo datos mínimos de contacto y **notas administrativas** (preferencias de contacto, etc.). **No hay historial clínico** ni campos para diagnósticos; los formularios avisan de no escribir datos clínicos. El historial del cliente muestra citas próximas/anteriores, servicios, cancelaciones, ausencias («No presentado») y solicitudes vinculadas. Se evitan duplicados por correo (restricción única) y se sugieren posibles duplicados por nombre/teléfono al crear.

## 6. Reserva pública (`/reservas/<slug>`)

1. Servicio → 2. Profesional o «Cualquiera disponible» → 3. Día y hora → 4. Nombre, teléfono, correo, aceptación del tratamiento de datos y verificación anti-bots (Cloudflare Turnstile) → la cita queda **pendiente de que el cliente la confirme** desde el enlace que recibe por correo (30 minutos por defecto). Si no la confirma, caduca y el hueco se libera; si la confirma, pasa a **Pendiente de confirmación** para la clínica, que recibe el aviso.

La reserva online solo está disponible si la clínica tiene **habilitado el envío de correos**, algo que solo puede hacer el administrador de la plataforma (ver `docs/seguridad-correo-y-reservas.md`).

La página muestra el nombre, logo, colores, portada, mensaje de bienvenida, dirección y teléfono de la clínica (configurables en *Configuración → Reserva online*). Solo aparecen servicios y profesionales activos y relacionados; no se exponen correos ni identificadores internos de clientes o citas.

### Controles de seguridad (todos en servidor)

| Riesgo | Control |
|---|---|
| Acceso a tablas desde el navegador | `anon` sin permisos; solo la Edge Function (`service_role`) ejecuta las funciones `public_*` |
| Manipulación de identificadores | Cada id (servicio, profesional) se verifica contra la clínica del `slug`; los de otra clínica se rechazan |
| Entradas inválidas | Validación en la Edge Function (formato de slug/uuid/fecha/token, cuerpo ≤ 4 KB) y de nuevo en SQL (nombre, teléfono, correo) |
| Spam/bots | CAPTCHA (Turnstile) **verificado en el servidor**; doble *opt-in* por correo con caducidad; *honeypot* + tiempo mínimo (controles blandos); límites por IP solo si hay una cabecera de confianza configurada y, si no, por clínica; por persona (correo normalizado, alias incluidos: 3/hora, 5/día; una reserva sin verificar a la vez); máximo 3 citas activas futuras por persona; tope de 40 reservas públicas **activas**/hora por clínica |
| Reservas simultáneas | Bloqueo por profesional + restricción de exclusión: de N peticiones al mismo hueco solo una prospera |
| Duplicados | El cliente se asocia por correo sin sobrescribir sus datos |
| Enumeración de clínicas | «No encontrada» es idéntico para slug inexistente y reservas desactivadas |
| Abuso de CORS | Variable opcional `ALLOWED_ORIGINS` |

> Una reserva falsa (con el correo de otra persona) genera **un único correo** (el de verificación) y ningún aviso a la clínica; si nadie la confirma, caduca sola. Detalle, configuración y límites: `docs/seguridad-correo-y-reservas.md`.

### Cancelación por el cliente

Los correos al cliente incluyen un enlace `https://<tu-dominio>/cancelar/<token>` (también se acepta `/reservas/cancelar/<token>`). El token son 256 bits aleatorios; en base de datos solo se guarda su hash SHA-256 y caduca al empezar la cita. La página muestra el mínimo (servicio, fecha, profesional, clínica) y permite cancelar hasta el **plazo configurado** (por defecto 24 h antes). Pasado el plazo se indica que debe llamar a la clínica. La cancelación queda en el historial con actor «cliente» y genera notificación y correos.

## 7. Notificaciones y recordatorios

- **Internas:** campana en la aplicación (se refresca cada minuto con la pestaña visible) para solicitud, confirmación, modificación y cancelación.
- **Habilitación y límites:** cada clínica empieza con el envío de correos deshabilitado; lo habilita la plataforma con límites por hora y día, por cita y por destinatario (`docs/seguridad-correo-y-reservas.md`).
- **Correos:** un *trigger* encola en `email_outbox` (clínica: solicitud/confirmación/modificación/cancelación; cliente: recibida/confirmada/modificada/cancelada y **recordatorio 24 h antes**). El recordatorio solo se programa para citas confirmadas con más de 24 h por delante y se **revalida al enviar**: si la cita se canceló, cambió de hora o ya no está confirmada, se descarta.
- **Envío:** un workflow de n8n independiente (`n8n/BizFlow-Correos-de-Citas.json`) lo envía con Gmail. Ver `docs/n8n-citas.md`. Sin ese workflow activo **no se envía ningún correo** (las notificaciones internas sí funcionan).
- El workflow existente «Nueva solicitud» no se ha tocado.

## 8. Estadísticas

*Estadísticas* (solo administrador) usa `appointment_stats`: totales por los 5 estados, citas por día/semana/mes, evolución de reservas creadas, servicios más solicitados, horas y días punta, y ocupación por profesional (minutos reservados sobre horas de trabajo menos ausencias). Filtros por rango y profesional. Todo son datos reales de la base de datos, calculados en la zona horaria de la clínica.

## 9. Privacidad y datos

- Datos mínimos; sin historial clínico. Las notas son administrativas.
- **IA (M-08):** el análisis con Gemini recibe solo el servicio y el mensaje de la *solicitud*, con correos, teléfonos, documentos y enlaces sustituidos por marcadores; ya no recibe el nombre. El mensaje puede incluir información de salud escrita por el solicitante. Cuota por clínica y por usuario e interruptor por clínica: `docs/ia-y-privacidad.md`. No se envían citas, clientes, notas ni historial a la IA.
- Las imágenes de marca se guardan en un *bucket* público (`clinic-branding`, carpeta por clínica, 2 MB, PNG/JPG/WebP): no subir nada confidencial.
- **Exportación:** `export_clinic_data` (administrador) descarga un JSON con los datos de la clínica.
- **Clientes (M-06):** el administrador puede anonimizar a un cliente (se conservan sus citas sin datos personales), eliminar a uno sin citas y marcar «Conservar datos». Plazos técnicos configurables en *Configuración → Datos*. Detalle y decisiones pendientes en `docs/privacidad-y-retencion.md`.
- **Borrado de la clínica:** se puede registrar una solicitud de borrado (`clinic_data_requests`); el borrado **no es automático**: debe ejecutarse manualmente (ver `docs/migracion-y-despliegue.md`, apartado 7; procedimiento no probado).
- Los payloads de los correos enviados se vacían (`payload = {}`) al marcar el envío.
- **No se afirma cumplimiento completo del RGPD.** Pendiente: contrato de encargado de tratamiento con proveedores (Supabase, Google/Gemini, n8n/Gmail), registro de actividades de tratamiento, política de privacidad y texto legal de la página pública, plazos legales de conservación (decisión de la clínica), avisos sobre datos de salud en solicitudes.

## 10. Límites conocidos

- Sin recordatorios por SMS/WhatsApp. La reserva online necesita el correo de la clínica habilitado y la clave de Turnstile configurada.
- El calendario recarga datos al cambiar de vista/fecha o al volver a la pestaña; no hay actualización en tiempo real entre usuarios.
- Solo la cuenta administradora tiene interfaz completa. Los demás roles existen a nivel de base de datos.
- Una cuenta pertenece a una clínica (`create_clinic` crea una por usuario).
- Los correos dependen de n8n y de la cuota de Gmail.
- El workflow antiguo de «Nueva solicitud» sigue enviando a un único correo de administrador y consulta `requests` sin filtrar por clínica (válido para una sola clínica).
- El analizador de IA solo se invoca bajo demanda y bajo cuota (`consume_ai_quota`).
