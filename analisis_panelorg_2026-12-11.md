# Análisis exhaustivo — `panelorg.html` (Panel Organizador "QRPretium Org")

**Fecha:** 2026-12-11
**Archivo analizado:** `panelorg.html` — 6.179 líneas, 413 KB
**Rol:** arquitecto frontend/backend + PM de plataformas de ferias y exposiciones

## Métricas relevadas

| Métrica | Valor |
|---|---|
| Líneas | 6.179 |
| Definiciones de función | 199 (186 únicas, 13 duplicadas) |
| Tablas Supabase usadas | 28 |
| Sinks `innerHTML` | 220 |
| Módulos en el menú lateral | 21 |
| Módulos sin implementación | 3 (Operaciones, Estadísticas, Informe de Estado) |
| Handlers `onclick`/`onsubmit` sin función | 4 |

**Conclusión general:** el panel está visualmente completo y es demostrable, pero es un **prototipo pre-producción**. Los flujos centrales del negocio (alta de expositor, gestor de planos, asignación en plano, tickets de operaciones) están rotos o son placeholders. No hay modelo de sesión ni de autorización real: toda la seguridad depende de políticas RLS que no están versionadas en el repositorio.

---

## 1. Problemas de seguridad

### 1.1 Login con contraseña en texto plano comparada del lado del cliente

`iniciarSesion()` (líneas 2027-2043) hace:

```js
const { data, error } = await supabaseClient
  .from('organizadores')
  .select('*')
  .eq('email', email)
  .eq('password_hash', password)
  .maybeSingle();
```

- La columna se llama `password_hash` pero **se compara contra la contraseña escrita por el usuario**: no hay hash, no hay sal, no hay función de verificación.
- `select('*')` trae la fila completa, incluida la contraseña, y se guarda en la variable global `organizadorActual`. Cualquier extensión, consola o XSS puede leerla.
- La consulta viaja con la **publishable key** embebida en el HTML (líneas 1998-2000), o sea que el "login" es una consulta pública filtrada por email y contraseña. Quien pueda hacer `select` sobre `organizadores` obtiene todas las credenciales.
- No hay rate limiting, bloqueo por intentos, recuperación de contraseña ni verificación de email.

**Impacto:** crítico. Es el hallazgo que bloquea cualquier puesta en producción con datos reales.

### 1.2 Sin RLS versionado: la autorización no existe en el código

No hay archivos `.sql`, migraciones ni `create policy` en el repositorio. Todo el aislamiento entre organizadores depende de que las políticas RLS estén configuradas **manualmente en el panel de Supabase**, sin respaldo en el repo ni revisión posible.

Con la publishable key expuesta y 28 tablas accesibles por nombre, si una sola política quedó abierta (o RLS deshabilitado en una tabla nueva) cualquier visitante puede leer o escribir:
`organizadores`, `standargentina`, `stands`, `ferias`, `documentos_feria`, `comunicaciones`, etc.

**Impacto:** crítico. Es imposible auditar la seguridad del sistema desde el código.

### 1.3 Tokens de acceso débiles, predecibles y sin vencimiento

```js
const token = 'EXP-' + Math.random().toString(36).substr(2, 9).toUpperCase();   // 2636
const tokenUnico = 'RES-' + Math.random().toString(36).substr(2, 9).toUpperCase(); // 2741
```

- `Math.random()` no es criptográficamente seguro.
- Los tokens no tienen fecha de expiración ni de un solo uso; quedan válidos para siempre.
- Se muestran en `alert()` y se copian a URLs (`reserva-stand.html?token=...`), por lo que terminan en historial, portapapeles y chats.
- El link del expositor se arma con `https://qrpretium.com.ar` hardcodeado (línea 2646), así que en desarrollo apunta a producción.

**Impacto:** alto. Un token filtrado da acceso permanente al panel del expositor.

### 1.4 XSS almacenado con datos de terceros

Hay 220 usos de `innerHTML`. Varios interpolan datos que **no controla el organizador**:

- `exp.empresa_stand` (línea 2585) — lo carga el expositor o el formulario público de reserva.
- `doc.nombre_documento` (línea 3916).
- `data.cuerpo_mensaje.replace(/\n/g, '<br>')` (líneas 4614 y 5559) — el cuerpo del mensaje se inserta como HTML.
- `pab.nombre`, `plano.nombre`, `actor.*`, `feria.nombre`, etc.

