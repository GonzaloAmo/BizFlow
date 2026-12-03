# Pruebas

Qué se ha probado de verdad, con qué método y qué **no** se ha probado. Los scripts están en `tests/` (ver `tests/README.md` para ejecutarlos).

## Método

Las pruebas se hicieron en un entorno local **simulado**, no en tu Supabase:

- PostgreSQL 16 local con un esquema `auth` y roles (`anon`, `authenticated`, `service_role`) simulados.
- El binario real de **PostgREST** delante de esa base de datos (muy parecido a la API REST de Supabase, pero no idéntico).
- Una pasarela Node que firma JWT de prueba (HS256) y ejecuta el código real de `supabase/functions/public-booking/index.ts` (la función `createHandler`) en Node, no en Deno.
- La aplicación real (Vite) en **Chromium con Playwright**.

## Pruebas SQL (`tests/sql`)

Se aplican todos los scripts 07–16 sobre una base con datos de las versiones anteriores y se comprueba: migración de solicitudes existentes, RLS entre dos clínicas, permisos de `anon`/`authenticated`, creación/edición/cancelación/reasignación de citas, solapes, horarios, descansos, ausencias, margen entre citas, antelación mínima/máxima, estadísticas, cola de correos y reintentos, recordatorios (solo confirmadas y >24 h), tokens de cancelación, reservas públicas y límites, reemplazo de horarios y políticas de Storage (con un `storage` simulado).

## Pruebas de extremo a extremo (`tests/e2e`)

Seis guiones (`t1`–`t6`) manejan la aplicación real en Chromium contra PostgREST y comprueban, entre otras cosas: bienvenida/creación de clínica, navegación, servicios y profesionales (validaciones y duplicados), horarios y descansos, ajustes, crear/editar/cambiar estado/reasignar/cancelar citas y liberación del hueco, margen entre citas, rechazo de solape/fuera de horario/descanso/vacaciones, `INSERT` directo denegado, ausencias con aviso de citas afectadas (no se borran), vistas día/semana/mes, filtro por profesional, creación desde un hueco y desde una solicitud, clientes (búsqueda, ficha, correo duplicado), estadísticas frente a la base de datos, notificaciones, reserva pública (flujo completo), cancelación por enlace seguro (token no guardado en claro), *honeypot*, límites de uso, identificadores inválidos o de otra clínica, reservas simultáneas al mismo hueco (nunca dos), aislamiento entre clínicas y denegación a `anon` de las funciones privilegiadas, y la ruta de RLS de `analyze-request`.

Resultados finales de la última ejecución completa: ver `IMPLEMENTATION_STATUS.md`.

## Regresión de la auditoría (A-01, A-02, M-01, M-04)

- `tests/sql/t_security.sql` (74 comprobaciones, PostgreSQL local): envío deshabilitado por defecto; ni el admin, ni `service_role` (aun con la marca de plataforma), ni `bizflow_n8n` pueden habilitarlo; operación de plataforma auditada; límites por hora, día, cita y destinatario (alias de Gmail incluidos) al encolar y al reclamar, con recordatorios; bloqueo al deshabilitar; reserva online sin verificar = un solo correo y ninguna notificación; enlace `/verificar/<token>` (solo hash en BD); verificación idempotente y con historial; caducidad que libera el hueco, conserva historial (actor `system`) y no envía correos; reapertura por la clínica; tope por clínica que solo cuenta activas; permisos de las funciones nuevas; una reserva **ya verificada** con el plazo vencido no caduca, sigue ocupando su hueco y nadie (ni la reserva pública ni la clínica) puede reservar encima; una reserva sin verificar que la clínica confirma y devuelve a pendiente no caduca, y el cliente aún puede confirmarla con su enlace sin repetir avisos; `claim_email_outbox` como `bizflow_n8n` caduca reservas sin errores de permisos; 41 vectores de correo válidos y maliciosos.
- `tests/unit` (Node, 49 comprobaciones): la misma batería de correos en SQL, Edge Function, frontend y nodo de n8n; manejador real de `public-booking` (CAPTCHA obligatorio y verificado en servidor, falla cerrado sin secreto o si el verificador falla, verificador Turnstile contra respuestas simuladas de Cloudflare, IP solo desde la cabecera de confianza, rotar `x-forwarded-for`/`cf-connecting-ip` no elude el límite, alias de correo, tokens de verificación; CAPTCHAs falsos no agotan cupos compartidos; tokens inventados no bloquean la verificación de un token real); código real del nodo «Preparar correo» con destinatarios maliciosos.
- E2E (t2, t5): avisos de correo deshabilitado en la interfaz, el admin no puede habilitarlo por la API, reserva con widget Turnstile **simulado** (el script de Cloudflare se sustituye en el navegador por uno falso que entrega un token de pruebas que solo acepta el verificador falso del entorno), verificación por enlace, caducidad que libera el hueco, CAPTCHA ausente o falso rechazado, correos maliciosos rechazados.

