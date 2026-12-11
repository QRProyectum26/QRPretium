# Contrato de datos — vertical Stand (5 páginas)

**Fecha:** 2026-12-11
**Páginas:** `panelorg.html` → `reserva-stand.html` / `seleccionar-stand.html` → `adminstand.html` → `catalogostand.html`
**Objetivo:** fijar qué escribe y qué lee cada página, qué contrato de URL usa y qué invariantes debe respetar, para poder unificar los flujos sin romper el catálogo público.

> Este documento describe el contrato **observado en el código actual** y, al final, el **contrato canónico propuesto**. Las referencias de línea corresponden a la versión del 2026-12-11.

---

## 1. Entidades y dueño del dato

| Tabla | Escribe (canónico) | Lee | Notas |
|---|---|---|---|
| `ferias` | panelorg | panelorg, reserva-stand, seleccionar-stand | `catalogostand` **no** lee la feria: solo usa el id para listar pabellones |
| `pabellones` | panelorg | panelorg, reserva-stand, seleccionar-stand, catalogostand | `plano_interno_url` es la clave del mapa |
| `stands` | panelorg (genera), reserva/seleccionar (estado) | panelorg, reserva, seleccionar, adminstand, catalogostand | `mapa_x`/`mapa_y` solo los escribe panelorg |
| `standargentina` | panelorg (alta/invitación/aprobación), reserva/seleccionar (reserva), adminstand (perfil) | panelorg, adminstand, catalogostand | tabla central del expositor |
| `standproductos` | adminstand | adminstand, catalogostand | catálogo de productos |
| `reuniones_stand` | adminstand | adminstand | agenda privada |
| `presentaciones_stand` | adminstand | adminstand | agenda privada |
| `documentacion_stand` | adminstand | adminstand | documentos del expositor |
| `documentos_feria` | panelorg | panelorg | repositorio documental del organizador |
| `planos_feria` | panelorg (gestor de planos) | panelorg | `url` es la URL Raw/Drive; si `tipo='predio'` actualiza `ferias.plano_url` |
| `planos_mantenimiento` | panelorg (mantenimiento) | panelorg | `nombre_plano`, `url_plano`, `categoria_id` |
| `comunicaciones` | panelorg (redacción) | panelorg, adminstand | individual por `destinatario_expositor_id`; broad por grupo + feria |

---

## 2. Contrato por página

### 2.1 `panelorg.html` — Organizador

**Entrada:** login propio contra `organizadores` (email + `password_hash`, texto plano).
**Salida:** escribe el ecosistema de la feria; no redirige a adminstand.

| Operación | Tabla | Columnas que escribe |
|---|---|---|
| Alta de feria (`guardarNuevaFeria`) | `ferias` | `organizador_id, nombre, descripcion, ubicacion_fisica, sector, slug_url, fecha_inicio, fecha_fin, tipo, moneda, idioma, descripcion_larga, servicios[], planes[], formas_pago, contrato_url` |
| Alta de pabellón (`guardarNuevoPabellon`) | `pabellones` | `feria_id, codigo, nombre, tipo='pabellon', cant_filas=1, cant_columnas=1, plano_interno_url` |
| Configuración + regeneración (`generarStandsYGuardar`) | `pabellones` | `largo_metros, ancho_metros, superficie_m2, altura_metros, responsable, punto_asistencia, notas_seguridad, cant_filas, cant_columnas` |
| Regeneración de stands | `stands` | conserva por `fila`+`columna` (id, `mapa_x/y`, `estado`); actualiza `numero`/`codigo_etiqueta`, inserta faltantes y elimina sobrantes **solo si no tienen expositor**; aborta si un stand asignado quedaría fuera |
| Baja de pabellón (`eliminarPabellon`) | `pabellones` + `stands` | bloquea si hay expositores asignados; si no, borra stands y pabellón |
| Asignación en plano (`asignarStandAutomatico`) | `stands` | `mapa_x, mapa_y` |
| Invitación a actores (`enviarInvitaciones`) | `standargentina` | `empresa_stand, mail, cuit, feria_id, pabellon_id, token_acceso, estado_registro='pendiente_invitacion'` |
| Alta manual de expositor (`guardarNuevoExpositor`) | `standargentina` + `stands` | `feria_id, pabellon_id, empresa_stand, cuit, mail, rubro, productos_servicios, stand_id, estado_registro='pendiente'`; el stand pasa a `reservado` |
| Baja de expositor (`eliminarExpositor`) | `standargentina` + `stands` | borra la fila; si no quedan expositores en el stand, `stands.estado='libre'` |
| Aprobación (`aprobarExpositor`) | `standargentina` | `estado_registro='activo'` + invoca Edge Function `enviar-acceso-expositor` |
| Link mágico (`generarLinkMagico`) | `standargentina` | `token_acceso, estado_registro='activo'` |
| Documentos (`guardarDocumentoFeria`) | `documentos_feria` | `organizador_id, categoria, subcategoria, nombre_documento, estado, fecha_vencimiento, archivo_url, notas, otros_datos, ferias_relacionadas[]` |
| Planos de feria (`guardarPlanoFeria`) | `planos_feria` | `feria_id, nombre, tipo, url`; si `tipo='predio'` también `ferias.plano_url` |
| Planos de mantenimiento (`guardarPlanoMant`) | `planos_mantenimiento` | `categoria_id, nombre_plano, url_plano` |

