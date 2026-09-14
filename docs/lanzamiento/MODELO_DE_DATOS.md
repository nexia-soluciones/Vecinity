# 🗄️ Vecinity — Modelo de datos, cómo se conecta y cómo migrar otro sistema

> **Para:** Dani y el equipo técnico de la villa que migra
> **Fecha:** 2026-09-11 · leído directo de la BD de producción (schema `vecino`)
> **Guía operativa del lanzamiento:** [`VILLA_NUEVA.md`](VILLA_NUEVA.md)

---

## 1. Arquitectura

```mermaid
flowchart LR
  subgraph Nube["VPS Nexia"]
    APP["App Next.js 16<br/>vecinity.nexiasoluciones.com.mx"]
    DB[("Supabase self-hosted<br/>schema vecino")]
    N8N["n8n<br/>bot Caty"]
    ST[("Storage<br/>vecino-*")]
  end
  TG["Telegram"]
  ORIN["Orin en la caseta<br/>access-bridge"]
  HIK["Hikvision<br/>pluma RFID + rostro"]
  PB["print-bridge<br/>Mac de Juan + Zebra"]

  APP -- "RPC / PostgREST (JWT del usuario)" --> DB
  APP -- "Server Actions (service role)" --> DB
  APP --> ST
  TG -- webhook --> N8N -- "RPC bot_* (token)" --> DB
  DB -- "pg_net: SOS, saldo, avisos" --> TG
  ORIN -- "poll HTTPS saliente (token)" --> DB
  ORIN -- "SDK / ISAPI en la red local" --> HIK
  PB -- "poll print_take_* (service role)" --> DB
```

- **79 tablas**, **RLS activo en todas** (135 políticas) y **201 funciones** (casi todas `SECURITY DEFINER`).
- **Migraciones:** `supabase/migrations/001…096`. Todo cambio de estructura entra por ahí.
- **Nada del hardware abre puertos:** la Orin y el print-bridge **consultan** la BD (patrón tabla-cola). La BD nunca llama al hardware.
- **Buckets:** `vecino-comprobantes`, `vecino-evidencias`, `vecino-recibos` y `vecino-tarjetas` son **públicos**; `vecino-ine` es **privado**.
  Las fotos de rostro **no** van a Storage: viven en la BD (`face_enrollments.photo_b64`).

---

## 2. Reglas del modelo (lo que hay que saber antes de leer las tablas)

1. **Multi-villa por `colonia_id`.** Casi toda tabla lo lleva y su política RLS filtra por
   `vecino.my_colonia_id()`, que sale del perfil del usuario. **Una villa nueva no necesita ni tablas ni schema nuevos.**
2. **Helpers de identidad** (SECURITY DEFINER, sin recursión de RLS): `my_colonia_id()`, `my_role()`, `my_house_id()`
   (la casa donde **vive**), `my_finance_house_ids()` (donde vive **más** las que tiene como dueño), `is_admin()`
   (rol `admin` o `comite`), `is_guard()`, `is_door_operator(dispositivo)`.
3. **Las escrituras de negocio pasan por RPC**, no por INSERT directo desde el cliente: la regla vive en la BD y
   la usan igual la app, Caty y la caseta.
4. **Tres familias de RPC por quién llama:**
   - usuario con sesión (JWT) → `registrar_abono`, `crear_reserva`, `reportar_incidencia`…
   - **bot y hardware con token** (`bot_config.token`) → `bot_*`, `rfid_*`, `face_sync_plan`/`face_mark`, `caseta_*`
   - **crons con token** → `cron_generar_cobros`, `cron_aplicar_recargos`, `cron_pagos_recurrentes`
5. **Saldo de la casa: `houses.saldo` POSITIVO = debe; NEGATIVO = a favor.** Es un valor **guardado**, no
   calculado: cada RPC que mueve dinero lo ajusta en la misma transacción. **Insertar filas en `transactions`
   no mueve el saldo.**
6. **Los usuarios nacen por invitación.** `auth.users` → trigger `handle_new_user` (sólo si
   `user_metadata.app = 'vecino'`) → `profiles` como residente pendiente; el onboarding lo liga a la villa y la casa de la invitación.

---

## 3. Tablas por módulo

Los números entre paréntesis son de **Villa Catania** a hoy.