## Regresión del segundo bloque (M-02, M-03, M-05, M-06)

- `tests/sql/t_block2.sql` (77 comprobaciones): **M-02** confirmada→pendiente→confirmada, confirmada→cancelada→confirmada, cambio de hora y vuelta a la hora original, cambio de profesional, 12 cambios seguidos (un único recordatorio vivo, de la revisión actual, sin claves repetidas), cambiar solo notas no reprograma, la revisión no se puede fijar a mano, al enviar se descarta la revisión antigua, una hora llena no pierde recordatorios y el tope de envío se respeta; **M-03** servicio desactivado, vínculo profesional–servicio eliminado, servicio borrado, profesional desactivado (mover, reabrir, reasignar, con y sin disponibilidad) y reglas intactas para citas nuevas y reserva pública; **M-06** efectos de la anonimización (búsqueda del nombre, teléfono, correo y notas en todas las tablas), estadísticas iguales, permisos (recepción, admin de otra clínica, `anon`, `authenticated`), conservación, eliminación solo sin citas, plazos por defecto, tarea de retención y anonimización por inactividad solo si está configurada y respetando la conservación y la otra clínica.
- `tests/sql/t_concurrency.sh`: 30 recordatorios reclamados por 6 sesiones a la vez y cambios de estado concurrentes con reclamaciones → ningún envío duplicado ni de revisión antigua (M-02, caso 5).
- `tests/sql/t_migrate15.sh`: la 15 sobre datos creados con 01–14 (citas, clientes, recordatorio antiguo), aplicada dos veces; recordatorios antiguos válidos y sustituidos al reprogramar; ajustes por defecto; aislamiento de la retención.
- `tests/unit/pagination.test.mjs` (9): 2500 filas con máximo de 1000 por respuesta, servidor con máximo menor que la página, página exacta, sin filas, sin recuento, filas repetidas entre páginas, error a mitad y tope de seguridad (se marca incompleto, nunca en silencio).
- `tests/e2e/t7.py` (27): 1176 citas en una semana (una petición devuelve 1000; la aplicación muestra todas en día, semana, mes y con filtro de profesional), edición en la interfaz de una cita con el servicio desactivado, anonimización desde la ficha y plazos de conservación en *Configuración → Datos*.

## Regresión del tercer bloque (M-07, M-08)

- `tests/sql/t_block3.sql` (61 comprobaciones): **M-07** validación de la URL pública (19 variantes maliciosas rechazadas), solo la plataforma la cambia (ni admin, ni `service_role`, ni n8n), una URL distinta hace fallar la reclamación sin reclamar ni crear enlaces, `service_role`/usuarios/`anon` sin acceso a la cola, n8n sin acceso a tablas ni a otras funciones, FK compuesta cola–cita, registro de trabajadores (nombres y roles privilegiados rechazados), trabajador con alcance por clínica frente al global (cada uno solo ve y marca lo suyo), enlaces siempre de la cita y clínica de la fila y con la URL de la plataforma, registro sin datos personales, interruptor, rol con permiso pero sin registrar, rotación con dos roles sin duplicados y retirada; avisos de nueva solicitud por la cola (sin mensaje ni contacto, solo si el correo está habilitado, anonimización); **M-08** dos usuarios de la misma clínica comparten la cuota, otra clínica no se ve afectada ni puede gastar cuota ajena, segunda barrera por usuario, mismo análisis a la vez, interruptor (solo admin de la propia clínica), límites protegidos frente a admin y `service_role`, función antigua compatible, estado de uso aislado, `anon` sin acceso.
- `tests/sql/t_m07_login.sh` (8): conexiones **reales** con los roles de n8n (sin `SET ROLE`): alcance por clínica, URL ajena rechazada, no puede suplantar a otro rol, interruptor.
- `tests/sql/t_migrate16.sh` (11): la 16 sobre datos de 01–15, aplicada dos veces; sin URL configurada los correos siguen saliendo sin enlaces; compatibilidad de la cuota antigua.
- `tests/unit/analyze_request.test.mjs` (33): manejador real de `analyze-request` con Supabase y Gemini simulados: C1/C2, lo que llega a Gemini (sin nombre, correo, teléfono ni DNI; `store:false`), códigos de cuota sin llamar a Gemini, fallo cerrado y vectores de minimización. `tests/unit/n8n_correo.test.mjs` (25): forma exacta de los enlaces, plantilla de nueva solicitud, workflow exportado sin URL ni credenciales.
- `tests/e2e/t8.py` (21): análisis desde la interfaz con un Gemini simulado en la pasarela de pruebas, cuota compartida por admin y recepción, aislamiento entre clínicas, caché, interruptor desde *Configuración → Datos* y botón desactivado, límite no editable por el admin; `service_role` sin acceso a la cola por la API, URL ajena rechazada, aviso de nueva solicitud.

