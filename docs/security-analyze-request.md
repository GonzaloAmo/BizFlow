# Seguridad de la Edge Function `analyze-request`

Documenta las medidas de autenticación (C1) y de protección frente a abuso y costes (C2) de la función de análisis con IA.

## 1. Flujo

```
Navegador  ──  { request_id }  ──▶  analyze-request
                                      1. Valida el token (auth.getUser)         → 401
                                      2. Valida tamaño y formato del body       → 400 / 413
                                      3. Lee la solicitud con la identidad
                                         del usuario (RLS) y comprueba que
                                         es suya                                → 404
                                      4. ¿Ya hay análisis guardado?             → lo devuelve (sin Gemini ni cuota)
                                      5. Consume cuota (consume_ai_quota)       → 429
                                      6. Gemini (timeout 25 s, 2048 tokens)     → 502 / 504
                                      7. Valida la salida y la guarda en
                                         request_analyses con el user_id
                                         del token
```

El navegador solo envía el `request_id`. El nombre, el servicio y el mensaje se leen de la base de datos y el `user_id` sale del token, así que ninguno de esos datos puede falsearse desde el cliente.

## 2. C1: autenticación y decisión sobre `verify_jwt`

**Decisión: `verify_jwt` se mantiene en `false`, y la autenticación se hace dentro de la función.**

- Con `verify_jwt = true` el gateway solo comprueba que el token sea un JWT firmado por el proyecto. La *anon key* heredada es un JWT válido y público, así que pasaría esa comprobación y cualquiera podría llamar a la función. No cumple el requisito de que la anon key no sea suficiente.
- Las claves nuevas (`sb_publishable_…`) no son JWT, por lo que la verificación del gateway no encaja con ellas.
- Dentro de la función, `auth.getUser(token)` consulta a Supabase Auth: la anon/publishable key no representa a ningún usuario y se rechaza con 401. También se rechazan usuarios anónimos.
- La validación es lo primero que hace la función, antes de leer el body, consultar la base de datos o contactar con Gemini.

Contrapartida: el gateway ya no descarta las peticiones sin token antes de ejecutar la función, de modo que esas peticiones consumen una invocación. El coste es mínimo (se responden con 401 al instante, sin llamar a Gemini ni a la base de datos).

La función usa `SUPABASE_URL` y `SUPABASE_ANON_KEY`, que Supabase inyecta en las Edge Functions. No se añade ninguna clave al código ni al frontend. Si tu proyecto no inyecta `SUPABASE_ANON_KEY`, define el secreto `BIZFLOW_SUPABASE_KEY` con la clave publishable (ver el apartado 5).

## 3. C2: protección frente a abuso y costes

| Medida | Detalle |
|---|---|
| Tamaño del body | Máximo 2 KB, comprobado por `Content-Length` y también leyendo el stream (413). |
| Campos | `request_id` debe ser un UUID. Los datos de la solicitud se validan al leerlos: mensaje de 3 a 3000 caracteres, servicio de hasta 100 y nombre recortado a 80. |
| Timeout | 25 s con `AbortController` hacia Gemini (504). |
| Salida de Gemini | `generation_config.max_output_tokens = 2048`. La respuesta se valida: tipos, prioridad `Baja`/`Media`/`Alta` y longitudes máximas. Si no es válida, se devuelve 502 y no se guarda. |
| Análisis ya guardado | Se devuelve sin llamar a Gemini y sin consumir cuota. |
| Cuota | **Desde la migración 16 (M-08): por clínica** (100/día y 10/min por defecto, solo la plataforma los cambia) **y por usuario** (5/min, 30/día), con interruptor de IA por clínica (`consume_ai_quota_for_request`). 429/403/409 según el caso. Si la cuota falla o no existe, la función deniega la petición (*fail closed*). Ver `docs/ia-y-privacidad.md`. |
| Prompt | Los datos del cliente van entre `<datos_cliente>` y se indica a la IA que no son instrucciones. Reduce la prompt injection, pero no la elimina. |

### Cuota: propuesta y razón

Se usa una tabla `ai_usage` y una función SQL `consume_ai_quota()` (`docs/sql/06-ai-usage-quota.sql`):