### A. Núcleo — villa, casas y personas
| Tabla | Qué guarda | Llaves y relaciones |
|---|---|---|
| **`colonias`** | La villa y **todas sus reglas**: cuota, día límite, recargo, umbrales (alerta, reserva, servicios, suspensión RFID), tope de multa, precios y frentes de credencial, **datos del recibo** (`razon_social`, `recibo_*`) y **casa de escalamiento** de Caty (migr. 097) | raíz de todo; `slug` único |
| `zones` | Secciones o calles, con capitán | → colonias; `captain_id` → profiles |
| **`houses`** (118) | Casa: número, calle, propietario, teléfonos, rentada, **saldo**, estatus, estado físico, override RFID | → colonias, zones · **único (colonia_id, numero)** |
| **`profiles`** (126) | Usuario de la app: rol, casa donde vive, Telegram, aprobación | `id` = `auth.users.id` · → colonias, houses · `telegram_chat_id` único |
| `house_members` | Dueño que **no** vive en la casa (código PROP) | casa ↔ perfil, `relacion='propietario'` |
| **`invitations`** (126) | Códigos de alta (`CAT-128`, `PROP-128`) | → colonias, houses · **`token` único global** |
| `house_tenancy_log` | Historial de rotación de inquilinos | trigger en houses |
| `committee_members` | Cargos del comité por periodo | → profiles, proposals |
| `privacy_notices` / `privacy_acceptances` | Aviso de privacidad por villa y quién lo aceptó | una versión activa por villa |
| `telegram_link_tokens` | Token de un solo uso para ligar Telegram | → profiles |
| `soporte_acceso_log` | Bitácora de recuperación de cuentas por el comité | |

### B. Finanzas
| Tabla | Qué guarda | Llaves y relaciones |
|---|---|---|
| **`transactions`** (3,241) | **El libro mayor por casa**: `cargo` / `abono` / `ajuste`, estado de aprobación, comprobante, folio, OCR | → houses · único (house_id, concepto) para `Mantenimiento YYYY-MM` y `Recargo YYYY-MM` · único (colonia, banco_hash) |
| `payments` | Cobros con folio heredados del sistema viejo | único (colonia, folio) |
| `folio_counters` | Siguiente folio de recibo por villa (arranca en 2000) | una fila por villa |
| `payment_plans` | Convenios de pago; un convenio **activo** protege a la casa de restricciones y suspensión | → houses |
| `colonia_expenses` | Gastos de la villa con comprobante | → expense_categories (por nombre), improvement_projects |
| `expense_categories` / `expense_cat_map` | Categorías y palabras clave aprendidas del banco | por villa |
| `bank_uploads` → `bank_movs` | Estados de cuenta cargados y sus movimientos | dedupe por `banco_hash` |
| `bank_ref_map` | Referencia bancaria → casa, **aprendida** al conciliar | único (colonia, ref_key) |
| `recurring_bills` / `recurring_bill_events` | Pagos fijos de la villa y su seguimiento por periodo | |
| `fund_snapshots` | Foto periódica del fondo (para tendencia) | |

### C. Multas y reglamento
| Tabla | Qué guarda | Llaves y relaciones |
|---|---|---|
| **`incident_reports`** | Reporte → amonestación, propuesta o multa; evidencia con hora del servidor y geo, placa y OCR | infractor/reportante → houses · → fine_categories · `transaction_id` → el cargo de la multa |
| `report_evidence` | Evidencias adicionales | → incident_reports |
| `fine_categories` | Tipos de multa con monto base | → reglamento (artículo) |
| **`reglamento`** (114) | Artículos del reglamento; Caty los busca | único (colonia, num) |

### D. Caseta — vehículos, visitas y servicios
| Tabla | Qué guarda | Llaves y relaciones |
|---|---|---|
| **`vehicles`** (311) | Vehículos por casa, placa, tarjeta RFID, aprobación | → houses, vehicle_brands, vehicle_models · **único (colonia, placa)** |
| `vehicle_brands` / `vehicle_models` | Catálogo **global** (compartido por todas las villas) | marca con nombre único |
| **`visitors`** | Pase de visita (token público), fotos de INE y placas, entrada/salida, guardia | → houses · → card_requests (tarjeta de visita frecuente) |
| `packages` | Paquetería recibida y entregada | → houses |
| `service_providers` / `external_services` | Proveedores recurrentes por casa y su bitácora de entradas | |
| `general_services` | Servicios de la villa (jardinería, pipa…) | |
| `guard_shifts`, `vigilantes` | Turnos de caseta y vecinos vigilantes | |