Un expositor puede guardar `<img src=x onerror=...>` como nombre de empresa y ejecutar código en la sesión del organizador cuando este abre la tabla de expositores o el mensaje.

**Impacto:** alto (robo de sesión/datos y, combinado con 1.1, de credenciales).

### 1.5 Sin cierre de sesión real ni persistencia segura

`cerrarSesion()` es `location.reload()` (línea 2148): no invalida nada porque no hay sesión que invalidar. Al recargar se pierde el estado (no hay `localStorage`/`sessionStorage`), lo que obliga a loguearse de nuevo pero no protege nada. No hay expiración por inactividad ni separación de roles.

### 1.6 Secretos y configuración

- `SUPABASE_URL` y `SUPABASE_ANON_KEY` hardcodeados (líneas 1998-1999). La publishable key es pública por diseño, pero queda atada a un proyecto sin RLS versionado.
- Funciones Edge invocadas que **no están en el repo** (`enviar-acceso-expositor`, `enviar-invitacion`; en `api/` solo existe `asistente-ia.js`), sin contrato, timeout ni manejo de error visible.

---

## 2. Errores potenciales y malas prácticas

### 2.1 La regeneración de stands borra posiciones, estados y asignaciones

`generarStandsYGuardar()` (líneas 2370-2398):

```js
await supabaseClient.from('stands').delete().eq('pabellon_id', pabellonId);
// ... reinserta filas y columnas nuevas
```

Cada vez que el organizador cambia filas/columnas se **eliminan todos los stands del pabellón**: se pierden `mapa_x`/`mapa_y`, `estado`, y los `stand_id` referenciados por `standargentina`. Los expositores quedan con stand inexistente y las asignaciones del plano desaparecen sin advertencia.

**Corrección esperada:** upsert por `codigo_etiqueta`, preservar los existentes y borrar solo los sobrantes, con confirmación explícita del impacto.

### 2.2 Alta de expositor: el selector de stands consulta mal

`abrirPopupNuevoExpositor()` (línea 2613):

```js
.from('stands').select('id, numero, codigo_etiqueta').eq('pabellon_id', feriaSeleccionada.id)
```

Compara `pabellon_id` contra un **id de feria**. El resultado es vacío o, peor, stands de otro pabellón si los UUID coinciden por error. Es una de las causas del flujo de alta bloqueado.

Además `guardarNuevoExpositor()` no valida que el `stand_id` pertenezca a la feria ni que esté libre; se puede asignar el mismo stand a dos expositores.

### 2.3 Cuatro handlers apuntan a funciones inexistentes

| Handler en HTML | Línea | Estado |
|---|---|---|
| `guardarPlanoFeria(event)` | 253 | **no definida** |
| `guardarPlanoMant(event)` | 1070 | **no definida** |
| `abrirPopupNuevoPlanoMant()` | 3220 | **no definida** |
| `eliminarPlanoMant()` | 3232 | **no definida** |

Resultado: el "Gestor de Planos de la Feria" y la carga de planos de mantenimiento lanzan `ReferenceError` al enviar el formulario. Como no hay `insert` a `planos_feria` ni a `planos_mantenimiento` en todo el archivo, esos repositorios **nunca se pueden poblar desde el panel**: solo se leen.

### 2.4 Asignación en plano incompleta

- `abrirFormularioExpositor()` (líneas 2508-2510) es solo un `alert('Próximamente...')`: hacer clic en un pin no abre nada.
- `asignarStandAutomatico()` asigna el primer stand libre de la columna actual y **no permite reasignar ni desasignar un stand individual**; solo `reiniciarAsignacion()` borra todas las posiciones del pabellón.
- La asignación exige `plano_interno_url`, que a su vez depende del gestor de planos roto (2.3): el flujo está bloqueado de punta a punta.

### 2.5 Módulos del menú que no existen

`mostrarModulo()` (líneas 2150-2179) no tiene casos para `operaciones`, `estadisticas` ni `informeEstado`; cae en:

```js
default: area.innerHTML = '<p class="text-slate-500">Módulo en construcción.</p>';
```

