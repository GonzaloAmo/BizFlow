# Privacidad, anonimización y retención de datos (M-06)

Implementado en `docs/sql/15-retention-and-appointments.sql` (sección M-06) y en la interfaz (*Clientes → ficha* y *Configuración → Datos*). Este documento explica qué hace el sistema, qué **no** decide por ti y qué debes configurar.

> **No es asesoramiento legal ni garantiza el cumplimiento del RGPD.** Los plazos que trae la aplicación son **técnicos** (limpieza de datos operativos que ya no sirven), no plazos legales. Los plazos legales de conservación de la información de tus clientes y citas los debe fijar la clínica con su asesor o DPD.

## 1. Cuatro conceptos distintos

| Concepto | Qué significa en BizFlow | Quién lo decide | Automático |
|---|---|---|---|
| **Anonimización** | Se borran de forma irreversible los datos que identifican a un cliente (nombre, teléfono, correo, notas y los textos libres de sus citas, historial, solicitudes, notificaciones y correos). Las citas **se conservan** sin datos personales, así la agenda, el historial de cambios y las estadísticas siguen siendo coherentes. | El administrador, cliente a cliente (por ejemplo, ante una solicitud de supresión). | Solo si la clínica activa la anonimización por inactividad (desactivada por defecto). |
| **Eliminación** | Se borra la fila del cliente. Solo se permite si **no tiene citas**; con citas hay que anonimizar (borrarlo rompería el histórico de la agenda). Sus solicitudes se anonimizan y se borran sus análisis de IA. | El administrador. | Nunca. |
| **Retención legal (conservación)** | Marca «Conservar datos» en la ficha del cliente, con motivo obligatorio. Mientras esté activa, el cliente **no se puede anonimizar ni eliminar**, ni a mano ni automáticamente. | El administrador, cuando exista una obligación concreta (reclamación, requerimiento, obligación fiscal…). | Nunca se activa ni se quita sola. |
| **Retención operativa** | Limpieza de datos técnicos que ya cumplieron su función: registro de correos ya procesados, notificaciones leídas, enlaces caducados, eventos de límite de uso. | Plazos configurables por clínica (*Configuración → Datos*), con valores por defecto técnicos. | Sí, mediante la tarea `run_retention` (ver §4). |

Todas las acciones de privacidad (anonimizar, eliminar, activar/quitar conservación, anonimización automática) quedan en `privacy_log` (solo ids, acción, autor, fecha y motivo; ningún dato personal). Solo el administrador de la clínica puede leerlo.

## 2. Qué hace exactamente la anonimización

`public.anonymize_client(cliente, motivo)` — solo administrador de la clínica del cliente:

- Rechaza si el cliente ya está anonimizado, si tiene la conservación activa o si tiene **citas futuras activas** (pendientes o confirmadas): hay que cancelarlas o esperar a que pasen.
- Cliente → «Cliente anonimizado», sin teléfono, correo ni notas; `anonymized_at` queda registrado. Un cliente anonimizado **no se puede volver a identificar** (si vuelve, se crea como cliente nuevo) y la interfaz oculta «Editar» y «Nueva cita».
- Citas: se conservan fecha, duración, profesional, servicio, precio y estado; se vacían `notes` y `cancel_reason`.
- Historial de citas: se conservan los cambios; los valores de notas y motivos se sustituyen por `[anonimizado]`.
- Notificaciones internas de sus citas: el texto pasa a «Datos del cliente anonimizados».
- Cola de correos (`email_outbox`) de sus citas: destinatario y contenido vacíos; lo pendiente se cancela y ya no sale.
- Enlaces de cancelación y verificación de sus citas: se borran.
- Solicitudes (`requests`) enlazadas o con el mismo correo: se anonimizan y se borran sus análisis de IA.

Las estadísticas no cambian (se comprueba en `tests/sql/t_block2.sql`).

## 3. `email_outbox`, notificaciones, historial y auditoría