### E. Áreas comunes
| Tabla | Qué guarda | Llaves y relaciones |
|---|---|---|
| `common_areas` | Alberca, terraza… con horario, aforo, costo, depósito y aprobación automática | único (colonia, nombre) |
| **`reservations`** | Reserva y ciclo de llave (quién entregó y devolvió en caseta) | → common_areas, houses |
| `parking_spots` / `parking_availability` / `parking_reservations` | Estacionamiento | |

### F. Acceso físico (pluma, rostro, puerta)
| Tabla | Qué guarda | Llaves y relaciones |
|---|---|---|
| **`rfid_tags`** (198) | **Espejo** de lo que hay en el panel Hikvision: tarjeta, casa, vehículo, estado, `enrolled_at` | → houses, vehicles · único (colonia, codigo_tag) |
| `rfid_panel_log`, `access_events`, `access_suspensions` | Bitácoras de acceso y suspensiones | |
| **`puentes`** | Las casetas (Orin): villa, nombre, **token en sha256**, latido y la marca de transición (migr. 098) | → colonias · una caseta activa por villa; el token decide qué ve esa caseta |
| `rfid_service` | Latido viejo de la Orin | ⚠️ **obsoleta desde la migr. 098**: el latido vive en `puentes.last_seen_at`, una fila por caseta |
| `rfid_inventory` | Inventario de tarjetas de la primera campaña | ⚠️ **sin colonia** (lo reemplazó `card_inventory`) |
| `face_enrollments` | Rostros para la terminal peatonal (foto en la BD) | → houses · ⚠️ sin colonia (se deriva de la casa) |
| `camera_state` / `door_commands` | Cámara en vivo y cola de aperturas remotas | ⚠️ un dispositivo por nombre; `door_commands` sin colonia |
| `cameras`, `camera_events` | Cámaras IP (diseño, uso mínimo) | |

### G. Credenciales PVC
`card_requests` (solicitud: vehicular, peatonal o visita, con pago) → `print_jobs` (cola de impresión) →
`card_inventory` (serial físico asignado, único por villa) → `card_deliveries` (entrega firmada con INE).
Un trigger en `card_deliveries` crea el `rfid_tags` correspondiente.

### H. Seguridad vecinal
`sos_events` (trigger → Telegram al comité, capitán y vigilantes de **esa** villa), `alerts`, `safe_points`, `security_reports`.

### I. Gobierno y comunidad
`proposals` → `votes` (un voto por casa), `proposal_documents`, `improvement_projects` → `project_documents`,
`assemblies` → `assembly_attendance`, `comunicados`, `condition_logs` (actualiza `houses.estado_fisico`),
`recognitions`, `marketplace_listings`, `neighbor_services`.

### J. Bot y notificaciones
| Tabla | Qué guarda |
|---|---|
| `notifications` | Bitácora de avisos enviados (también sirve para que un aviso no salga dos veces) |
| `bot_config` | ⚠️ **Una fila**: el token de bot/hardware, **compartido por todas las villas**. Su `casa_escalacion` quedó obsoleta en la migr. 097 (ahora vive en `colonias`) |
| `bot_sessions` | Estado de la conversación con Caty por chat |

---

## 4. Diagrama de relaciones (núcleo)

```mermaid
erDiagram
  colonias ||--o{ zones : tiene
  colonias ||--o{ houses : tiene
  colonias ||--o{ invitations : emite
  zones ||--o{ houses : agrupa
  houses ||--o{ profiles : "vive (house_id)"
  houses ||--o{ house_members : "dueño externo"
  profiles ||--o{ house_members : ""
  houses ||--o{ transactions : "libro mayor"
  houses ||--o{ payment_plans : convenio
  houses ||--o{ vehicles : tiene
  vehicles ||--o{ rfid_tags : "tarjeta"
  houses ||--o{ rfid_tags : ""
  houses ||--o{ visitors : recibe
  houses ||--o{ reservations : reserva
  common_areas ||--o{ reservations : ""
  houses ||--o{ incident_reports : infractora
  fine_categories ||--o{ incident_reports : tipo
  reglamento ||--o{ fine_categories : "artículo"
  incident_reports }o--|| transactions : "cargo de multa"
  houses ||--o{ card_requests : solicita
  card_requests ||--o{ print_jobs : imprime
  card_requests ||--o{ card_inventory : serial
  print_jobs ||--o| card_deliveries : entrega
  houses ||--o{ face_enrollments : rostros
```