## Revisión de hallazgos bajos (B-01 … B-12)

- `tests/sql/t_block4.sql` (23): B-01 (enlace caducado tras la cita, cita adelantada, purga), B-05 (cambio de hora fijado), B-07 (impacto acotado entre clínicas), B-08 (URL de terceros, de otra clínica, con parámetros; propia; NULL), B-11 (recepción y otra clínica no borran solicitudes; admin sí), B-12a (frontend antiguo) y B-12b (borrado en cascada de una clínica, deshecho).
- `tests/sql/t_block4_conc.sh` (5): B-10 con dos sesiones reales (horario del profesional y general) y B-06 con 24 reservas «cualquiera» simultáneas.
- `tests/sql/t_block4_bucket.sh` (1): B-09. `tests/sql/t_migrate17.sh` (6): 17 sobre datos de 01–16, dos veces.
- `tests/unit/public_booking.test.mjs` (+15): B-02 fechas imposibles y B-03 cuerpo infinito. `tests/unit/branding.test.mjs` (13): B-08 en la página pública.
- `tests/e2e/t9.py` (15): B-01, B-02, B-03, B-08, B-11 y B-12 en la aplicación real.

## Permisos por defecto de Supabase (migración 18)

`tests/sql/pre.sql` simula los privilegios por defecto del esquema `public` de Supabase (`GRANT ALL` en tablas, secuencias y funciones que crea `postgres` para `anon`, `authenticated` y `service_role`), así que **todas** las pruebas SQL y E2E se ejecutan con los permisos que tendría un proyecto real. `tests/sql/t_grants.sh` (46 en PostgreSQL 15/16, 47 en 17): reproduce el hallazgo con 01–17 (privilegios efectivos con `has_table_privilege`, incluido `MAINTAIN` en 17, y las seis secuencias), aplica 18 dos veces sobre datos existentes y sobre una base ya corregida a mano como TEST, comprueba que `anon` no conserva nada, que `authenticated` conserva `SELECT/INSERT/UPDATE/DELETE` y pierde `TRUNCATE/TRIGGER/REFERENCES/MAINTAIN`, que las secuencias quedan sin permisos para ambos, que RLS, `service_role`, funciones y el resto de tablas no cambian, que el bloque de comprobación falla (y deshace) si queda un permiso heredado de `PUBLIC` o falta uno necesario, y prueba las operaciones de solicitudes y análisis (crear, leer, cambiar estado, *upsert* del análisis como `analyze-request`, convertir en cliente, borrar) con dos clínicas, recepción y `anon`. Se ha ejecutado en PostgreSQL 15.20, 16.15 y 17.12.

`tests/sql/t_grants_casos.sh` (33 en PostgreSQL 15/16, 35 en 17): casos límite del bloque de comprobación de la 18 sobre una base equivalente a Supabase TEST (01–17, datos y el `REVOKE` manual): permisos concedidos a `PUBLIC` (de tabla, de columna, de secuencia y `MAINTAIN`), heredados de otros roles (incluido `REFERENCES` de columna solo para `authenticated`), concedidos por otro concedente, de columna explícitos (que el `REVOKE` de tabla elimina) y la falta de un permiso necesario. En cada caso de error comprueba que la migración aborta y **no deja nada aplicado**, con `ON_ERROR_STOP`, sin él y enviando todo el script en una sola petición, como un editor SQL.

## Qué NO está probado

- Tu proyecto real de Supabase (Auth real, políticas aplicadas sobre tus datos, Storage real, subida de logos/portadas).
- La Edge Function ejecutándose en Deno dentro de Supabase (solo su manejador en Node) y el reenvío real de IP (`x-forwarded-for`).
- Gemini / `analyze-request` con la API real (el manejador real se probó con Gemini simulado), ni los términos de tratamiento de datos de Google.
- El workflow de n8n completo, Gmail y la entrega real de correos, ni la conexión con el rol `bizflow_n8n` mediante el *pooler* de Supabase (en particular, qué `session_user` ve PostgreSQL a través del pooler), SSL ni restricciones de red.
- Cloudflare Turnstile real (widget y `siteverify`), la cabecera de IP que recibe realmente la Edge Function, `pg_cron` real (caducidad y `run_retention`), el `max_rows` de tu proyecto y la opción de Supabase Auth que desactiva el registro.
- El procedimiento de borrado de clínica (apartado 7 de `docs/migracion-y-despliegue.md`).
- Navegadores distintos de Chromium; móvil real (solo se comprobó que no hay desbordamiento horizontal; el calendario tiene scroll).
- Carga/concurrencia a escala real, accesibilidad con lector de pantalla, ni auditoría de seguridad externa.

## Nota sobre secretos de prueba

`tests/e2e` contiene un secreto JWT **ficticio** (`e2e-test-secret-…`) usado solo para firmar tokens contra la base de datos local de pruebas. No corresponde a ningún servicio real; un escáner de secretos puede señalarlo.