**Contrato de URL que emite:**

| Función | URL generada | Contrato real de la página destino | Estado |
|---|---|---|---|
| `copiarLinkMagico` | `reserva-stand.html?token=…&feria=…` | exige `token` + `feria` + `pabellon` | **roto: falta `pabellon`** |
| `copiarLinkReserva` | `reserva-stand.html?feria=…&pabellon=…` | exige `token` + `feria` + `pabellon` | **roto: falta `token` y apunta a la página equivocada** (ese contrato es de `seleccionar-stand`) |
| `abrirCatalogoPublico` | `catalogostand.html?feria=<uuid>` | `feria` = **id** de feria | correcto |

### 2.2 `reserva-stand.html` — Reserva por link mágico

**Entrada:** `?token=<token_acceso>&feria=<slug_url>&pabellon=<uuid>`. Si falta cualquiera de los tres → error.
**Precondición:** existe `standargentina.token_acceso = token`.
**Lecturas:** `ferias` por `slug_url`; expositor por RPC `datos_reserva_token` (fallback directo a `standargentina` si la migración no está aplicada); `pabellones` por id (`plano_interno_url`); `stands` por `pabellon_id`.
**Escrituras:** RPC `completar_reserva_token` (valida y actualiza; fallback al update directo si la RPC no existe).

| Tabla | Columnas |
|---|---|
| `standargentina` (update sobre la fila del token) | `empresa_stand, cuit, responsable, rubro, telefono, mail, plan_contratado, descripcion, requerimientos, tipo_tramite, comprobante_url, estado_registro='pendiente', feria_id, stand_id, pabellon_id` |
| `stands` (update) | `estado='reservado'` o `'pagado'` |

**Postcondición:** el expositor queda `pendiente` y el stand reservado/pagado.
**Estado:** **resuelto 2026-12-11**: se eliminó el bloque duplicado y el código huérfano; la página compila. Un token de expositor activo muestra solo la info comercial; `completar_reserva_token` rechaza activos.

### 2.3 `seleccionar-stand.html` — Reserva pública por pabellón

**Entrada:** `?feria=<slug_url>&pabellon=<uuid>` (sin token).
**Lecturas:** `ferias` por slug; `pabellones` por id; `stands` por `pabellon_id` con `mapa_x` no nulo.
**Escrituras:**

| Tabla | Columnas |
|---|---|
| `standargentina` (RPC `crear_reserva_publica`, insert) | `feria_id, pabellon_id, stand_id, empresa_stand, cuit, responsable, rubro, telefono, mail, plan_contratado, descripcion, requerimientos, tipo_tramite, comprobante_url, estado_registro='pendiente', token_acceso` (token generado por la RPC) |
| `stands` (update dentro de la RPC) | `estado='reservado'` / `'pagado'` |