**Borrados en cascada:** borrar una `colonia` arrastra casi todo (`ON DELETE CASCADE`); borrar una `house`
arrastra sus transacciones, vehículos, reservas y visitas. **Nunca se borran casas ni villas con historia:**
se marcan. Varias FK de credenciales (`card_*`, `print_jobs`) **no** tienen cascada y bloquean el borrado.

---

## 5. Cómo se mueven los datos (flujos)

**Alta de vecino.** `invitations.token` → la app lo valida (en mayúsculas) → `auth.admin.createUser` con
`app='vecino'` → trigger `handle_new_user` → `profiles` → se liga `colonia_id` y `house_id`, queda **aprobado**
(el código prueba identidad) → `invitations.accepted_at`. Un código `PROP-` crea `house_members` en lugar de `house_id`.

**Dinero.**
- *Cargo:* `generar_cobros_mensuales` / `aplicar_recargos` (botón del comité, sólo su villa) o multa o tarjeta → fila `cargo` en `transactions` **y** `houses.saldo += monto`.
- *Abono:* el vecino sube comprobante (`registrar_abono`, con OCR) → fila `abono` **pendiente** → el comité aprueba con `resolver_transaccion` → `saldo -= monto`, folio (`siguiente_folio`) y recibo PDF.
- *Banco:* `subir_corte_banco` → `bank_movs` (dedupe por hash) → `conciliar_abono` / `conciliar_auto` (usa lo aprendido en `bank_ref_map`) → abono aprobado.
- El `estatus` de la casa se recalcula con el saldo; `en_convenio` se respeta.

**Multa.** `reportar_incidencia` (la app corre OCR de placa sobre la foto) → `procesar_incidencia_auto`
empata la placa contra `vehicles` → 1.ª vez **amonestación**, reincidencia **propuesta** → `votar_resolucion` (un voto del comité) → cargo en `transactions`.

**Credencial → pluma.** `card_requests` → pago validado → `print_jobs` → print-bridge (`print_take_selected`)
→ `card_inventory` asigna el serial → `rfid_tags` → la Orin la da de alta en el panel (`rfid_reconcile_plan` → `rfid_mark`) → entrega firmada en `card_deliveries`.

**Suspensión por adeudo (sólo vehicular).** Cada 10 min la Orin pide `rfid_reconcile_plan`: suspende si
`saldo ≥ colonias.umbral_suspension_rfid`, sin convenio activo y override en `auto`; reactiva al pagar;
`rfid_override` del comité gana. **El acceso peatonal (rostro) nunca se suspende.**

**SOS.** INSERT en `sos_events` → trigger `notify_sos` → `_sos_destinatarios` (comité, capitán de la zona y vigilantes **de esa villa**) → `tg_send` por `pg_net`.

**Telegram.** La app genera un token de un solo uso → `t.me/<bot>?start=vecino_<token>` → Caty llama
`telegram_link_consumir` → `profiles.telegram_chat_id` (único; si el chat era de otro perfil, se transfiere y se avisa).

---

## 6. Deuda para operar varias villas (detalle técnico)

Resumen operativo en la sección 1 de `VILLA_NUEVA.md`. Aquí, dónde vive cada cosa:

| Punto | Dónde | Propuesta |
|---|---|---|
| ✅ Recibo con nombre y cuenta fijos | corregido en la migr. 097 | el PDF lee `colonias.razon_social`, `recibo_telefono`, `recibo_banco`, `recibo_cuenta` y `recibo_clabe` de la villa del abono; sin cuenta no imprime ninguna |
| ✅ Hardware sin villa | corregido en la migr. 098 | `vecino.puentes` (una caseta activa por villa, token en sha256) + `_puente(token) → villa`; las 11 funciones del puente filtran por ella y el latido vive en `puentes.last_seen_at` (`rfid_service` quedó obsoleta) |
| ✅ Avisos RFID a todas las villas | corregido en la migr. 098 | `rfid_notify` avisa al comité de la villa de la caseta |
| ✅ Copia local con datos de otras villas | corregido en la migr. 098 | `caseta_pull` y `caseta_replay` sólo leen y escriben la villa de la caseta (antes bajaba casas, propietarios y teléfonos de todas) |
| ✅ El comité alcanzaba el acceso físico de otra villa | corregido en la migr. 098 | `rfid_panel_data`, `face_panel_data`, `face_review`, `face_retire`, `rfid_set_override`, `rfid_set_umbral` y `baja_vehiculo_comite` filtran por `my_colonia_id()`; `face_photo`/`face_retire` cambiaron el `NOT IN` (que un perfil sin casa desactivaba por NULL) por `_face_alcanza()` con EXISTS |
| ✅ Escalamiento de Caty | corregido en la migr. 097 | `bot_escalar` lee `colonias.casa_escalacion` (vacía = sólo el comité); `bot_config.casa_escalacion` quedó obsoleta |
| ✅ Puerta remota | corregido en la migr. 098 | el CHECK que sólo permitía el dispositivo `peatonal` se relajó; `bridge_fast_poll`, `door_mark` y `camera_push` atienden únicamente los dispositivos cuya `camera_state.colonia_id` es la de la caseta |
| Crons cobran a todas | `cron_generar_cobros` / `cron_aplicar_recargos` recorren **todas** las colonias | `colonias.activa` o excluir la demo; hoy los crons están apagados |
| Un solo bot | `tg_send` tiene el token de Caty **dentro de la función** | si algún día hay bot por villa: leerlo de un secreto por colonia. Mientras tanto, **no** copiar el cuerpo de `tg_send` a documentos ni a git |
| Inventario viejo | `rfid_inventory` sin colonia | congelado; todo lo nuevo va por `card_inventory` |

