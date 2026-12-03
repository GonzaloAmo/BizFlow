# Revisión de los hallazgos bajos B-01 … B-12

Fecha: 3 de diciembre de 2026. Revisión sobre el código y la documentación **actuales** (migraciones 01–16 y bloques de seguridad 1–3), no sobre la auditoría original. Cada hallazgo se ha **reproducido primero** con una prueba automatizada sobre el código anterior a esta revisión y después se ha comprobado la corrección con la misma prueba. Todo en local (PostgreSQL 16, PostgREST, Chromium); nada contra Supabase, Gmail, n8n ni Gemini reales.

Correcciones nuevas: `docs/sql/17-low-findings.sql` (idempotente; después de 16), `docs/sql/12-stats-export-storage.sql` (B-09), `supabase/functions/_shared/input.ts` y `public-booking/index.ts` (B-02, B-03), `src/lib/branding.ts` y `PublicBookingView.vue` (B-08), `index.html` y `public/_headers` (B-12), y documentación (B-12).

## Resumen

| ID | Estado final | Cambio | Prueba |
|---|---|---|---|
| B-01 | **Resuelto** | Token de cancelación válido solo hasta que empieza la cita (SQL 17) | `t_block4.sql`, E2E `t9.py` |
| B-02 | **Resuelto** | Fechas y horas reales validadas en la Edge Function | `public_booking.test.mjs`, E2E `t9.py` |
| B-03 | **Resuelto** | Lectura del cuerpo con tope en streaming | `public_booking.test.mjs`, E2E `t9.py` |
| B-04 | **Resuelto indirectamente** (A-02) | Ninguno: el CAPTCHA verificado en servidor es la barrera; `elapsed_ms` sigue siendo una trampa blanda | `public_booking.test.mjs` (A-02) |
| B-05 | **Pendiente (aceptado)** | Ninguno: comportamiento documentado y fijado con prueba | `t_block4.sql` |
| B-06 | **Resuelto preventivamente** (no reproducible) | Bloqueo de candidatos en orden de id (SQL 17) | `t_block4_conc.sh` (24 reservas simultáneas) |
| B-07 | **Pendiente (aceptado)** | Ninguno; impacto acotado con prueba | `t_block4.sql` |
| B-08 | **Resuelto** | Solo imágenes de la carpeta propia del bucket (BD) y del proyecto propio (página pública) | `t_block4.sql`, `branding.test.mjs`, `t_migrate17.sh`, E2E `t9.py` |
| B-09 | **Parcialmente resuelto** | 12 ya no vuelve público un bucket privado; sin cuota de archivos por clínica | `t_block4_bucket.sh` |
| B-10 | **Resuelto** | Guardar horarios toma el mismo bloqueo por profesional que las citas (SQL 17) | `t_block4_conc.sh` (con dos sesiones reales) |
| B-11 | **Resuelto** | Solo el administrador borra solicitudes (SQL 17) | `t_block4.sql`, E2E `t9.py` |
| B-12 | **Resuelto** (a–d) / **parcial** (e) | Documentación corregida; `lang="es"`; política de *Referer*; cabeceras para el hosting. CSP y separación de origen, pendientes | `t_block4.sql` (B-12a, B-12b), E2E `t9.py` |

## Detalle

### B-01 · El enlace de cancelación seguía funcionando 30 días después de la cita
- **Estado antes:** pendiente. `private.appointment_by_token` (`docs/sql/10`, sin cambios en 14–16) aceptaba `expires_at > NOW() - 30 días`. **Reproducido:** dos días después de la cita, `public_cancel_info` devolvía clínica, servicio, profesional, fecha y teléfono de la clínica. Además, si la cita se adelantaba, un enlace antiguo caducaba con la hora vieja.
- **Riesgo:** quien obtenga un enlace antiguo (reenvío de correo, captura) ve datos de una cita pasada; contradice la documentación («caduca al empezar la cita»).
- **Corrección (17):** válido solo si `expires_at > NOW()` **y** la cita aún no ha empezado. La purga de tokens caducados ya existía desde M-06 (`run_retention`, enlaces de cancelación 30 días después de caducar; solo si se programa). La anonimización de un cliente (M-06) borra sus enlaces.
- **Prueba:** `t_block4.sql` (antes/después de la cita, cita adelantada, purga); E2E `t9.py` (la página `/cancelar/<token>` deja de mostrar la cita).

### B-02 · Fechas imposibles (31 de febrero)
- **Estado antes:** pendiente. **Reproducido:** `availability` con `2026-02-31` llegaba a la BD (500 en producción); peor, una **reserva** con `starts_at = 2026-02-31T10:00:00Z` era aceptada y JavaScript la convertía en el **3 de marzo** (reserva en un día distinto del pedido). También se aceptaban horas sin zona horaria (interpretadas en la zona del servidor).
- **Corrección:** `_shared/input.ts`: `isValidYmd` (fecha real del calendario) y `parseIsoInstant` (ISO 8601 completo, fecha real y zona `Z`/`±hh:mm` obligatoria). El formato que envía la app (el que devuelve la BD) sigue aceptándose.
- **Prueba:** 14 casos en `public_booking.test.mjs` (incl. 29 de febrero bisiesto/no bisiesto); E2E `t9.py` → 400.