**Estado:** **resuelto 2026-12-11**: guarda con `crear_reserva_publica` (fallback directo si la RPC no existe), escribe `descripcion` y `pabellon_id`, y la RPC genera `token_acceso`. Sigue creando filas nuevas (no actualiza invitaciones), por lo que la deduplicación por mail/CUIT queda pendiente.

### 2.4 `adminstand.html` — Portal del expositor

**Entrada:** `?token=<token_acceso>` (vía principal, implementada 2026-12-11) o login contra `standargentina` por `mail` + `password` (fallback; al 2026-12-11 ningún expositor tiene contraseña). El token se guarda en `sessionStorage` y se limpia al cerrar sesión; la URL se limpia con `history.replaceState`.
**Lecturas iniciales:** `standargentina` + `stands(numero, pabellon_id)`; luego `standproductos`, `documentacion_stand`, `comunicaciones`.

| Operación | Tabla | Columnas |
|---|---|---|
| Perfil (`guardarOrganizacion`) | `standargentina` | `rubro, descripcion, mail, telefono, whatsapp, web, direccion` |
| Color (`guardarColor`) | `standargentina` | `color` |
| Categorías y layout (`guardarCategoriasYLayout`) | `standargentina` | `categorias, filas_vidriera, columnas_vidriera, tipografia_etiqueta, estilo_borde, color_etiqueta_fondo, color_etiqueta_texto` |
| Productos (`guardarProducto`) | `standproductos` | `expositor_id, codigo, nombre, precio, descripcion, disponibilidad, promocion, video_url, brochure_url, aplicaciones` |
| Presentaciones | `presentaciones_stand` | `expositor_id, tipo, titulo, descripcion, fecha, hora, lugar` |
| Reuniones | `reuniones_stand` | `expositor_id, tipo, titulo, contraparte, fecha, hora, estado` |
| Documentos (`guardarDocumento`) | `documentacion_stand` | `expositor_id, titulo, tipo, url_pdf` |
| Mensajes | `comunicaciones` | select individual/broad; `leido` vía RPC `marcar_mensaje_leido` |

**Contrato de identidad:** el registro se identifica por `standargentina.id` (`expositorActual.id`). **Acceso implementado:** token de `standargentina.token_acceso` vía `adminstand.html?token=…`; el login email/contraseña queda como fallback y hoy es inalcanzable porque nadie provisiona `password`. **Caveat de seguridad:** con el RLS actual la publishable key puede leer `standargentina` (verificado: 5 filas), así que el token no es un secreto hasta cerrar las políticas.

### 2.5 `catalogostand.html` — Vidriera pública

**Entrada:** `?feria=<uuid>` obligatorio. Si falta, muestra un mensaje pidiendo escanear el QR; ya no hay UUID hardcodeado.
**Lecturas:**

| Tabla | Filtro | Campos usados |
|---|---|---|
| `pabellones` | `feria_id` | `id, nombre, tipo` |
| `stands` | `pabellon_id` | `id, numero, rubro` |
| `vw_expositores_publicos` | `stand_id` | `empresa_stand, logo, rubro, descripcion, direccion, telefono, mail, web, whatsapp`; fallback directo a `standargentina` si la vista no existe (migración sin aplicar) |
| `standproductos` | `expositor_id` | `codigo, nombre, descripcion, disponibilidad, precio, promocion, financiacion, foto_1_url, foto_2_url, foto_3_url, video_url, brochure_url, aplicaciones` |

**Visibilidad:** la vista solo expone expositores `estado_registro='activo'` y usa `coalesce(descripcion, descripcion_org)`; los stands libres se muestran como "Stand sin expositor". `stands.rubro` existe y se usa como sector.
**NEX** es texto estático: no invoca `asistente-ia`.

---

## 3. Contrato de columnas

### `standargentina` (núcleo)

