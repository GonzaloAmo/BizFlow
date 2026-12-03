# Arquitectura de BizFlow

## 1. Descripción general

BizFlow es una aplicación web CRM desarrollada para gestionar solicitudes de clientes de pequeños negocios.

Su arquitectura combina una aplicación frontend, un servicio backend gestionado y un sistema externo de automatización.

## 2. Tecnologías y componentes

### Frontend
- Vue 3: construcción de la interfaz.
- TypeScript: tipado estático.
- Vite: servidor de desarrollo y compilación.
- CSS: diseño y estilos.
- lucide-vue-next: iconografía.

### Backend y base de datos
- Supabase Auth: registro, inicio y cierre de sesión.
- PostgreSQL: almacenamiento de solicitudes.
- Row Level Security (RLS): protección de los datos según el usuario autenticado.

### Automatización
- n8n: coordinación del proceso automático.
- PostgreSQL: consulta y actualización de solicitudes.
- Gmail: envío de notificaciones por correo electrónico.

## 3. Estructura de la arquitectura

```text
                    USUARIO
                       |
                       v
              Aplicación BizFlow
                Vue 3 + TypeScript
                       |
                       v
                   Supabase
              +----------------+
              | Authentication|
              |                |
              | PostgreSQL     |
              |                |
              | requests       |
              +----------------+
                       |
                       | Consulta periódica
                       v
                      n8n
              +----------------+
              | Schedule       |
              | Trigger        |
              |                |
              | PostgreSQL     |
              |                |
              | Gmail          |
              |                |
              | PostgreSQL     |
              +----------------+
                       |
                       v
                Notificación
                  por email
```

## 4. Flujo de autenticación y gestión

1. El usuario accede a BizFlow.
2. Supabase Auth gestiona el registro y la autenticación.
3. Una vez autenticado, puede acceder al dashboard.
4. El usuario consulta y gestiona sus solicitudes.
5. Las operaciones se realizan sobre PostgreSQL mediante Supabase.
6. Las políticas RLS restringen el acceso a los registros correspondientes al usuario autenticado.

## 5. Flujo de automatización

1. Un cliente crea una solicitud.
2. BizFlow almacena la solicitud en la tabla `requests`.
3. El campo `notified_at` permanece vacío.
4. n8n ejecuta una consulta periódica para localizar solicitudes pendientes de notificación.
5. Gmail envía un correo con los datos de la solicitud.
6. Si el envío se realiza correctamente, n8n actualiza `notified_at`.
7. Las siguientes ejecuciones omiten las solicitudes que ya han sido notificadas.

## 6. Seguridad

- Autenticación gestionada por Supabase.
- Políticas RLS habilitadas en la tabla de solicitudes.
- Asociación de cada solicitud con su usuario mediante `user_id`.
- Variables de entorno para la configuración del cliente Supabase.
- Credenciales de PostgreSQL y Gmail almacenadas en n8n.
- Exclusión de archivos de configuración locales y credenciales del repositorio.

## 7. Consideraciones de despliegue

Actualmente, la aplicación se ejecuta en entorno local y Supabase proporciona los servicios alojados de autenticación y base de datos.

La automatización n8n también se ejecuta localmente, por lo que necesita que el equipo donde está instalado permanezca encendido y que el servicio n8n esté activo.

Para un entorno de producción será necesario desplegar la aplicación frontend y utilizar una instancia de n8n que permanezca disponible.

## 8. Evolución: calendario y gestión de clínicas

La aplicación es ahora multi-clínica: cada usuario administrador pertenece a una clínica (`clinic_members`) y todos los datos de negocio llevan `clinic_id`, aislado mediante RLS. Se añaden vistas (Citas, Clientes, Profesionales, Servicios, Estadísticas, Configuración), composables singleton (`useClinic`, `useCatalog`, `useAppointments`, `useClients`, `useNotifications`), una Edge Function pública (`public-booking`) que es la única vía para usuarios sin sesión, y un segundo workflow de n8n para correos de citas. Las reglas críticas (disponibilidad, solapamientos, plazos) están en funciones SQL transaccionales y en una restricción de exclusión, no en el frontend. Detalle en `docs/calendario-y-clinicas.md`.