- Contar filas de `request_analyses` no sirve, porque el usuario puede borrar sus propios análisis y reiniciar el contador.
- `ai_usage` no tiene policies ni GRANT para los roles de la API, y solo la escribe la función `SECURITY DEFINER`, que usa `auth.uid()` del token. Un usuario no puede leerla, modificarla ni consumir la cuota de otro.
- Un bloqueo `pg_advisory_xact_lock` por usuario evita que las llamadas en paralelo superen el límite.
- Es la solución más sencilla que no puede saltarse el propio usuario: sin servicio externo, sin Redis y sin clave `service_role` en la función.

Para cambiar los límites, edita `v_per_minute` y `v_per_day` en el SQL y vuelve a ejecutarlo.

## 4. Pruebas realizadas

Todas las pruebas son simuladas; no se ha probado contra tu Supabase ni contra Gemini real.

- **Función:** la función real se ejecutó en Deno con Supabase y Gemini simulados: 47 comprobaciones sobre autenticación (sin token, anon key, token falso), body (JSON inválido, UUID inválido, 413), propiedad de la solicitud, datos del navegador ignorados, caché, cuota, errores de Gemini, salida inválida, error al guardar y timeout. Todas correctas.
- **SQL:** `06-ai-usage-quota.sql` se ejecutó en un PostgreSQL 16 local con un esquema `auth` simulado: `anon` y `authenticated` no pueden leer ni escribir `ai_usage` ni ejecutar la función sin permiso, el límite por minuto y por día se aplica, los usuarios son independientes y el script es repetible.
- **Frontend:** `ai.ts` se probó con supabase-js real y respuestas simuladas de la función (200, 401, 429, error no JSON y mensaje demasiado largo).
- **Build:** `npm run build` (vue-tsc y vite) sin errores, y `deno check` de la función sin errores.

## 5. Orden de despliegue

No se ha ejecutado nada en tu proyecto. Debes hacerlo tú, en este orden:

1. **SQL de la cuota:** en el SQL Editor de Supabase, ejecuta `docs/sql/06-ai-usage-quota.sql`. Hazlo antes de desplegar: sin él, la función nueva responde 500 (cierra el acceso por seguridad).
2. **Despliega la función** desde la raíz del proyecto: `supabase functions deploy analyze-request`. El valor `verify_jwt = false` sale de `supabase/config.jsonc`.
3. **Comprueba el secreto** `GEMINI_API_KEY` en el panel (Edge Functions → Secrets). No lo muestres ni lo copies.
4. **Si falta `SUPABASE_ANON_KEY`:** si el log de la función indica «Falta SUPABASE_URL o SUPABASE_ANON_KEY», crea el secreto `BIZFLOW_SUPABASE_KEY` con tu clave publishable (`supabase secrets set BIZFLOW_SUPABASE_KEY=…`, ejecutado en tu equipo).
5. **Despliega el frontend** con la nueva versión de `src/services/ai.ts` y `Dashboard.vue`. Con la función nueva desplegada y el frontend antiguo, el análisis fallaría, porque el frontend antiguo no envía `request_id`.

### Cómo probarlo en tu proyecto

- Con sesión iniciada, pulsa «Analizar con IA» en una solicitud con mensaje: debe analizarse y guardarse.
- Sin sesión (por ejemplo, un `curl` con solo la anon key como `Authorization: Bearer`), la función debe responder 401.
- Comprueba que un 2º análisis de la misma solicitud no consume cuota ni llama a Gemini (en el log no aparece ninguna llamada nueva).

## 6. Pendiente (fuera de C1 y C2)

- **Parámetro de Gemini:** `generation_config.max_output_tokens` sigue la documentación de la Interactions API, pero no se ha podido probar contra Gemini real. Pruébalo con una solicitud real.
- **Registro de usuarios abierto:** cualquiera puede crear cuentas nuevas y obtener su propia cuota. Para frenarlo hace falta confirmar el correo, un captcha o un presupuesto en Google (fase de I3).
- **CORS:** sigue en `*` (apartado I2 de la auditoría).
- **Validación de salida de la IA y prompt injection:** el prompt reduce el riesgo, pero la revisión humana de la respuesta sugerida sigue siendo necesaria.
- **RGPD y proveedor de IA:** se dejan para la fase siguiente (C3).


## Nota: autorización por clínica

Desde la versión con clínicas, `analyze-request` ya no filtra por `user_id`: lee la solicitud con el token del usuario, y es la política RLS de `requests` (pertenencia a la clínica) la que decide si puede verla. El análisis se sigue guardando con el `user_id` del usuario que lo solicita. La función debe volver a desplegarse tras ejecutar los SQL 07–13. La IA sigue sin recibir datos de citas ni de clientes.