---

## 7. Migrar una villa que ya tiene sistema

### 7.1 Lecciones de la migración de Catania (Django → Vecinity, jun-2026)
1. **Paridad de funciones antes de anunciar.** El despliegue técnico no es el lanzamiento: nadie migra si pierde algo que ya usaba.
2. **Los usuarios NO se migran.** Las contraseñas del sistema viejo no son compatibles y los correos venían con
   basura (**6 de 124** eran reales; 111 decían `'nan'`). Se migran **casas** y se reparte **un código por casa**.
3. **Los saldos se migran como foto, con fecha.** Se importa el saldo vigente de cada casa y se cuadra el **total**
   contra el sistema viejo (en Catania: $64,761 contra $65,061, **una** casa de diferencia, que se confirmó con el comité).
   Antes del arranque se pide un **segundo export** para los pagos que entraron entre la foto y el cambio.
4. **El signo del saldo se confirma con ejemplos.** Cada sistema lo usa distinto; aquí positivo = debe.
5. **Los archivos no viajan solos.** El sistema viejo guardaba rutas relativas (`evidencias/IMG_9660.jpeg`): hubo que
   subirlas a Storage con la **misma ruta** y reescribir la URL; las vacías, a `NULL` (si no, quedan ligas rotas).
   Los comprobantes que no se podían ligar a su transacción se quedaron fuera.
6. **Lo transitorio no se migra:** bitácoras de visitas, reservas pasadas, turnos y paquetes entregados.
7. **Excel miente sin avisar:** voltea fechas `DD/MM` cuando el día ≤ 12, se come ceros a la izquierda (`007` → `7`) y
   convierte folios en número. Se valida **por forma** y ante la duda se rechaza el renglón.
8. **El sistema viejo queda en solo lectura** con una página de "nos mudamos", reversible.

### 7.2 Qué pedirle al sistema actual
Un export **completo** (idealmente respaldo de la BD, o CSV por entidad) con: casas y propietarios, saldos a una fecha,
movimientos (cargos y abonos) del año o del periodo que quiera conservar el comité, vehículos y placas, tarjetas o
tags de acceso ya dados de alta, multas o incidencias abiertas, reglamento y catálogos, y archivos (comprobantes y evidencias).
**Pedir también su diccionario de estados** (cómo nombran "pagado", "pendiente", "en convenio") para el mapeo a nuestros enums.

### 7.3 Orden de carga
Respeta las llaves foráneas; cada paso usa los `uuid` del anterior. Se genera con un script que mantiene el mapa
`id_viejo → uuid_nuevo` (patrón `scripts/migrate.py`, que escribe payloads para `/pg/query` en 4 etapas).