El usuario ve tres entradas activas en el menú que llevan a una pantalla vacía, sin aviso previo ni estado "próximamente".

### 2.6 13 funciones duplicadas (bloque de comunicaciones completo)

`cargarModuloComunicaciones`, `cargarListaMensajes`, `renderizarListaMensajes`, `filtrarListaMensajes`, `cargarHistorialRapido`, `abrirFormularioRedactar`, `cerrarFormularioRedactar`, `guardarNuevoMensaje`, `abrirMensaje`, `abrirPopupGanttEvento`, `cargarTareasEvento`, `guardarTareaEvento`, `eliminarTareaEvento` están definidas dos veces (bloques 4354-4698 y 5299-5644).

En JS gana la **última definición**; la primera es código muerto que se mantiene y se edita por error. Cualquier corrección aplicada al primer bloque no tiene efecto.

### 2.7 Inconsistencias de datos y de dominio

- `programa_feria` y `actividades_feria` modelan lo mismo (agenda de actividades) con dos módulos, dos tablas y dos CRUD distintos.
- `incidencias_feria` (módulo "Mis Incidencias") y el futuro "Operaciones (Tickets)" se solapan conceptualmente sin definición de cuál es la fuente de verdad.
- Estados como `'pendiente'`, `'pendiente_invitacion'`, `'activo'`, `'reservado'`, `'pagado'` son strings mágicos dispersos.
- `abrirPopupNuevoExpositor` usa `feriaSeleccionada.id` como `pabellon_id` (2.2), síntoma de que el modelo feria→pabellón→stand no está claro en el código.

### 2.8 Manejo de errores y transacciones

- Todos los errores se muestran con `alert('Error: ' + err.message)` o se imprimen crudos en el DOM: se filtran mensajes internos de Postgres/PostgREST al usuario.
- No hay transacciones: `generarStandsYGuardar` actualiza el pabellón, borra stands e inserta en pasos separados; si falla el insert, el pabellón queda sin stands.
- `aprobarExpositor()` actualiza el estado y **después** dispara el mail sin esperar resultado; si el mail falla, el expositor queda aprobado sin credenciales y el error solo va a `console.error`.
- `eliminarPabellon()` borra stands y pabellón en dos llamadas sin rollback.

### 2.9 Detalles que rompen en runtime

- `window.columnaAsignacionActual` como estado global implícito.
- `replace` sobre `data.cuerpo_mensaje` sin validar que no sea `null`.
- `fecha_inicio`/`fecha_fin` de la feria se usan para calcular los días del programa sin validar que existan: si la feria no tiene fechas, `diffDays` es `NaN` y no se generan solapas.
- `maybeSingle()` en login: si hay emails duplicados, lanza error en vez de resolver.

---

## 3. Oportunidades de mejora de UX/UI

### 3.1 Login y sesión
- Persistir la sesión (token de Supabase Auth o sesión firmada) para no perder el trabajo al recargar.
- "Recordarme", recuperación de contraseña, mostrar/ocultar contraseña y feedback inline en vez de un div de error.
- Confirmación al cerrar sesión y aviso de cambios sin guardar.

### 3.2 Navegación
- El sidebar tiene **21 ítems planos** sin agrupación por fase (Planificación / Operación / Cierre) ni buscador. Con 6.179 líneas de panel, el usuario se pierde.
- Deshabilitar o marcar como "Próximamente" Operaciones, Estadísticas e Informe de Estado en vez de llevarlos a una pantalla vacía.
- Breadcrumb feria → pabellón → stand y un selector de feria visible fuera del sidebar.

### 3.3 Feedback y modales
- Reemplazar `alert`/`confirm`/`prompt` (hay decenas) por toasts y diálogos propios; los nativos bloquean, no se pueden estilar y en móvil se ven mal.
- Los popups no cierran con ESC, no atrapan el foco, no bloquean el scroll del fondo y no son accesibles por teclado.
- Mostrar skeletons en tablas y estados vacíos con acción ("Creá tu primer pabellón"), no solo "No hay datos".
- Mensajes de error traducidos y accionables; nunca `err.message` crudo.

