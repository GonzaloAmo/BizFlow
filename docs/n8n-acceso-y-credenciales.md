# n8n: acceso, credenciales y rotación (M-07)

Implementado en `docs/sql/16-n8n-and-ai-hardening.sql`. Complementa `docs/n8n-citas.md`.

> Todo lo que sigue se hace **en tu Supabase y en tu n8n, con tus credenciales**. No envíes contraseñas ni claves a nadie (tampoco a una IA). Nada de esto se ha probado contra tu proyecto real: solo en PostgreSQL local.

## 1. Qué credencial usa n8n y qué puede hacer

| Workflow | Credencial | Permisos |
|---|---|---|
| «BizFlow - Correos de citas» (`n8n/BizFlow-Correos-de-Citas.json`) | Postgres con el rol **`bizflow_n8n`** (o el que registres, §4) | Solo `EXECUTE` sobre `claim_email_outbox(integer, text)` y `mark_email_outbox(bigint, boolean, text)`. **No lee ni escribe ninguna tabla**, no ejecuta funciones de reservas, IA ni administración, no puede crear correos ni enlaces a su antojo, y no puede cambiar la URL pública. |
| Gmail (nodo «Enviar correo») | OAuth2 de la cuenta de envío | Enviar correo. Se configura solo en n8n. |
| «Nueva solicitud» (`n8n/BizFlow-Nueva-Solicitud.json`) | **Ya no es necesario.** Leía la tabla `requests` de todas las clínicas con un usuario privilegiado y enviaba todo a un único correo. | Desde la 16, el aviso de nueva solicitud se encola (`clinic_new_request`) y lo envía el workflow de citas al **correo de avisos de cada clínica**, sin el mensaje ni los datos de contacto. **Desactívalo** en n8n y retira la credencial Postgres privilegiada que usaba. |

**`service_role`** ya no puede reclamar ni marcar correos (nadie lo necesitaba). Solo lo usa la Edge Function `public-booking` para las funciones `public_*` de la reserva online; ese secreto lo inyecta Supabase en la función y nunca está en el frontend, en Git ni en n8n.

Los archivos exportados de n8n del repositorio no contienen credenciales (se comprueba en `tests/unit/n8n_correo.test.mjs`). Si exportas tus workflows, n8n no incluye los secretos, pero revisa que no queden URLs ni correos reales antes de compartirlos.

## 2. La URL de los enlaces la fija la plataforma

Antes, n8n pasaba la URL base de los enlaces de cancelación y verificación (`claim_email_outbox(10, 'https://…')`): quien tuviera la credencial podía generar enlaces hacia cualquier dominio. Ahora:

```sql
-- SQL Editor (propietario de la base de datos), una vez:
SELECT private.platform_set_public_base_url('https://citas.tudominio.es');
```

- Validación estricta: `https://` + dominio en minúsculas + ruta opcional; sin usuario, parámetros, fragmentos, `..`, espacios ni comillas; `http://` solo para `localhost`/`127.0.0.1` (pruebas). Se rechazan 19 variantes maliciosas en `tests/sql/t_block3.sql`.
- El workflow llama a `claim_email_outbox(10, NULL)`: la base de datos usa la URL configurada.
- Si alguien pasa otra URL, la llamada **falla sin reclamar nada** (error visible en n8n).
- Si no hay URL configurada, los correos siguen saliendo **sin** enlaces y los de verificación de reservas online se cancelan («Falta la URL pública de la plataforma»): configura la URL antes de activar la reserva online.
- El nodo «Preparar correo» vuelve a comprobar cada enlace: solo acepta la forma exacta `<base>/cancelar/<token de 43>` o `<base>/verificar/<token de 43>`.

Los enlaces siempre corresponden a la cita y la clínica de la fila de la cola (la cita se busca por id **y** clínica; la cola tiene una clave foránea compuesta). n8n no puede elegir la cita, la clínica ni el destinatario.

## 3. Aislamiento por clínica: límite y mitigación