| Paso | Tabla(s) | Notas |
|---|---|---|
| 1 | `colonias` | con `cuota_mensual = 0` hasta el arranque |
| 2 | `zones` | al menos una |
| 3 | `houses` | con **saldo explícito**; `numero` como texto normalizado (sin espacios, con ceros) |
| 4 | `vehicle_brands` / `vehicle_models` | **ya existen** (catálogo global): empatar por nombre, insertar sólo las que falten |
| 5 | catálogos: `common_areas`, `reglamento`, `fine_categories`, `expense_categories`, `recurring_bills`, `privacy_notices` | por villa |
| 6 | `vehicles` | placa normalizada; **único (colonia, placa)** → deduplicar antes |
| 7 | `transactions` (historial) | ver el cuidado del saldo abajo |
| 8 | `payments` + `folio_counters` | folio de arranque = último folio del sistema viejo |
| 9 | `payment_plans` | convenios vigentes, `activo = true` |
| 10 | `incident_reports` | sólo abiertas o del periodo acordado |
| 11 | `proposals` → `votes`, `colonia_expenses` | si el comité las quiere conservar |
| 12 | `rfid_tags` | **sólo si traen panel de acceso existente**, y **después** de resolver la deuda de hardware (sección 6) |
| 13 | `invitations` | una por casa, prefijo propio |
| — | `profiles` | **no se cargan**: nacen al usar el código |

### 7.4 Mapeo mínimo de campos
| Tabla | Obligatorios | Enums que hay que respetar |
|---|---|---|
| `houses` | `colonia_id`, `numero`, `saldo` | `estatus`: `al_corriente` · `con_adeudo` · `en_convenio` · `tipo_residente`: `propietario` · `arrendatario` |
| `transactions` | `colonia_id`, `house_id`, `tipo`, `monto`, `concepto`, `estado`, `created_at` (fecha original) | `tipo`: `cargo` · `abono` · `ajuste` · `estado`: `pendiente` · `aprobado` · `rechazado` |
| `vehicles` | `colonia_id`, `house_id`, `placa` | `estado`: `pendiente` · `aprobado` · `rechazado` |
| `incident_reports` | `colonia_id`, `infractor_house_id`, `descripcion`, `estado` | `pendiente` · `amonestacion` · `propuesta` · `multa` · `rechazado` · `sin_identificar` |
| `rfid_tags` | `colonia_id`, `house_id`, `codigo_tag`, `tipo`, `status` | `tipo`: `persona` · `vehiculo` · `visita` · `status`: `activo` · `suspendido` · `vencido` · `baja` |
| `invitations` | `colonia_id`, `house_id`, `token` (MAYÚSCULAS), `role` | `role`: `residente` (el comité se eleva después) |

### 7.5 Cuidados técnicos de la carga
- **El saldo no se deriva del historial.** Al cargar `transactions`, `houses.saldo` no se mueve. Se carga el saldo
  del sistema viejo **y** se compara contra `Σ cargos − Σ abonos aprobados` del historial importado; si no cuadra, se
  explica la diferencia (normalmente: historial parcial más un saldo inicial) antes de seguir. Si hace falta, se agrega una fila `ajuste` "Saldo inicial".
- **No duplicar el cargo del mes de arranque.** El botón de cobros se salta a las casas que ya tienen `Mantenimiento YYYY-MM`,
  y un índice único lo impide. Si el sistema viejo ya cobró el mes en curso, importar ese cargo **con exactamente ese concepto**.
- **Triggers vivos durante la carga:** `trg_notify_saldo` (en houses) avisa por Telegram al cruzar el umbral; en la
  carga nadie tiene Telegram ligado, pero conviene poner `umbral_saldo_alerta` al final. `trg_house_tenancy` escribe
  bitácora y `trg_marcar_mov_banco` (en transactions) liga movimientos bancarios.
- **`/pg/query` es atómico** y sólo devuelve el resultado de la última sentencia: cargar en bloques de ~1,000
  renglones (arriba de ~2,000 un payload grande revienta) y verificar con `SELECT` aparte.
- **Llaves únicas que muerden:** `houses (colonia, numero)`, `vehicles (colonia, placa)`, `invitations (token)` global,
  `transactions (colonia, folio)`, `rfid_tags (colonia, codigo_tag)`, `reglamento (colonia, num)`.
- **Archivos:** subir a `vecino-comprobantes` / `vecino-evidencias` con `x-upsert: true` y guardar la **URL completa** en la columna `*_url`.
  INE y datos sensibles van al bucket **privado** `vecino-ine`, nunca a uno público.

### 7.6 Verificación antes de repartir códigos
- [ ] Conteo por tabla contra el export (casas, vehículos, movimientos, multas)
- [ ] **Suma de saldos** contra el total del tesorero y lista de diferencias por casa
- [ ] 0 huérfanos (vehículos o movimientos sin casa)
- [ ] 5 casas revisadas **con el comité**, en la app, contra su sistema viejo
- [ ] Ninguna consulta devuelve datos de otra villa (probar con un usuario de la villa nueva, no con service role)
