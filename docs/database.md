# Base de datos de BizFlow

## 1. Descripción general

BizFlow utiliza Supabase como servicio backend y PostgreSQL como sistema de gestión de bases de datos.

La base de datos almacena las solicitudes de los clientes, permite asociarlas a los usuarios autenticados y guarda los análisis de inteligencia artificial generados para cada solicitud.

Está formada por dos tablas del esquema `public`:

- `requests`: solicitudes de los clientes.
- `request_analyses`: análisis de IA de las solicitudes (como máximo uno por solicitud).

## 2. Tabla `requests`

La tabla principal de la aplicación es `public.requests`.

| Campo | Tipo | Descripción |
|---|---|---|
| `id` | UUID | Identificador único de la solicitud |
| `user_id` | UUID | Usuario propietario de la solicitud |
| `first_name` | TEXT | Nombre del cliente |
| `last_name` | TEXT | Apellidos del cliente |
| `email` | TEXT | Correo electrónico |
| `phone` | TEXT | Teléfono, opcional |
| `service` | TEXT | Servicio solicitado |
| `message` | TEXT | Mensaje del cliente, opcional |
| `status` | TEXT | Estado de la solicitud |
| `created_at` | TIMESTAMPTZ | Fecha de creación |
| `notified_at` | TIMESTAMPTZ | Fecha de envío de la notificación |

## 3. Relaciones

El campo `user_id` referencia a `auth.users(id)`.

Esto permite asociar cada solicitud al usuario autenticado que la gestiona.

La eliminación de un usuario elimina también sus solicitudes asociadas mediante `ON DELETE CASCADE`.

## 4. Estados de las solicitudes

La aplicación contempla tres estados:

- `Pendiente`: solicitud recibida que todavía no se ha gestionado.
- `Contactado`: el negocio ya ha contactado con el cliente.
- `Cerrado`: solicitud finalizada.

El campo `status` tiene una restricción CHECK para limitar los valores permitidos.

## 5. Seguridad y Row Level Security

La tabla `requests` tiene habilitado Row Level Security (RLS).

Las políticas aplicadas son:

- SELECT: permite consultar únicamente las solicitudes cuyo `user_id` coincide con `auth.uid()`.
- INSERT: permite crear solicitudes asociadas al usuario autenticado.
- UPDATE: permite modificar únicamente las solicitudes propias, manteniendo la misma condición.
- DELETE: permite eliminar únicamente las solicitudes propias.

Además, el rol `authenticated` dispone de permisos SQL para realizar SELECT, INSERT, UPDATE y DELETE sobre la tabla.

## 6. Tabla `request_analyses`

La tabla `public.request_analyses` almacena el análisis de inteligencia artificial de una solicitud: resumen, prioridad, categoría, motivo de la prioridad y respuesta sugerida para el cliente.

El SQL para crearla está en `docs/sql/05-create-request-analyses.sql`.

### 6.1 Columnas

| Campo | Tipo | Descripción |
|---|---|---|
| `request_id` | UUID | Solicitud analizada. Clave primaria |
| `user_id` | UUID | Usuario propietario del análisis |
| `summary` | TEXT | Resumen de la solicitud |
| `priority` | TEXT | Prioridad: `Baja`, `Media` o `Alta` |
| `category` | TEXT | Categoría de la consulta |
| `reason` | TEXT | Explicación de la prioridad asignada |
| `suggested_reply` | TEXT | Respuesta profesional sugerida para el cliente |
| `analyzed_at` | TIMESTAMPTZ | Fecha y hora del análisis (por defecto, `NOW()`) |

Todos los campos son obligatorios (`NOT NULL`).

### 6.2 Relaciones

- `request_id` referencia a `public.requests(id)` con `ON DELETE CASCADE`: al eliminar una solicitud se elimina también su análisis.
- `user_id` referencia a `auth.users(id)` con `ON DELETE CASCADE`: al eliminar un usuario se eliminan también sus análisis.

### 6.3 Un análisis por solicitud

`request_id` es la clave primaria de la tabla, por lo que **cada solicitud tiene como máximo un análisis**.

Si una solicitud se vuelve a analizar, la aplicación no crea otra fila: sustituye el análisis existente mediante `upsert` con `onConflict: 'request_id'`.

### 6.4 Restricciones

- `request_id` es la clave primaria.
- El campo `priority` tiene una restricción CHECK que solo permite los valores `Baja`, `Media` y `Alta`.
- Ningún campo admite valores nulos.

### 6.5 Seguridad y Row Level Security

La tabla tiene habilitado Row Level Security (RLS) y una única política, `Users manage their own request analyses`:

- Se aplica al rol `authenticated`.
- Cubre todas las operaciones (`ALL`): SELECT, INSERT, UPDATE y DELETE.
- Tanto `USING` como `WITH CHECK` exigen que se cumplan las dos condiciones siguientes:
  1. `auth.uid() = user_id`: el análisis pertenece al usuario autenticado.
  2. Existe una solicitud cuyo `id` coincide con `request_id` y cuyo `user_id` es `auth.uid()`: el análisis solo puede asociarse a una solicitud del propio usuario.

Gracias a la segunda condición, un usuario no puede guardar ni leer análisis vinculados a solicitudes de otro usuario, aunque conociera su identificador.

Además, el rol `authenticated` dispone de permisos SQL de SELECT, INSERT, UPDATE y DELETE sobre la tabla. El acceso continúa limitado por la política RLS.

### 6.6 Funcionamiento en la aplicación

- **Guardado:** al pulsar «Analizar con IA», la aplicación llama a la Edge Function `analyze-request` enviando únicamente el `request_id`. La función valida el token del usuario, comprueba que la solicitud es suya, lee sus datos, consulta a Gemini y guarda el resultado en `request_analyses` con `upsert` (con el `user_id` del token). Si la solicitud ya tiene análisis, lo devuelve sin llamar a Gemini. Ver `docs/security-analyze-request.md`.
- **Recuperación:** al cargar el Dashboard, `Dashboard.vue` consulta los análisis del usuario autenticado en `request_analyses` y los relaciona con sus solicitudes por `request_id`. Así, los análisis se mantienen al recargar la página sin volver a llamar a Gemini.
- **Uso:** la tabla de solicitudes muestra la prioridad, el filtro por prioridad y el panel de análisis, y el Dashboard cuenta las solicitudes abiertas con prioridad Alta a partir de estos datos.

## 7. Tabla `ai_usage` y cuota de análisis

Registra cada análisis con IA solicitado por un usuario para limitar el uso (5 por minuto y 30 cada 24 horas). Se crea con `docs/sql/06-ai-usage-quota.sql`.

| Columna | Tipo | Descripción |
|---|---|---|
| `id` | BIGINT (identity) | Clave primaria. |
| `user_id` | UUID | Usuario que realizó el análisis (`auth.users`, `ON DELETE CASCADE`). |
| `created_at` | TIMESTAMPTZ | Momento del análisis (por defecto `NOW()`). |

- **Seguridad:** RLS activado, sin ninguna policy y sin GRANT para `anon` ni `authenticated`. Ningún usuario puede leer ni modificar esta tabla desde la API.
- **Acceso:** solo mediante la función `public.consume_ai_quota()` (`SECURITY DEFINER`), que usa `auth.uid()`, registra el uso y devuelve `FALSE` si se superan los límites. Solo `authenticated` puede ejecutarla.
- **Índice:** `ai_usage_user_id_created_at_idx` sobre `(user_id, created_at DESC)`.

## 8. Automatización de notificaciones

El campo `notified_at` permite controlar qué solicitudes ya han generado una notificación por correo electrónico.

Su funcionamiento es:

- `NULL`: solicitud pendiente de notificación.
- Fecha y hora: notificación registrada como enviada.

n8n consulta las solicitudes con `notified_at IS NULL` y actualiza el campo después de enviar el correo correctamente.

## 9. Índices

- `requests_user_id_idx`, sobre `requests(user_id)`: facilita las consultas de solicitudes asociadas a un usuario.
- `request_analyses_user_id_idx`, sobre `request_analyses(user_id)`: facilita recuperar los análisis de un usuario. La clave primaria `request_id` ya dispone de su propio índice.

## 10. Servicios de Supabase utilizados

- Supabase Auth para autenticación.
- PostgreSQL para persistencia.
- RLS para control de acceso.
- Edge Functions para el análisis de solicitudes con IA (`analyze-request`), con autenticación dentro de la función y cuota por usuario (`consume_ai_quota`).
- Cliente JavaScript de Supabase para la comunicación desde Vue.

## 11. Calendario y gestión de clínicas (scripts 07–13)

Se añaden las tablas `clinics`, `clinic_members`, `clinic_settings`, `professionals`, `services`, `professional_services`, `professional_working_hours`, `clinic_working_hours`, `time_off`, `clients`, `appointments`, `appointment_history`, `notifications`, `email_outbox`, `appointment_cancel_tokens`, `public_rate_events` y `clinic_data_requests`. `requests` incorpora `clinic_id` y `client_id`, y sus políticas RLS pasan de «por usuario» a «por clínica» (los datos existentes se migran en el script 07). Descripción de cada tabla, restricciones y funciones RPC: `docs/calendario-y-clinicas.md`; orden de ejecución: `docs/migracion-y-despliegue.md`.