| Columna | Escribe | Lee | Invariante |
|---|---|---|---|
| `id` | Supabase | todas | PK |
| `feria_id` | panelorg, reserva, seleccionar | panelorg, reserva | debe existir en `ferias` |
| `pabellon_id` | panelorg (invitación), reserva | reserva, adminstand (join) | **falta en `seleccionar-stand`** |
| `stand_id` | panelorg, reserva, seleccionar | adminstand, catalogostand | debe ser único por feria |
| `empresa_stand` | todos | panelorg, adminstand, catalogostand | obligatorio |
| `cuit` | panelorg, reserva, seleccionar | panelorg, adminstand | usado como identidad en el flujo viejo |
| `mail` | todos | adminstand (login), catalogostand | **debería ser único** |
| `password` | **nadie** | adminstand (login) | **sin provisión** |
| `token_acceso` | panelorg | reserva | único, sin vencimiento |
| `descripcion` | reserva, adminstand | catalogostand | **`seleccionar-stand` escribe `descripcion_org`** |
| `descripcion_org` | seleccionar | nadie | columna huérfana |
| `productos_servicios` | panelorg | nadie | redundante con `standproductos` |
| `logo` | **nadie** | catalogostand | **sin campo en el formulario** |
| `color` | adminstand | nadie | sin efecto en el catálogo |
| `categorias` … `color_etiqueta_texto` | adminstand | adminstand | config de etiquetas |
| `estado_registro` | panelorg, reserva, seleccionar | panelorg | ver máquina de estados |

### `standproductos`

| Columna | Escribe | Lee |
|---|---|---|
| `codigo, nombre, precio, descripcion, disponibilidad, promocion, video_url, brochure_url, aplicaciones` | adminstand | adminstand, catalogostand |
| `foto_1_url, foto_2_url, foto_3_url` | **nadie** | catalogostand |
| `financiacion` | **nadie** | catalogostand |

### `stands`

| Columna | Escribe | Lee |
|---|---|---|
| `numero, fila, columna, codigo_etiqueta` | panelorg | panelorg, reserva, seleccionar, adminstand, catalogostand |
| `mapa_x, mapa_y` | panelorg | panelorg, seleccionar |
| `estado` | reserva, seleccionar | reserva, panelorg (pin), **catalogostand no lo usa** |

---

## 4. Máquinas de estado

**Expositor (`standargentina.estado_registro`):**

```
pendiente_invitacion ──(reserva por token)──▶ pendiente ──(aprobar)──▶ activo
        │                                        ▲
        └──(alta manual en panelorg)─────────────┘
```

- `pendiente_invitacion`: fila fantasma creada por la invitación.
- `pendiente`: el expositor completó la reserva.
- `activo`: aprobado por el organizador; debería poder ingresar a `adminstand`.
- No existe `rechazado` ni `suspendido`.

**Stand (`stands.estado`):**

```
libre ──(reserva)──▶ reservado ──(pago)──▶ pagado
```

- `panelorg` genera stands sin `estado` explícito (queda `null`/default).
- `catalogostand` ignora el estado.

---

## 5. Invariantes que el contrato debería garantizar

1. Un `stand_id` pertenece a un solo expositor activo por feria.
2. `standargentina.pabellon_id = stands.pabellon_id` para el `stand_id` elegido.
3. `standargentina.feria_id = pabellones.feria_id` para el pabellón elegido.
4. `mail` único por feria (o global) para permitir login.
5. `token_acceso` único y con vencimiento.
6. Ningún expositor `activo` sin `password` (o sin mecanismo de acceso alternativo).
7. `catalogostand` solo muestra stands con expositor `activo`.
8. Los productos visibles tienen al menos `codigo` y `nombre`; las fotos son opcionales.
9. Ninguna regeneración de stands puede dejar `stand_id` huérfanos.

---

## 6. Fricciones actuales (contrato observado vs deseado)