### 3.4 Tablas y formularios
- Paginación/búsqueda server-side: hoy se traen todas las filas y se filtran en el cliente (`filtrarTablaExpositores`).
- Confirmaciones de borrado que expliquen el impacto ("se eliminarán 120 stands y 8 asignaciones"), no un `confirm` genérico.
- Validación en el formulario (CUIT, email, URL de plano, fechas coherentes) antes de enviar.
- En el mapa: leyenda de colores de stands (libre/reservado/pagado), zoom, arrastrar pines y deshacer la última asignación.

### 3.5 Consistencia visual
- Etiquetas mezcladas: "CUIT/CUIL/NIT" en unos lados, "CUIT/CUIL" en otros; "Mi Feria Física", "Planos y Pabellones" y "Gestor de Planos" nombran lo mismo.
- Unificar botones primarios/secundarios y el uso de emojis como iconos (hoy conviven emoji + texto).

---

## 4. Funcionalidades faltantes para el rol Organizador y estado del proyecto

### 4.1 Ferias
Implementado: alta y listado (`guardarNuevaFeria`, `cargarFerias`, `renderizarFeriasSidebar`).
Falta:
- Editar, duplicar, archivar y eliminar ferias (solo hay `insert` y `select`).
- Estado de la feria (borrador / publicada / en curso / cerrada) y checklist de publicación.
- Vista previa pública y dominio/slug editable con validación de unicidad.
- Límites por plan (stands, expositores, módulos) y facturación.
- Dashboard multi-feria con ocupación y alertas.

### 4.2 Feria física (pabellones, planos, stands)
Implementado: alta de pabellón, superficie/capacidad estimada, grilla de stands, vista de stands.
Falta / roto:
- **Gestor de planos** (4 funciones inexistentes, sin upload: solo URLs de GitHub/Drive).
- **Carga de planos de mantenimiento** (ídem).
- Asignación en plano completa: editar/mover/desasignar stand, formulario de expositor desde el pin.
- Editar/eliminar stand individual y bloquear stands (pasillos, servicios).
- Estados de stand y reserva visual (mapa de calor de ocupación).

### 4.3 Expositores
Implementado: listado, búsqueda, alta, aprobación, link mágico, borrado.
Falta:
- Corregir el selector de stands (2.2) y validar unicidad de stand/email/CUIT.
- Editar expositor y reasignar stand.
- Historial de aprobaciones, comprobantes y mails enviados.
- Baja lógica y auditoría (hoy `delete` físico).
- Portal del expositor: el pin del plano debería abrirlo (hoy `alert('Próximamente')`).

### 4.4 Operaciones (Tickets) — **no implementado**
Es la funcionalidad más importante ausente para una feria en marcha: mesa de ayuda, tickets por sector/prioridad, asignación a responsable, SLA, historial y cierre. Hoy el menú existe y no hay módulo.

### 4.5 Estadísticas — **no implementado**
Ocupación por pabellón, stands vendidos/reservados, expositores por rubro, ingresos, evolución de ventas, afluencia y conversión. Sin esto el organizador no puede tomar decisiones.

### 4.6 Informe de Estado — **no implementado**
Reporte ejecutivo diario (ocupación, incidencias abiertas, tickets, hitos del programa, pendientes de documentación) exportable a PDF.

### 4.7 Programa vs Actividades
Dos módulos para lo mismo. Falta unificar en un solo modelo (`programa_feria`) con edición, solapas por día, solapamiento de horarios y publicación en el catálogo público.

### 4.8 Comunicaciones
Implementado dos veces (código duplicado). Falta:
- Plantillas y variables.
- Segmentación real de destinatarios (hoy grupos fijos).
- Estado de entrega/apertura y reintentos.
- Adjuntos con upload (hoy URL).

### 4.9 RR.HH, Seguridad, Documentación, Sustentabilidad, Proveedores, Sponsors, Incidencias, Agenda
Son CRUD básicos y funcionan como registro. Faltan capacidades de operación:
- RR.HH: turnos, credenciales, check-in/out.
- Seguridad: protocolos de evacuación, roles por pabellón, registro de simulacros.
- Documentación: versionado, alertas de vencimiento, carga de archivos real.
- Incidencias: integración con Operaciones y adjuntos.

