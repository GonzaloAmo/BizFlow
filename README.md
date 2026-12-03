# BizFlow

**Sistema de gestión de solicitudes para pequeños negocios.**

BizFlow es una aplicación web CRM diseñada para ayudar a pequeños negocios a centralizar, organizar y gestionar las solicitudes de sus clientes. Integra autenticación, persistencia en la nube y automatizaciones de correo electrónico.

## Características

- Dashboard con estadísticas de solicitudes.
- Registro e inicio de sesión de usuarios.
- Gestión de solicitudes de clientes.
- Creación y actualización de solicitudes.
- Seguimiento mediante estados: Pendiente, Contactado y Cerrado.
- Persistencia de datos mediante Supabase.
- Autenticación y control de acceso mediante Row Level Security (RLS).
- Automatización de notificaciones por correo electrónico.
- Integración con n8n y Gmail.
- Diseño responsive.

## Tecnologías

| Tecnología | Utilización |
|---|---|
| Vue 3 | Framework frontend |
| TypeScript | Tipado estático |
| Vite | Herramienta de desarrollo |
| CSS | Estilos e interfaz |
| lucide-vue-next | Iconografía |
| Supabase | Base de datos y autenticación |
| PostgreSQL | Base de datos relacional |
| n8n | Automatización de procesos |
| Gmail | Envío de notificaciones |

## Arquitectura

El proyecto utiliza los siguientes componentes:

- **Frontend:** aplicación desarrollada con Vue 3 y TypeScript.
- **Backend y base de datos:** Supabase, encargado de la autenticación y almacenamiento de solicitudes.
- **Automatización:** n8n consulta periódicamente las solicitudes pendientes de notificación.
- **Notificaciones:** Gmail envía un correo con los datos de cada nueva solicitud.

### Flujo de notificaciones

1. Un cliente crea una solicitud desde BizFlow.
2. La solicitud se almacena en Supabase.
3. n8n consulta periódicamente las solicitudes cuyo campo `notified_at` está vacío.
4. Gmail envía una notificación con los datos del cliente.
5. n8n actualiza `notified_at` para registrar el envío.

## Instalación y ejecución

### Requisitos

- Node.js.
- npm.
- Una cuenta y proyecto de Supabase.

### 1. Clonar el repositorio

```bash
git clone URL_DEL_REPOSITORIO
cd bizflow
```

### 2. Instalar dependencias

```bash
npm install
```

### 3. Configurar las variables de entorno

Crear un archivo `.env.local` en la raíz del proyecto a partir de `.env.example`.

Configurar las siguientes variables con los valores de tu propio proyecto Supabase:

```env
VITE_SUPABASE_URL=your_supabase_url
VITE_SUPABASE_PUBLISHABLE_KEY=your_supabase_publishable_key
```

No compartir ni subir archivos con credenciales reales.

### 4. Iniciar el servidor de desarrollo

```bash
npm run dev
```

### 5. Compilar para producción

```bash
npm run build
```

## Automatización con n8n

El workflow de n8n permite automatizar las notificaciones de nuevas solicitudes.

Componentes principales:

- Schedule Trigger.
- Postgres: consulta de solicitudes pendientes.
- Gmail: envío de notificaciones.
- Postgres: actualización del estado de notificación.

La automatización requiere configurar las credenciales de PostgreSQL y Gmail directamente en n8n.

## Seguridad

- Autenticación mediante Supabase Auth.
- Políticas Row Level Security (RLS).
- Separación de los datos por usuario mediante `user_id`.
- Variables de entorno excluidas del repositorio.
- Credenciales de servicios externos almacenadas fuera del código fuente.

## Roadmap

- [x] Primera versión del CRM.
- [x] Dashboard y gestión de solicitudes.
- [x] Autenticación con Supabase.
- [x] Persistencia de datos en PostgreSQL.
- [x] Automatización de notificaciones con n8n y Gmail.
- [ ] Integración de inteligencia artificial.
- [ ] Clasificación automática de solicitudes.
- [ ] Análisis de prioridades y generación de resúmenes.
- [ ] Despliegue en producción.
- [ ] Preparación comercial y primeros clientes.

## Estado del proyecto

Proyecto en desarrollo.

Las funcionalidades de gestión de solicitudes y notificaciones automáticas están implementadas y probadas localmente.

## Calendario y gestión de clínicas

BizFlow incluye ahora un sistema de gestión de clínicas: citas con calendario (semana/día/mes), profesionales, servicios, horarios y ausencias, clientes con historial, reserva online pública (`/reservas/<dirección-de-la-clínica>`), cancelación segura por enlace, notificaciones, correos y recordatorios (vía n8n), estadísticas y configuración. Las solicitudes y el análisis con IA siguen funcionando y ahora se pueden convertir en citas.

- Estado, qué falta y qué debes configurar: `IMPLEMENTATION_STATUS.md`
- Funcionamiento, modelo de datos, seguridad y privacidad: `docs/calendario-y-clinicas.md`
- SQL a ejecutar (orden 07–18), variables, funciones y hosting: `docs/migracion-y-despliegue.md`
- Correos de citas con n8n: `docs/n8n-citas.md`
- Seguridad del correo y de la reserva online (habilitar el correo de una clínica, Turnstile, registro, caducidad, IP): `docs/seguridad-correo-y-reservas.md`
- Anonimización, eliminación y plazos de conservación de datos de clientes: `docs/privacidad-y-retencion.md`
- Acceso de n8n, credenciales, alcance por clínica y rotación: `docs/n8n-acceso-y-credenciales.md`
- IA (Gemini): datos enviados, cuotas por clínica y desactivación: `docs/ia-y-privacidad.md`
- Auditoría técnica y estado de cada hallazgo: `docs/AUDITORIA_TECNICA.md`
- Revisión final de los hallazgos bajos B-01…B-12: `docs/REVISION_HALLAZGOS_BAJOS.md`
- Pruebas realizadas y límites: `docs/tests.md` y `tests/README.md`

> Aviso: no se garantiza el cumplimiento completo del RGPD; ver los puntos pendientes en `docs/calendario-y-clinicas.md`.
