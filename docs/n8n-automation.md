# Automatización de notificaciones con n8n

> **Obsoleto desde la migración 16 (M-07).** Este workflow lee la tabla `requests` de todas las clínicas con un usuario de base de datos privilegiado y envía todo (incluido el mensaje) a un único correo. Ahora el aviso de nueva solicitud lo encola la base de datos y lo envía el workflow «BizFlow - Correos de citas» al correo de avisos de cada clínica, sin el mensaje. **Desactiva este workflow** y retira su credencial Postgres. Ver `docs/n8n-acceso-y-credenciales.md`. Lo que sigue se conserva como referencia histórica.


## 1. Descripción general

BizFlow utiliza n8n para automatizar el envío de notificaciones por correo electrónico cuando se registra una nueva solicitud.

El workflow conecta PostgreSQL (Supabase) con Gmail y evita enviar varias notificaciones para una misma solicitud mediante el campo `notified_at`.

## 2. Arquitectura del workflow

El flujo está compuesto por cuatro nodos principales:

1. Schedule Trigger.
2. PostgreSQL - Consulta de solicitudes.
3. Gmail - Envío de correo electrónico.
4. PostgreSQL - Actualización de la notificación.

## 3. Funcionamiento

### 3.1. Schedule Trigger

El workflow se ejecuta automáticamente cada minuto.

### 3.2. Consulta de solicitudes pendientes

El primer nodo PostgreSQL consulta las solicitudes que todavía no han sido notificadas.

```sql
SELECT
    id,
    first_name,
    last_name,
    email,
    phone,
    service,
    message,
    status,
    created_at
FROM public.requests
WHERE notified_at IS NULL
ORDER BY created_at ASC;
```

Las solicitudes se procesan desde la más antigua hasta la más reciente.

### 3.3. Envío de correo electrónico

El nodo Gmail envía un correo con la información de la solicitud:

- Nombre y apellidos del cliente.
- Correo electrónico.
- Teléfono.
- Servicio solicitado.
- Mensaje.
- Estado.
- Fecha de creación.
- Identificador de la solicitud.

Los campos opcionales se muestran con un texto alternativo cuando no contienen información.

### 3.4. Actualización del estado de notificación

Después del envío del correo, el segundo nodo PostgreSQL actualiza el campo `notified_at`.

```sql
UPDATE public.requests
SET notified_at = NOW()
WHERE id = $1
  AND notified_at IS NULL
RETURNING id, notified_at;
```

El identificador de la solicitud se recibe mediante un parámetro de consulta.

## 4. Prevención de notificaciones duplicadas

La condición:

```sql
WHERE notified_at IS NULL
```

permite recuperar únicamente las solicitudes que todavía no tienen registrada una notificación.

Una vez enviado el correo correctamente, se actualiza `notified_at`, por lo que la solicitud deja de aparecer en las siguientes consultas.

## 5. Conexiones y credenciales

Para ejecutar la automatización es necesario configurar:

- Una conexión PostgreSQL con la base de datos de Supabase.
- Una cuenta Gmail autorizada para enviar correos.

Las credenciales deben configurarse directamente en n8n y nunca incluirse en el repositorio.

## 6. Ejecución y disponibilidad

El workflow utiliza un Schedule Trigger con una frecuencia de un minuto.

En el entorno de desarrollo, n8n se ejecuta localmente en el equipo.

Por tanto, el ordenador y el servicio n8n deben permanecer encendidos para que las ejecuciones automáticas continúen funcionando.

Para producción se recomienda utilizar una instancia de n8n alojada en un servidor disponible permanentemente.

## 7. Pruebas realizadas

Se han comprobado los siguientes escenarios:

- Detección de nuevas solicitudes.
- Envío correcto de correos electrónicos.
- Actualización del campo `notified_at`.
- Exclusión de solicitudes ya notificadas.
- Prevención de envíos duplicados en ejecuciones posteriores.
- Funcionamiento automático del workflow.

## 8. Posibles mejoras

- Gestión de errores durante el envío de correos.
- Reintentos automáticos ante fallos temporales.
- Registro de errores y ejecuciones.
- Supervisión del estado de las notificaciones.
- Despliegue de n8n en un servidor permanente.

## 9. Workflow exportado

El workflow está disponible en el repositorio:

`n8n/BizFlow-Nueva-Solicitud.json`

Se puede importar desde n8n para consultar o reutilizar la automatización. Será necesario configurar las credenciales propias de PostgreSQL y Gmail.

## Correos de citas

El envío de correos de citas, avisos a clientes y recordatorios usa un workflow distinto, descrito en `docs/n8n-citas.md`. Este workflow («Nueva solicitud») no ha cambiado.
