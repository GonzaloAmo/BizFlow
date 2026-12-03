# Análisis con IA (Gemini): datos, privacidad y cuotas (M-08)

Implementado en `supabase/functions/analyze-request/index.ts`, `supabase/functions/_shared/ai_privacy.ts` y `docs/sql/16-n8n-and-ai-hardening.sql`. Complementa `docs/security-analyze-request.md` (C1/C2, que se mantienen).

> **No es asesoramiento legal ni garantiza el cumplimiento del RGPD.** Este documento describe qué hace el sistema; no afirma que exista una base jurídica para el tratamiento ni un contrato con Google.

## 1. Seguridad técnica

- **Autenticación (C1):** la función valida el token del usuario con Supabase Auth; sin usuario válido, 401. Se despliega con `verify_jwt = false` porque la validación se hace dentro.
- **Autorización (C2):** el navegador solo envía `request_id`. La solicitud se lee **con la identidad del usuario** (RLS: admin o recepción de su clínica); si es de otra clínica, 404. No se usa `service_role`.
- **Entrada y salida:** body ≤ 2 KB, mensaje 3–3000 caracteres, servicio ≤ 100; timeout de 25 s; máximo 2048 tokens de salida; la respuesta de Gemini se valida (JSON, prioridad permitida, longitudes) antes de guardarla.
- **Inyección:** el mensaje va delimitado como datos y no puede cerrar la etiqueta delimitadora.
- **Secretos:** `GEMINI_API_KEY` solo existe como secreto de la Edge Function. Nunca en el frontend, Git ni n8n.
- **Fallo cerrado:** si la función de cuota no existe o falla, no se llama a Gemini (500).

## 2. Minimización de datos

**Se envía a Gemini:** el servicio solicitado y el mensaje de la solicitud, con correos, teléfonos, DNI/NIE, IBAN, números largos (tarjetas) y enlaces sustituidos por marcadores (`[correo]`, `[teléfono]`, `[documento]`, `[cuenta]`, `[número]`, `[enlace]`).

**No se envía:** nombre ni apellidos (ya no se leen siquiera), correo y teléfono de la solicitud, ids, clínica, citas, clientes, notas, historial ni datos de otras solicitudes.

**Límite honesto:** la sustitución es por patrones. El mensaje es precisamente lo que se analiza y puede contener **datos de salud u otros datos personales escritos con palabras** («me operaron de la rodilla», «soy la mujer de…»), que **sí se envían**. La única forma de no enviar nada es desactivar la IA en la clínica (§4).

**Configuración de privacidad de la llamada:** API `generativelanguage.googleapis.com/v1beta/interactions`, modelo `gemini-3-flash-preview`, `store: false` (parámetro de la API Interactions para que la interacción no quede almacenada para recuperarla después; su alcance exacto según la documentación de Google no se ha verificado aquí). `store: false` **no** determina por sí solo cómo trata Google los datos (registro, revisión, uso para mejorar sus productos, ubicación del tratamiento): eso depende de los términos del servicio de la API que se apliquen a tu cuenta y nivel de uso, y no se ha verificado aquí.

El análisis guardado (`request_analyses`) contiene un resumen generado por la IA; se borra si se anonimiza o elimina al cliente (M-06).

## 3. Control de costes

| Barrera | Valor | Quién lo cambia |
|---|---|---|
| Cuota por **clínica** (todas sus cuentas juntas) | 100 análisis/24 h y 10/minuto por defecto | Solo la plataforma: `SELECT private.platform_set_clinic_ai('<id-clinica>', <por día>, <por minuto>);`. Ni el administrador de la clínica ni `service_role` pueden cambiarlos (guardia en la base de datos). |
| Cuota por **usuario** (segunda barrera) | 5/minuto y 30/24 h | Fija en SQL. |
| Mismo análisis pedido a la vez | El segundo en 30 s se rechaza (409) | — |
| Análisis ya guardado | Se devuelve sin Gemini ni cuota | — |

- La clínica se obtiene **de la solicitud en la base de datos**, nunca de un parámetro: un usuario no puede gastar la cuota de otra clínica, y varios usuarios de la misma clínica no pueden sumar cuotas combinando cuentas (serialización por clínica, probado con admin + recepción).
- La función antigua `consume_ai_quota()` (por si queda desplegada una versión anterior de `analyze-request`) también aplica la cuota y el interruptor de la clínica.
- La pantalla *Configuración → Datos* muestra el consumo del día (`ai_usage_status`).
- Pendiente fuera del código: fija también un **presupuesto/alerta de gasto en Google Cloud** para la clave de Gemini (protege si la clave se filtra).

## 4. Desactivar la IA por clínica

*Configuración → Datos → «Permitir el análisis con IA en esta clínica»* (solo administrador). Desactivada: el botón «Analizar con IA» queda deshabilitado y la función responde 403 sin llamar a Gemini. Los análisis ya guardados siguen visibles. Por defecto está **activada** en todas las clínicas para no cambiar el comportamiento existente; desactivarla es decisión de cada clínica.

## 5. Requisitos legales (no decididos aquí)

No se ha verificado ni se afirma nada de lo siguiente; son cuestiones a revisar con un asesor o DPD antes de usar la IA con datos reales:

- base jurídica para enviar a un proveedor externo el contenido de las solicitudes, y si puede contener categorías especiales de datos (salud);
- contrato de encargado del tratamiento / términos de tratamiento de datos con Google para la API usada, y transferencias internacionales;
- información a los interesados (aviso en el formulario de solicitud y en la política de privacidad);
- registro de actividades de tratamiento y, si procede, evaluación de impacto.

Mientras no estén resueltas, la opción técnica más prudente es **desactivar la IA** en las clínicas que traten datos de salud.

## 6. Pruebas

`tests/sql/t_block3.sql` (sección M-08: dos usuarios de la misma clínica, aislamiento entre clínicas, por usuario, mismo análisis a la vez, interruptor, límites protegidos, función antigua), `tests/unit/analyze_request.test.mjs` (manejador real con Supabase y Gemini simulados: C1/C2, minimización, códigos de cuota, fallo cerrado), E2E `t8.py` (interfaz y API con un Gemini simulado en la pasarela de pruebas). **No se ha llamado a la API real de Gemini.**