**Límite de la arquitectura actual:** con un único n8n, una única credencial Postgres y una única cuenta de Gmail para todas las clínicas, **no hay aislamiento completo por clínica**: quien obtenga esa credencial (o acceso a ese n8n) puede, mientras no se revoque, reclamar los correos pendientes de todas las clínicas que use ese trabajador (destinatario, nombre del cliente, servicio, fecha, teléfono en los avisos internos) y obtener sus enlaces de cancelación. No puede leer tablas, crear correos, cambiar destinatarios ni la URL. Gmail, además, ve todo lo que envía.

**Mitigaciones aplicadas:**

1. **Trabajadores registrados** (`private.email_workers`): solo los roles registrados y habilitados pueden reclamar o marcar; un rol con `EXECUTE` concedido a mano pero no registrado es rechazado.
2. **Alcance por clínica opcional**: `SELECT private.platform_register_email_worker('bizflow_n8n_aurora', ARRAY['<id-clinica>']::uuid[]);` crea un rol que solo ve los correos de esas clínicas, y esas clínicas dejan de verse desde el trabajador global. Con un n8n (o al menos una credencial) y un Gmail por clínica se consigue aislamiento real. El alcance se decide por el **usuario de la conexión** (o el rol activado con `SET ROLE`, que un trabajador no puede usar para suplantar a otro).
3. **Interruptor inmediato**: `SELECT private.platform_set_email_worker_enabled('bizflow_n8n', false);` corta el acceso al instante aunque la contraseña siga siendo válida.
4. **Registro sin datos personales** (`private.email_worker_log`: trabajador, fecha, número de correos y de clínicas por reclamación; 180 días) y `last_claim_at` por trabajador para detectar usos anómalos.
5. **Límites por clínica** al enviar (A-01) y cola que solo entrega correos ya vencidos: una credencial robada no acelera envíos ni crea correos nuevos.

**Pendiente de verificar en Supabase:** que con el *pooler* (Supavisor) el usuario de la sesión que ve PostgreSQL es el rol de n8n. Compruébalo una vez ejecutando desde la credencial de n8n `select session_user, current_setting('role');`: debe devolver `bizflow_n8n` y `none`. En local se ha probado con conexiones reales (`tests/sql/t_m07_login.sh`).

## 4. Rotación de la contraseña sin corte

1. `SELECT private.platform_register_email_worker('bizflow_n8n_2');` (mismo alcance que el actual; para uno con alcance, pasa las mismas clínicas).
2. A mano, en el SQL Editor: `ALTER ROLE bizflow_n8n_2 WITH LOGIN PASSWORD '<contraseña-larga-y-aleatoria>';` (no la guardes en ningún archivo).
3. En n8n crea una credencial Postgres nueva con ese usuario y asígnala a los tres nodos Postgres. Los dos roles pueden trabajar a la vez sin duplicar envíos (`FOR UPDATE SKIP LOCKED` y cerrojo de reclamación; probado).
4. Comprueba en `private.email_worker_log` que reclama `bizflow_n8n_2`.
5. `SELECT private.platform_retire_email_worker('bizflow_n8n');` (le quita permisos, el login y lo saca del registro). Borra la credencial antigua en n8n.

En la siguiente rotación, vuelve a `bizflow_n8n` o usa `bizflow_n8n_3`. **Ante sospecha de filtración**: primero el interruptor (§3.3) y `ALTER ROLE <rol> NOLOGIN;`, después rota.

## 5. Conexión: SSL y red (configuración tuya, no verificada)

- En la credencial Postgres de n8n activa SSL (`require` como mínimo; `verify-full` con el certificado de Supabase si tu n8n lo permite).
- En Supabase, *Database → Settings*: activa «Enforce SSL» y, si tu plan lo permite, restricciones de red para que solo la IP de tu n8n pueda conectarse a la base de datos.
- Contraseña larga y aleatoria, distinta de cualquier otra, guardada solo en el gestor de credenciales de n8n.
- No reutilices la credencial `postgres` ni la clave `service_role` en n8n.

## 6. Pruebas

`tests/sql/t_block3.sql` (sección M-07), `tests/sql/t_m07_login.sh` (conexiones reales con los roles), `tests/sql/t_migrate16.sh`, `tests/unit/n8n_correo.test.mjs` y E2E `t8.py`. Sin n8n real, Gmail real ni Supabase real.
