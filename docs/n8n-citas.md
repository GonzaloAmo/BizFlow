# n8n: correos de citas

Workflow: `n8n/BizFlow-Correos-de-Citas.json` (nombre «BizFlow - Correos de citas»). Desde la migración 16 también envía los avisos de **nueva solicitud** a cada clínica (tipo `clinic_new_request`), por lo que el workflow antiguo «Nueva solicitud» (`n8n/BizFlow-Nueva-Solicitud.json`) ya no es necesario y debe desactivarse. Acceso, credenciales, alcance por clínica y rotación: `docs/n8n-acceso-y-credenciales.md`.

```text
Cada minuto → Reclamar correos (Postgres) → Preparar correo (Code) → Enviar correo (Gmail)
                                                                   ├─ éxito → Marcar enviado
                                                                   └─ error → Marcar error (se reintenta)
```

- **Reclamar correos:** `SELECT id, kind, to_email, payload FROM public.claim_email_outbox(10, NULL)`. La URL de los enlaces la fija la plataforma en la base de datos (M-07); si se pasa otra, la llamada falla. Marca hasta 10 correos como «enviando» (con `FOR UPDATE SKIP LOCKED`, así dos ejecuciones no envían el mismo), genera el enlace de cancelación del cliente y descarta recordatorios ya no válidos.
- **Preparar correo:** nodo *Code* que arma asunto y HTML por tipo (`clinic_*`, `client_*`, incluido `client_verify` con el botón «Confirmar mi reserva»). **Todo dato se escapa** antes de insertarlo en el HTML, solo se aceptan enlaces `http(s)` y el destinatario debe ser **una sola dirección válida** (si no, se deja vacío y el envío falla y queda registrado).
- **Seguridad (A-01):** `claim_email_outbox` solo entrega correos de clínicas con el envío habilitado por la plataforma y respeta sus límites por hora y día (lo que excede se aplaza 15 minutos); los de clínicas deshabilitadas o con destinatarios no válidos pasan a `blocked`. Además caduca las reservas online no verificadas. Ver `docs/seguridad-correo-y-reservas.md`.
- **Enviar correo:** Gmail. Si falla, la salida de error marca el envío como fallido y se reintenta (5, 10, 15… minutos; tras 5 intentos pasa a `failed`). Un envío «colgado» más de 15 minutos se recupera solo.
- **Marcar enviado:** `mark_email_outbox(id, true)` y vacía el payload.

## Qué debes configurar tú (no hay credenciales en el archivo)

> **Aviso:** estos pasos se hacen en TU n8n y en TU Supabase, con TUS credenciales. No me envíes contraseñas ni claves.

1. **Rol de base de datos con privilegios mínimos.** Ejecuta `docs/sql/13-n8n-role.sql` en el SQL Editor (crea `bizflow_n8n` sin login). Después, **tú** defines la contraseña con una sentencia como esta (cambia el texto entre `< >` por una contraseña larga y aleatoria; no la guardes en el repositorio):
   `ALTER ROLE bizflow_n8n WITH LOGIN PASSWORD '<contraseña-larga-y-aleatoria>';`
   Este rol solo puede ejecutar `claim_email_outbox` y `mark_email_outbox`; no puede leer ninguna tabla. Tras la 16 queda registrado como trabajador global; puedes crear roles con alcance por clínica y rotar sin corte (`docs/n8n-acceso-y-credenciales.md`).
2. **Credencial Postgres en n8n** (Credentials → New → Postgres): host/puerto/base de datos de tu proyecto Supabase (Settings → Database → Connection), usuario `bizflow_n8n` (en el *pooler* de Supabase el usuario se escribe `bizflow_n8n.<ref-del-proyecto>`) y la contraseña del paso anterior. Activa SSL. Asígnala a los tres nodos Postgres.
3. **Credencial Gmail** (OAuth2) en el nodo «Enviar correo». Puedes reutilizar la del workflow existente.
4. **URL pública (M-07):** ya no se escribe en n8n. En el SQL Editor: `SELECT private.platform_set_public_base_url('https://tu-dominio');` (https, sin barra final ni parámetros). Es la base de los enlaces de cancelación (`<URL>/cancelar/<token>`) y de verificación (`<URL>/verificar/<token>`). Si importaste una versión anterior del workflow que pasa una URL en la consulta, cámbiala por `NULL` o vuelve a importarlo.
5. **Importa y activa** el workflow. Probar primero con una cita de prueba: crea una cita confirmada con un cliente con tu propio correo.
6. Habilita el envío de correos de tu clínica con la operación de plataforma (`docs/seguridad-correo-y-reservas.md`, apartado 3): sin ella no se encola ningún correo.
7. En *Configuración → Citas y avisos* de BizFlow, rellena «Correo para avisos de citas» (clínica) y marca «Enviar correos a los clientes» si quieres los avisos al cliente.

## Notas

- Límite práctico: 10 correos por minuto por ejecución (ajustable en la consulta, máximo 50). Gmail tiene sus propias cuotas diarias.
- Si n8n está apagado, los correos quedan en cola y se envían al volver. Los recordatorios que ya no tengan sentido se descartan.
- Revocar al instante: `SELECT private.platform_set_email_worker_enabled('bizflow_n8n', false);` y `ALTER ROLE bizflow_n8n NOLOGIN;`. Rotación sin corte: `docs/n8n-acceso-y-credenciales.md` §4.
- **Pruebas:** el código del nodo «Preparar correo» se ha probado con payloads reales (incluidos intentos de inyección HTML). **No se ha probado el workflow completo en un n8n real, ni Gmail, ni la conexión Postgres con el rol `bizflow_n8n`.**