### B-03 · Cuerpo leído entero antes de comprobar el tamaño
- **Estado antes:** pendiente. **Reproducido:** con un cuerpo sin `content-length` y sin fin, la función **se quedaba leyendo indefinidamente** (2 659 trozos en 3 s y sin respuesta).
- **Riesgo:** consumo de memoria/CPU de la Edge Function con peticiones anónimas.
- **Corrección:** `readBodyWithLimit` (lector en streaming que corta a los 4 KB) en `public-booking`; `analyze-request` ya lo hacía.
- **Prueba:** `public_booking.test.mjs` (flujo infinito → 413 tras <20 trozos); E2E `t9.py` (10 KB → 413).

### B-04 · `elapsed_ms` lo declara el cliente
- **Estado:** resuelto indirectamente por A-02. Sigue siendo cierto que un bot puede declarar cualquier valor, pero ya no es una barrera: toda reserva exige un CAPTCHA verificado en servidor (falla cerrado), y los límites por IP de confianza/clínica/correo se aplican después. **No se corrige** porque no hay forma de medir el tiempo de relleno en el servidor sin estado adicional, y no aporta seguridad real. Riesgo residual: ninguno adicional al de A-02.

### B-05 · Cambio de hora de otoño
- **Estado:** pendiente, **aceptado**. **Comprobado:** el 31-10-2027 la hora repetida 02:00–02:59 se ofrece una sola vez (la segunda pasada, CET); el 28-03-2027 no se ofrecen las horas inexistentes. Los huecos son instantes distintos y no se solapan.
- **Riesgo real:** una hora de madrugada un domingo al año; solo afecta a clínicas abiertas a esa hora y nunca produce dobles reservas.
- **Por qué no se corrige:** exigiría generar dos instantes por cada hora local ambigua en `availability_slots_mode` y en `slot_error`, con riesgo de regresión en toda la disponibilidad para un caso marginal. Prueba que fija el comportamiento: `t_block4.sql`.

### B-06 · Posible interbloqueo en la reserva «cualquiera disponible»
- **Estado antes:** teórico. Los bloqueos por profesional se tomaban en el orden de carga; dos sesiones solo podrían verlo en órdenes distintos si una tercera transacción confirmase cambios justo entre dos sentencias de una de ellas. **No reproducible de forma determinista**; 24 reservas simultáneas → sin interbloqueos ni dobles reservas (antes y después).
- **Corrección preventiva (17):** se bloquean todos los candidatos en orden de id antes de elegir. Con B-10, **todas** las funciones que toman varios bloqueos de profesional lo hacen en el mismo orden (las demás toman uno solo), así que no puede formarse un ciclo. Coste: en modo «cualquiera» las reservas simultáneas de una clínica se serializan (milisegundos).
- **Prueba:** `t_block4_conc.sh` (24 sesiones, 2 horas, 3 profesionales: 6 reservas, 0 errores, 0 dobles).

### B-07 · Pequeños oráculos de existencia
- **Estado:** pendiente, **aceptado**. Siguen existiendo: (1) la reserva online responde «ya tienes una reserva pendiente/varias reservas/una reserva a esa hora», lo que revela que un correo tiene citas en esa clínica; (2) `update_appointment`, `set_appointment_status`, `reassign_appointment` y `request_to_client` distinguen «no encontrada» de «sin permiso», y las tres de citas bloquean la fila (`FOR UPDATE`) antes de comprobar el rol.
- **Riesgo real:** (1) exige superar el CAPTCHA por intento y los límites por correo/clínica, y conocer el correo de la víctima; los mensajes son necesarios para que un cliente legítimo entienda por qué no puede reservar. (2) exige conocer el UUID aleatorio (122 bits) de una cita o solicitud de otra clínica, no expuesto por ninguna API; el bloqueo dura lo que la llamada fallida. Comprobado que otra clínica recibe 42501 y no ve ni cambia nada (`t_block4.sql`).
- **Por qué no se corrige ahora:** cambiar los mensajes empeora la experiencia sin ganancia real con el CAPTCHA; reordenar el bloqueo exige reescribir tres funciones largas de citas. Recomendado más adelante: comprobar el rol con una lectura sin bloqueo y unificar el error.