| Dato | Tratamiento |
|---|---|
| `email_outbox` pendiente | Se envía o caduca según las reglas de correo. Si el cliente se anonimiza, se cancela y se vacía. |
| `email_outbox` en estado final (`sent`, `failed`, `cancelled`, `blocked`) | El contenido (`payload`) se vacía al marcar el envío (desde esta migración, también en los `failed`). La fila (destinatario, tipo, fechas) se borra pasado el plazo **«Registro de correos enviados»** (por defecto **30 días**; mínimo 2; vacío = no borrar). Sirve para depurar entregas y para los límites de envío de las últimas 24 h. |
| Notificaciones internas | Las **leídas** se borran pasado el plazo **«Notificaciones leídas»** (por defecto **90 días**; mínimo 7; vacío = no borrar). Las no leídas no se borran. |
| Historial de citas (`appointment_history`) | Se conserva mientras exista la cita (es parte del registro de la agenda). En la anonimización se eliminan sus textos libres. |
| `privacy_log` | Se conserva (es la prueba de que se atendió la solicitud). No contiene datos personales. |
| Auditoría de plataforma (`private.platform_email_audit`) | Se conserva; no contiene datos de clientes. |
| Enlaces caducados y eventos de límite de uso | Borrado técnico fijo: enlaces de cancelación 30 días después de caducar, de verificación 1 día después, eventos de límite tras 2 días. |

## 4. Configuración y tarea programada

En *Configuración → Datos* el administrador ve y cambia los tres plazos y una **vista previa** de lo que la tarea borraría o anonimizaría ahora (`retention_preview`). Los plazos son columnas de `clinic_settings` (`email_log_retention_days`, `notification_retention_days`, `client_inactivity_anonymize_days`): se pueden cambiar más adelante sin migración.

La tarea `public.run_retention()` (solo `service_role`, o el propietario de la base de datos) aplica los plazos de todas las clínicas. Para ejecutarla a diario en Supabase con `pg_cron` (SQL Editor; opcional, **no probado en tu proyecto**):

```sql
select cron.schedule('bizflow-retencion', '17 3 * * *', $$ select private.run_retention() $$);
```

Sin esta tarea nada se borra automáticamente: los datos simplemente se conservan.

## 5. Decisiones que NO se han tomado automáticamente (punto de parada)

1. **Plazo legal de conservación de citas y clientes.** BizFlow **nunca borra citas** ni clientes de forma automática. Cuánto tiempo deben conservarse depende de la actividad de la clínica, de sus obligaciones (fiscales, de responsabilidad, sanitarias si las hubiera) y de su política de privacidad. Alternativas documentadas, sin implementar:
   - (a) conservar indefinidamente y anonimizar solo a petición del interesado (comportamiento actual);
   - (b) activar la anonimización por inactividad (§6) con el plazo que fije la clínica;
   - (c) borrar físicamente citas antiguas: **no recomendado** (rompe estadísticas e historial) y requeriría una migración y una decisión legal expresa.
2. **Anonimización automática por inactividad**: existe pero está **desactivada** (`NULL`) para todas las clínicas. Activarla es decisión de la clínica.
3. **Supresión de solicitudes sin cliente asociado** (`requests` que nunca se convirtieron en cliente): no tienen plazo automático. Se anonimizan si coinciden con el correo de un cliente anonimizado o eliminado; el resto requiere decidir un plazo.
4. **Borrado completo de una clínica** (`clinic_data_requests`): sigue siendo manual (`docs/migracion-y-despliegue.md`, apartado 7).

## 6. Anonimización por inactividad (opcional)

Si la clínica fija «Anonimizar clientes inactivos tras (días)» (mínimo 30), la tarea anonimiza a los clientes cuya última actividad (alta, modificación, última cita o última solicitud) sea anterior a ese plazo, **salvo** que tengan citas futuras activas o la conservación activa. Queda registrado como `auto_anonymize` en `privacy_log`. Revisa la vista previa antes de activarla.

## 7. Qué no cubre

- Datos fuera de la base de datos: el buzón de Gmail usado por n8n, los registros de ejecución de n8n, los registros de Supabase y las copias de seguridad conservan los datos según sus propios plazos. Revísalos aparte.
- Un correo ya reclamado por n8n (`sending`) en el momento de anonimizar puede llegar a enviarse.
- Textos libres que el personal haya escrito con datos de un cliente en las fichas o citas de **otro** cliente.