| # | Fricción | Impacto |
|---|---|---|
| 1 | `seleccionar-stand` no escribe `pabellon_id` | **resuelto 2026-12-11**: la RPC y el fallback escriben `pabellon_id` |
| 2 | `descripcion` vs `descripcion_org` | **resuelto 2026-12-11**: ambos flujos escriben `descripcion`; la vista coalesce filas viejas |
| 3 | Nadie provisiona `password` | login email/contraseña inalcanzable; mitigado con acceso por token (5/5 expositores con token, 0/5 con contraseña) |
| 4 | Link mágico sin `pabellon` | **resuelto 2026-12-11**: `copiarLinkMagico(token, pabellonId)` agrega `pabellon` |
| 5 | "Link Reserva" con contrato de `seleccionar-stand` apuntando a `reserva-stand` | **resuelto 2026-12-11**: el botón de invitación sigue usando `reserva-stand`; se agregó “Copiar Link Público de Reserva” → `seleccionar-stand` |
| 6 | `reserva-stand` con SyntaxError | **resuelto 2026-12-11**: bloque duplicado eliminado y página adaptada a RPC; compila |
| 7 | `catalogostand` con UUID hardcodeado | **resuelto 2026-12-11**: sin `?feria` muestra un mensaje; usa la vista pública y filtra activos |
| 8 | `logo` y fotos de producto sin escritor | catálogo sin imágenes |
| 9 | `comunicaciones` filtrado por grupo | **resuelto 2026-12-11**: mensajes individuales por `destinatario_expositor_id`; broad por grupo y feria. El `leido` de un broad sigue compartido |
| 10 | `planos_feria`/`planos_mantenimiento` sin escritor | **resuelto 2026-12-11**: ya se escriben desde panelorg; `planos_feria` con `tipo='predio'` actualiza `ferias.plano_url` |
| 11 | `stands.rubro` leído en `catalogostand` | **verificado 2026-12-11**: la columna existe en `stands`; no es una fricción |
| 12 | `panelorg` aprueba sin garantizar `password` | `enviar-acceso-expositor` no puede completar el acceso |

---

## 7. Contrato canónico propuesto

### 7.1 Un solo flujo de reserva

Elegir **token** como flujo principal (permite pre-asignar feria, pabellón y trazabilidad):

```
panelorg invita → standargentina (pendiente_invitacion, token, feria_id, pabellon_id)
   → reserva-stand.html?token&feria&pabellon
   → completa datos y elige stand
   → standargentina (pendiente, stand_id, descripcion) + stands.estado
   → panelorg aprueba → activo + password/token de acceso
   → adminstand.html
```

`seleccionar-stand.html` queda como **reserva pública sin invitación**, pero debe escribir el mismo contrato:

- `pabellon_id` obligatorio.
- `descripcion` (no `descripcion_org`).
- `token_acceso` generado en el servidor/cliente al crear la fila.
- Deduplicar por `mail` + `feria_id` antes de insertar.

### 7.2 Contrato de acceso a `adminstand`

Elegir **una** de estas dos opciones y documentarla:

- **A. Password:** `panelorg` (o la Edge Function de acceso) genera una contraseña temporal, la guarda hasheada y la envía por mail. Requiere RPC de login y cambio obligatorio.
- **B. Token de sesión:** el mail lleva `adminstand.html?token=…`; la página valida el token contra `standargentina.token_acceso` y lo usa como sesión de corta duración. No requiere `password`.

**Implementado el 2026-12-11: B** (token de acceso). El email/contraseña queda como fallback para cuando se provisionen contraseñas. Pendiente: vencimiento/rotación de token y RLS que impida leerlo desde fuera.

### 7.3 Contrato de URLs (definitivo)

| Emisor | URL | Destino |
|---|---|---|
| panelorg, link mágico | `reserva-stand.html?token=<t>&feria=<slug>&pabellon=<uuid>` | reserva-stand |
| panelorg, reserva pública | `seleccionar-stand.html?feria=<slug>&pabellon=<uuid>` | seleccionar-stand |
| panelorg, catálogo | `catalogostand.html?feria=<uuid>` | catalogostand |
| mail de acceso | `adminstand.html?token=<t>` | adminstand |
| QR público | `catalogostand.html?feria=<uuid>` (sin fallback hardcodeado) | catalogostand |

### 7.4 Contrato de visibilidad del catálogo

```js
// stands + expositor activo únicamente
.from('standargentina')
.select('*, stands!inner(numero, codigo_etiqueta, pabellon_id)')
.eq('feria_id', feriaId)
.eq('estado_registro', 'activo')
```

Y en `standproductos`, exigir `codigo` y `nombre`; el resto es opcional.

---

## 8. Checklist para implementar el contrato