### B-08 · Logo y portada desde cualquier URL `https://`
- **Estado antes:** pendiente. **Reproducido:** el administrador podía guardar `https://tracker.example/pixel.png` o una imagen de la carpeta de **otra clínica**, y la página pública la cargaba (IP y navegador de los visitantes hacia un tercero).
- **Corrección:** (BD, 17) al guardar un valor nuevo, solo `https://<host>/storage/v1/object/public/clinic-branding/<id-de-SU-clínica>/<nombre>.png|jpg|jpeg|webp`; (página pública) solo se pintan imágenes cuyo origen es la `VITE_SUPABASE_URL` del propio proyecto, así que valores antiguos externos dejan de cargarse sin tocar los datos. La subida desde *Configuración* ya genera exactamente ese formato.
- **Prueba:** `t_block4.sql` (tercero, otra clínica, parámetros, propia, NULL, otros ajustes), `branding.test.mjs`, `t_migrate17.sh` (valor antiguo conservado y guardable sin cambios), E2E `t9.py` (la portada externa antigua ni se pinta ni se descarga).

### B-09 · Bucket `clinic-branding`
- **Estado antes:** pendiente. **Reproducido:** un bucket privado previo con ese nombre se volvía público al ejecutar 12.
- **Corrección:** 12 crea el bucket público, pero si ya existe solo ajusta tamaño y tipos y avisa si es privado (`t_block4_bucket.sh`).
- **Pendiente:** no hay cuota de archivos por clínica (2 MB por archivo, sin límite de número). Riesgo: un administrador puede ocupar almacenamiento. Mitigación actual: solo administradores, en su carpeta, PNG/JPG/WebP ≤ 2 MB, registro cerrado recomendado. Corregirlo bien requiere borrar las imágenes sustituidas (cada subida crea un archivo nuevo) antes de poner un tope; se deja para después de Supabase TEST, donde se puede verificar Storage real.

### B-10 · Horario guardado a la vez que se crea una cita
- **Estado antes:** pendiente. **Reproducido de forma determinista** con dos sesiones: mientras una guardaba un horario de solo mañanas (sin confirmar), la otra creaba una cita a las 18:00 contra el horario antiguo; al confirmar, la cita quedaba fuera de horario. Igual con el horario general de la clínica.
- **Corrección (17):** `replace_working_hours` toma el mismo bloqueo por profesional que crear/modificar/reasignar/reserva online (todos los profesionales de la clínica, en orden de id, si es el horario general). La cita concurrente espera y se valida contra el horario nuevo («Fuera del horario laboral…»).
- **Prueba:** `t_block4_conc.sh` (2 casos con sesiones reales).

### B-11 · Recepción podía borrar solicitudes
- **Estado antes:** pendiente. **Reproducido** (recepción borró una solicitud).
- **Corrección (17):** política `requests_delete` solo para administradores. La interfaz no tiene botón de borrar solicitudes, así que no cambia nada visible; recepción sigue viéndolas y cambiándolas. Es reversible si se decide lo contrario.
- **Prueba:** `t_block4.sql`, E2E `t9.py`.

### B-12 · Documentación, pruebas y hosting
- **(a) Compatibilidad del frontend antiguo:** la guía decía que dejaba de funcionar; **comprobado** que una solicitud sin `clinic_id` de un usuario con una sola clínica se asigna a su clínica. Guía corregida (`docs/migracion-y-despliegue.md` §1).
- **(b) Borrado de una clínica:** **comprobado** que `DELETE FROM clinics` con citas, clientes y correos funciona en cascada (en una subtransacción deshecha). Guía corregida (§7): borrar antes las citas no es imprescindible.
- **(c) `run_all.sh` sin `t_migrate.sh`:** ya estaba resuelto en el bloque 1; ahora incluye también las pruebas de migración 15, 16 y 17.
- **(d) `lang="en"` y título «bizflow»:** `index.html` → `lang="es"`, «BizFlow»; las páginas públicas ya fijaban su título.
- **(e) Cabeceras y mismo origen:** `index.html` fija `Referrer-Policy: strict-origin-when-cross-origin` (la ruta con el token nunca sale a otros dominios; no se usa `no-referrer` porque la documentación de Turnstile no aclara si lo necesita) y `public/_headers` añade `nosniff`, `X-Frame-Options: DENY` y `Permissions-Policy` en Netlify/Cloudflare Pages. **Pendiente:** CSP (hay que probarla con Supabase y Turnstile en tu dominio, primero en modo *Report-Only*) y servir las páginas públicas en un subdominio distinto del panel (decisión de despliegue). Riesgo residual bajo: todo el texto se escapa (Vue, sin `v-html`).

## Compatibilidad comprobada

SQL completo (01–17) e idempotencia de 15, 16 y 17 sobre datos antiguos; aislamiento entre dos clínicas; concurrencia (recordatorios M-02, reservas y horarios); A-01/A-02/M-01/M-04 (`t_security.sql`, unitarias, E2E t5), M-02/M-03/M-05/M-06 (`t_block2.sql`, t7), M-07/M-08 (`t_block3.sql`, `t_m07_login.sh`, t8), C1/C2 (`analyze_request.test.mjs`, t6, t8); `npm run build`; búsqueda de secretos en el árbol. Resultados en `IMPLEMENTATION_STATUS.md`.