### 4.10 Estado del proyecto
| Área | Estado |
|---|---|
| Login / organización | Prototipo funcional con seguridad pendiente |
| Ferias | CRUD parcial (sin edición) |
| Feria física | Demo; flujos de plano bloqueados |
| Expositores | Demo; alta con bug de stands |
| Programa / Actividades | Funcional, duplicado |
| Comunicaciones | Funcional, duplicado |
| Operaciones / Estadísticas / Informe | Sin implementar |
| Resto de módulos | CRUD básico |

**Veredicto:** sirve para demostrar el producto y validar el modelo de datos; **no está listo para operar una feria real** hasta resolver seguridad (1.1-1.4), los flujos de plano/expositor (2.1-2.4) e implementar Operaciones y Estadísticas.

---

## 5. Deuda técnica y propuesta de refactorización

### 5.1 Deuda actual
1. **Monolito de 6.179 líneas** con HTML, CSS, datos, estado y 199 funciones en un solo archivo. Sin build, sin módulos, sin tests.
2. **13 funciones duplicadas** (bloque de comunicaciones) que se editan en el lugar equivocado.
3. **Estado global implícito** (`organizadorActual`, `feriaSeleccionada`, `window.columnaAsignacionActual`), sin un store ni un ciclo de vida claro.
4. **220 `innerHTML`** con interpolación de datos: XSS y dificultad de mantenimiento.
5. **Acceso a datos disperso**: 28 tablas consultadas desde la vista, sin capa de repositorio ni validaciones centralizadas.
6. **Sin migraciones ni RLS versionado**; el esquema solo existe en Supabase.
7. **Sin manejo de errores uniforme** ni transacciones.
8. **Tailwind por CDN** y estilos inline mezclados con clases.
9. **Sin types ni contratos**: los nombres de columnas se repiten a mano en cada consulta.
10. **Configuración hardcodeada** (URL, key, dominio del link mágico).

### 5.2 Refactor incremental recomendado (sin reescribir todo)

**Fase 0 — Seguridad (bloqueante)**
1. Migrar el login a Supabase Auth (email + contraseña) o, como mínimo, a una RPC `login_organizador` con `crypt()` y sin `select('*')`.
2. Versionar RLS por tabla en `supabase/migrations/`, con política `organizador_id = auth.uid()`.
3. Reemplazar tokens por tokens firmados con vencimiento (o UUID + `expira_at`) y regeneración.
4. Escapar toda interpolación: helper `esc()` o construir nodos con `textContent`/`createElement`.

**Fase 1 — Estabilizar flujos**
5. Corregir el selector de stands (`pabellon_id` real, filtro por feria vía join).
6. Implementar `guardarPlanoFeria`, `guardarPlanoMant`, `abrirPopupNuevoPlanoMant`, `eliminarPlanoMant` con upload a Storage.
7. Regeneración de stands no destructiva (upsert por `codigo_etiqueta`, preservar asignaciones, confirmación de impacto).
8. Eliminar el bloque duplicado de comunicaciones y quedarse con una sola implementación.

**Fase 2 — Arquitectura**
9. Extraer módulos: `db.js` (cliente + repositorios), `auth.js`, `ui.js` (toasts, modales, escape), `stands.js`, `expositores.js`, etc.
10. Unificar `programa_feria`/`actividades_feria` y `incidencias`/`operaciones`.
11. Reemplazar `innerHTML` por render con `template` + `textContent`.
12. Centralizar estados y constantes (`ESTADOS_STAND`, `ESTADOS_EXPOSITOR`).

**Fase 3 — Producto**
13. Implementar Operaciones (tickets) y Estadísticas sobre las tablas existentes.
14. Informe de Estado exportable.
15. Dashboard multi-feria y límites por plan.

### 5.3 Criterio de salida a producción
- RLS probado con dos organizadores distintos (aislamiento real).
- Login sin contraseñas en claro y con sesión persistente.
- Alta de expositor y asignación en plano de punta a punta sin errores de consola.
- Ningún handler apuntando a funciones inexistentes.
- Operaciones y Estadísticas mínimas disponibles.
- Prueba de regeneración de stands que no pierda asignaciones.

---

*Informe regenerado el 2026-12-11 sobre el estado actual de `panelorg.html`. Las referencias de línea corresponden a esa versión del archivo.*
