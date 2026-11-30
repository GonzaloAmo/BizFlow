# Base de datos de BizFlow

## 1. Descripción general

BizFlow utiliza Supabase como servicio backend y PostgreSQL como sistema de gestión de bases de datos.

La base de datos almacena las solicitudes de los clientes y permite asociarlas a los usuarios autenticados.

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

## 6. Automatización de notificaciones

El campo `notified_at` permite controlar qué solicitudes ya han generado una notificación por correo electrónico.

Su funcionamiento es:

- `NULL`: solicitud pendiente de notificación.
- Fecha y hora: notificación registrada como enviada.

n8n consulta las solicitudes con `notified_at IS NULL` y actualiza el campo después de enviar el correo correctamente.

## 7. Índices

Se utiliza el índice `requests_user_id_idx` sobre `user_id` para facilitar las consultas de solicitudes asociadas a un usuario.

## 8. Servicios de Supabase utilizados

- Supabase Auth para autenticación.
- PostgreSQL para persistencia.
- RLS para control de acceso.
- Cliente JavaScript de Supabase para la comunicación desde Vue.