- [x] Acceso de `adminstand` por token (`?token=`) implementado; email/contraseña como fallback (2026-12-11).
- [x] Corregir el `</div>` de `seccionLogin`, quitar `loginCuit`/`cuitActual` y renombrar `adminCuit` a `adminMail` (2026-12-11).
- [x] Arreglar el doble `const pabellon` y el código huérfano de `reserva-stand`; adaptado a RPC (2026-12-11).
- [x] Agregar `pabellon` al link mágico (2026-12-11).
- [x] Separar el link público (`copiarLinkReservaPublica` → `seleccionar-stand`) del link de invitación (`copiarLinkReserva` → `reserva-stand` + token) (2026-12-11).
- [x] Unificar `descripcion` y agregar `pabellon_id` en `seleccionar-stand`; guarda con `crear_reserva_publica` (2026-12-11).
- [x] Implementar `guardarPlanoFeria` / `guardarPlanoMant` / `abrirPopupNuevoPlanoMant` / `eliminarPlanoMant` (2026-12-11).
- [x] Quitar el UUID hardcodeado de `catalogostand` y usar `vw_expositores_publicos` (solo activos) (2026-12-11).
- [ ] Agregar `logo` y `foto_1..3` al formulario de `adminstand`.
- [x] Filtrar `comunicaciones` por expositor: selector de destinatario, `destinatario_expositor_id` y broad por feria (2026-12-11).
- [x] Adaptar `panelorg.html` y `adminstand.html` a RPC + header `x-panel-token` (2026-12-11).
- [x] Versionar RLS: `supabase/migrations/20261211000000_rls_stand.sql` (modo estricto apagado; ver sección 9).
- [ ] Aplicar constraints de unicidad (`stand_id`, `mail`, `token_acceso`) en Supabase.

---

## 9. RLS y sesiones de panel (2026-12-11)

Migración: `supabase/migrations/20261211000000_rls_stand.sql`. Probada en PostgreSQL 15 con 45 políticas: modo legacy y estricto, login, RLS, triggers y RPCs de reserva.

- **Interruptor:** `public.seguridad_panel.modo_estricto` arranca en `false`. Con `false`, las políticas reproducen el acceso actual. Se activa con `update public.seguridad_panel set modo_estricto = true;`.
- **Sesión:** token de 256 bits en el header `x-panel-token`; en `panel_sesiones` solo se guarda el SHA-256; vence a las 12 h. CORS de Supabase permite el header (verificado).
- **Login RPCs:** `login_organizador(email, password)`, `login_expositor_token(token)`, `login_expositor_password(email, password)`, `cerrar_sesion_panel()`, `panel_yo()`.
- **Catálogo público:** `vw_expositores_publicos` (solo `estado_registro='activo'`, sin `password`, `token_acceso` ni `clave_acceso_organizador`).
- **Reservas:** `datos_reserva_token(token)`, `crear_reserva_publica(feria, pabellon, stand, datos)`, `completar_reserva_token(token, feria, pabellon, stand, datos)`. Son `security definer` y validan feria/pabellón/stand.
- **Mensajes:** `marcar_mensaje_leido(id)` reemplaza el update directo. El organizador puede elegir un expositor individual (`destinatario_expositor_id`) o enviar al grupo de la feria; el expositor ve sus individuales + los broad de su feria/globales.
- **Triggers:** un expositor no puede cambiar `estado_registro`, `token_acceso`, `stand_id`, `feria_id`, `password`, etc.; un organizador no puede cambiar `password_hash` ni los campos de licencia.
- **Para activar:** las cinco páginas están adaptadas (2026-12-11): login por RPC, header `x-panel-token`, sesión en `sessionStorage`, reservas por RPC y catálogo por vista pública. Antes de activar, aplicar y probar la migración con `modo_estricto=false`; los QR deben incluir `?feria=<uuid>`.
- **Limitaciones:** contraseñas en texto plano, sin rate limiting; el `leido` de los mensajes broad sigue siendo compartido entre expositores (los individuales no).

---

*Contrato relevado del código al 2026-12-11. Cualquier cambio de columna o de URL debe actualizar este documento y las cinco páginas a la vez.*
