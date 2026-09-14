# 🏘️ Vecinity — Cómo lanzar una villa nueva

> **Para:** Dani (lanzamiento en fraccionamientos nuevos)
> **De parte de:** Juan · **Fecha:** 2026-09-11
> **Versión técnica (tablas, relaciones y migración desde otro sistema):** [`MODELO_DE_DATOS.md`](MODELO_DE_DATOS.md)
> **Manuales por rol (para entregar a la villa):** [`../manual/`](../manual/) — vecino, administrador (comité), vigilante, vendedor.

---

## 0. La idea en una línea

Vecinity es **una sola app, una sola base de datos y un solo bot (Caty)** para todas las villas.
Cada villa es **una fila en `vecino.colonias`**; casas, vecinos, pagos y todo lo demás cuelgan de
esa fila por `colonia_id`, y la base de datos (RLS) impide que una villa vea a otra.

**Lanzar una villa nueva no es instalar nada: es sembrar su configuración y sus casas, y repartir
códigos de invitación.** El hardware de caseta (pluma RFID, puerta de rostro) es un proyecto aparte
con el socio instalador.

Hay dos caminos:

| Caso | Qué cambia |
|---|---|
| **Villa desde cero** (llevan todo en Excel, papel o WhatsApp) | Se siembra la villa con saldos iniciales. Sigue esta guía completa. |
| **Villa que ya tiene un sistema** (el caso del fraccionamiento que migra) | Igual que desde cero, **más** la extracción y carga de su historial. La sección 6 de [`MODELO_DE_DATOS.md`](MODELO_DE_DATOS.md) tiene el orden de carga y las lecciones de la migración de Catania. |

---

## 1. ⚠️ Lo que hay que resolver ANTES de la segunda villa real

Hasta hoy la única villa real es **Villa Catania** (hay además una demo, `Villa Aurora (DEMO)`, y un
residuo del sistema viejo, `Servicios y Áreas Comunes`, con 3 casas de servicio). Revisé la base de datos y el
código buscando lo que quedó amarrado a Catania. Esto es lo que encontré, ordenado por gravedad:

| # | Qué pasa | Por qué importa | Bloquea |
|---|---|---|---|
| **1** | ✅ **Corregido (migr. 097, 11-sep).** El recibo traía fijos el nombre, el teléfono, la cuenta Bancomer y la CLABE de Catania. Ahora los toma de la villa: `colonias.razon_social`, `recibo_telefono`, `recibo_banco`, `recibo_cuenta` y `recibo_clabe`. | Sin esos datos, el recibo imprime sólo el nombre de la villa y **ninguna** cuenta. | Ya no bloquea. Al dar de alta la villa hay que llenar esas columnas (paso 3). |
| **2** | ✅ **Corregido (migr. 098, 11-sep).** Cada caseta es una fila en `vecino.puentes` con **su propio token**, y el token dice de qué villa es: las 11 funciones del puente y 8 del lado del comité filtran por ella. También cerró tres huecos que ya existían: la copia local de la caseta bajaba casas, propietarios y teléfonos de **todas** las villas; cualquier caseta podía tomar la apertura de otra puerta; y el comité de una villa (incluida la cuenta demo de ventas) podía aprobar rostros, suspender tarjetas o borrar vehículos de otra. | La Orin de Catania sigue con el token viejo mientras dura la transición. Para una villa nueva: `puente_crear` entrega el token una vez y va al `.env` de su Orin. | Ya no bloquea. Faltan dos detalles en el código de la Orin: que mande el nombre de su cámara y que el aviso de rostros no diga «Villa Catania» fijo. |
| **3** | **Los cobros automáticos están APAGADOS** en n8n (`Cobros mensuales (día 1)`, `Recargos (día 11)`, `Cobros vencidos (diario)`: los tres inactivos). Hoy el comité genera el cargo del mes con el **botón del panel**: los cargos de Catania salieron el 1-jul 15:31, el 1-ago 12:59 y el 1-sep 08:02, y el recargo de agosto el 21-ago. | El botón cobra **sólo a la villa del comité** que lo presiona (bien). El cron, si alguien lo enciende, cobra a **todas** las villas con `cuota_mensual > 0`, **incluida la demo** ($800 por casa). | No bloquea. **No activar esos crons** sin antes decidir cómo se excluye la demo. |
| **4** | ✅ **Corregido (migr. 097, 11-sep).** Las escalaciones de Caty iban a "la casa 128" en todas las villas. Ahora cada villa define la suya en `colonias.casa_escalacion`. | Si está vacía, la escalación va sólo al comité de esa villa. Una casa con el mismo número en otra villa ya no recibe nada. | No. |
| **5** | ✅ **Corregido (migr. 098).** El CHECK que sólo permitía el dispositivo `peatonal` se relajó, y las aperturas y la imagen de la cámara se filtran por los dispositivos de la villa de la caseta. | Cada villa nombra su puerta distinto (`peatonal` sigue siendo la de Catania). | No. |
| **6** | **El bot se llama `@Caty_VCatania_bot`.** Atiende a todas las villas (reconoce al vecino por su chat → perfil → villa), pero el nombre dice Catania. | Estética y confianza. El nombre visible se cambia en BotFather; el `@usuario` no se puede cambiar. | No. Decidir si se renombra o si cada villa tendrá su bot (hoy **no** está soportado: `colonias.telegram_bot_token` existe pero nada lo lee). |
| **7** | **Conciliación bancaria:** el importador se construyó para el estado de cuenta en Excel del banco de Catania (BBVA). | Si la villa nueva usa otro banco, hay que adaptar el lector. | No para arrancar; sí para conciliar. Verificar el banco en el levantamiento. |

> **Estado:** **#1, #2, #4 y #5 quedaron corregidos** en las migraciones 097 y 098, aplicadas y
> validadas el 11-sep. Del hardware falta sólo el cierre operativo: darle a la Orin de Catania su
> token propio (`puente_rotar` + su `.env`) y apagar la transición con
> `UPDATE vecino.puentes SET acepta_token_legado = false;`.
> **#3, #6 y #7** se deciden sobre la marcha.

---

## 2. Levantamiento — datos que hay que pedirle a la villa

Complementa la sección 8 del [Manual del Vendedor](../manual/MANUAL_VENDEDOR.md) (que es para la propuesta). Esto es lo que
**se carga en el sistema**. Un Excel por bloque está bien.

### 2.1 Identidad y reglas de dinero → `colonias`
- [ ] Nombre de la villa y **razón social de la asociación** (va en el recibo)
- [ ] Dirección, liga de Google Maps y logo
- [ ] **Cuota mensual**, **día límite de pago** (Catania: 10) y **recargo** (Catania: $100)
- [ ] **Adeudo que dispara el aviso de saldo** (`umbral_saldo_alerta`; Catania: $1,600)
- [ ] **Adeudo tolerado para reservar** (`umbral_reserva`) y **para servicios** (`umbral_servicios`)
- [ ] **Adeudo que suspende la tarjeta vehicular** (`umbral_suspension_rfid`; Catania: $2,400), sólo si hay pluma
- [ ] **Tope de multa por reincidencia** (`tope_multa`)
- [ ] Credenciales: precio de la tarjeta adicional, precio de personalización, diseño del frente (PNG de **1013×639 px**; el de 583×344 se pixeló)

### 2.2 Casas → `houses` (una fila por casa)
- [ ] **Número de casa** (texto, único dentro de la villa; respeta ceros y letras: `D-01`, `128`, `12B`)
- [ ] Calle, nombre del propietario, hasta 3 teléfonos
- [ ] ¿Rentada? Nombre del arrendatario
- [ ] **Saldo inicial** a la fecha de corte — ⚠️ **convención: saldo POSITIVO = debe; NEGATIVO = saldo a favor.**
      En Catania esta convención ya se invirtió una vez por error (migr. 090): confirmarla con el tesorero, **casa por casa**, con 3 ejemplos.
- [ ] Casas **en convenio**: monto acordado y semanal (`payment_plans`). Si no se registran, el sistema las trata como morosas.

### 2.3 Catálogos de la villa
- [ ] **Áreas comunes** (`common_areas`): horario, aforo, máximo de personas por casa, costo, depósito, si se aprueba sola y reglas en texto
- [ ] **Reglamento** (`reglamento`): artículos numerados. Caty lo consulta y las multas citan el artículo. Catania tiene 114.
- [ ] **Categorías de multa** con monto base (`fine_categories`), ligadas a su artículo
- [ ] **Categorías de gasto** (`expense_categories`)
- [ ] **Pagos recurrentes** de la villa (luz, agua, vigilancia, jardinería) con monto y día esperado (`recurring_bills`)
- [ ] **Aviso de privacidad**: responsable y texto (`privacy_notices`, versión 1). Sin aviso activo la app no puede pedir la aceptación.

### 2.4 Personas
- [ ] **Comité**: nombre, casa y correo de presidente, tesorero y secretario
- [ ] **Vigilancia**: ¿empresa que rota personal? → **una cuenta compartida de caseta** (así quedó Catania desde el 1-sep). ¿Personal fijo? → una cuenta por guardia.
- [ ] Lista de teléfonos para repartir códigos (**PII: nunca a git**)

### 2.5 Operación
- [ ] Banco y formato del estado de cuenta (ver #7 arriba)
- [ ] ¿Hay internet en la caseta? ¿Pluma o puerta existentes? → visita técnica del socio instalador (SOLRAM)

---

## 3. Alta en el sistema (lo hace quien tenga acceso a la BD, con Vibe Check)

Todo por **`POST /pg/query`** (curl con service role) o por el MCP `supabase-nexia` — **nunca psql ni puerto 5432**.
`/pg/query` corre todo en una transacción: si algo falla, no se escribe nada.

**Plantilla:** `scripts/seed_villa_demo.sql` (Villa Aurora). Es idempotente y usa el `slug` como ancla.
Se copia como `scripts/seed_<slug>.sql` y se llena con los datos del levantamiento. **El archivo con
datos reales no va a git** (trae nombres y teléfonos): se guarda fuera del repo o en `docs/snapshots/`, que ya está ignorado.

Orden (cada paso depende del anterior):

1. **`colonias`**: nombre, `slug` único, reglas de dinero y umbrales.
   Datos del recibo: `razon_social`, `recibo_telefono`, `recibo_banco`, `recibo_cuenta` y `recibo_clabe`
   (sin cuenta, el recibo no imprime ninguna). Casa que recibe las escalaciones de Caty: `casa_escalacion`
   (vacía = sólo el comité).
   ⚠️ **`cuota_mensual = 0` hasta el día de arranque**, para que nadie genere cargos por accidente.
2. **`zones`**: al menos una ("General").
3. **`houses`**: todas las casas con su `zone_id` y su saldo inicial.
   `estatus` se calcula así: saldo > 0 → `con_adeudo`, ≤ 0 → `al_corriente`; `en_convenio` sólo si hay convenio registrado.
4. **Catálogos:** `common_areas`, `reglamento`, `fine_categories`, `expense_categories`, `recurring_bills`,
   `privacy_notices` (versión 1, `activo = true`).
5. **`payment_plans`** de las casas en convenio (`activo = true`).
6. **`invitations`**: una por casa, `role = 'residente'`, `expires_at = now() + 60 días`.
   - **Prefijo propio de 3 letras** (Catania usa `CAT-`). El código es **único en todo el sistema** y la app lo compara en mayúsculas.
   - Familias: segunda cuenta por casa = `PFX-<casa>-2`.
   - Dueño que no vive ahí (casa rentada): el comité lo genera desde su panel → código `PROP-<casa>`.
7. **Frente de credencial** al bucket `vecino-tarjetas/<slug>/frente.png` (y `frente-visita.png`); poner la URL en `colonias.tarjeta_frente_url`.
8. **Cuenta de caseta** (guardia): se crea por la **Admin API de GoTrue** (`POST /auth/v1/admin/users`, `email_confirm: true`,
   `user_metadata.app = 'vecino'`). El trigger crea el perfil como residente pendiente; después se promueve:
   `role = 'guardia'`, `colonia_id` de la villa, `approval_status = 'aprobado'`. El MCP no puede crear usuarios de auth.

**Verificación (SELECT, no confiar en "ya lo corrí"):** conteo de casas contra el Excel, suma de saldos
contra el total del tesorero, una invitación por casa y 0 casas sin zona.

---

## 4. Pruebas antes de repartir códigos

Con el **código del presidente o tesorero** primero (y elevarlo a comité: `profiles.role = 'comite'`,
así se hizo en Catania). Recorrer:

- [ ] Entrar con el código → queda aprobado solo, ve **su** casa y **su** saldo correcto
- [ ] Panel del comité: ve las casas de **su** villa y ninguna de Catania
- [ ] Registrar un abono con comprobante → aprobarlo → **abrir el recibo PDF y revisar que diga el nombre de SU villa** (bloqueante #1)
- [ ] Reservar un área (con una casa al corriente y otra con adeudo, para ver la regla)
- [ ] Crear un pase de visita → abrir la liga pública → la caseta marca entrada y salida
- [ ] **Conectar Telegram** desde la app (token de un solo uso) → Caty responde con el nombre correcto
- [ ] Botón SOS → el aviso llega al comité **de esa villa**
- [ ] Cuenta de caseta: entra a `/vigilancia` y ve sólo su villa

Si algo cruza villas, **se detiene el lanzamiento**: es un defecto de aislamiento, no un detalle.

---

## 5. Arranque (cutover)

1. **Paridad antes de anunciar.** Si la villa ya usa otro sistema, no se les pide migrar hasta que Vecinity haga
   todo lo que ya usan (reservas, visitas, pagos, paquetes, reportes, caseta). Es la regla que se aplicó en Catania.
2. **Poner la cuota real** en `colonias.cuota_mensual`.
3. **Repartir códigos** por WhatsApp, uno por casa. En Catania se armó un CSV con liga de WhatsApp de un clic
   por casa (114 de 116); las casas sin teléfono se atienden en persona. El CSV no va a git.
4. **Día 1 de cada mes:** el comité presiona **"Generar cobros"** en su panel. **Después del día límite:** **"Aplicar recargos"**.
   Ambos botones son idempotentes: no cobran dos veces el mismo mes.
5. **Sistema viejo en solo lectura** con una página de "nos mudamos" que mande a
   `vecinity.nexiasoluciones.com.mx` con el instructivo del código (así quedó el Django de Catania, de forma reversible).
6. Entregar los **manuales por rol** (`docs/manual/`) al comité y a la caseta.

---

## 6. Reglas que no se rompen

- **Vibe Check antes de tocar la BD de producción.** Todo cambio de estructura va como migración numerada
  en `supabase/migrations/` (hoy van 001–096). **El número se toma del `ls` al momento de guardar.**
- **`git push` a `main` = deploy a producción** (Vecinity se despliega sola). Enseñar el comando antes de ejecutarlo.
- **`SUPABASE_SERVICE_ROLE_KEY` nunca en el cliente.** En la app sólo vive en Server Actions.
- **No se corrige a mano lo que el sistema ya sabe hacer.** Si Caty confunde a una persona, **no** hacer
  `UPDATE telegram_chat_id = NULL`: que esa persona entre con SU cuenta y toque *Conectar Telegram*.
  Recuperar cuentas, bajas y reactivaciones tienen su pantalla en el panel del comité (*Ayuda de acceso*).
- **Nada de PII en git** (teléfonos, correos, nombres de vecinos).
- **En producción sólo se prueba leyendo**, o con transacción y `ROLLBACK`. La gente usa el sistema el mismo día que se entrega.
- **No activar los crons de cobro** hasta resolver #3.

---

## 7. Qué corre solo hoy (para no llevarse sorpresas)

| Pieza | Dónde | Estado |
|---|---|---|
| App web | `vecinity.nexiasoluciones.com.mx` (EasyPanel, deploy automático desde `main`) | ✅ viva |
| Bot Caty | n8n `Vecinity - Telegram (Caty)` · `QcbjAUiwnW28lXLw` | ✅ activo, sirve a todas las villas |
| Aviso de SOS y de saldo | triggers en la BD → `pg_net` → Telegram | ✅ por villa |
| Cobros del mes y recargos | botones del panel del comité | ✅ manual, por villa |
| Crons de cobro, recargo y vencidos | n8n `7m0eSC4jiCkky0CZ` · `E7tp0Tn67bx0aSGa` · `0v1MkIlynKVySxSK` | ⛔ inactivos (ver #3) |
| Alertas de pagos recurrentes | `n8n/pagos_recurrentes_diario.json` | ⏳ en el repo, **no creado** en n8n |
| Suspensión RFID por mora + rostros | Orin en la caseta de Catania (consulta la BD cada 10 min) | ✅ sólo Catania (ver #2) |
| Impresión de credenciales | `nexia-print-bridge` en la Mac de Juan (Zebra ZC300), cola agrupada por villa | ✅ ya multi-villa |

---

*¿Dudas técnicas? La bitácora completa del proyecto es [`docs/AGENTS.md`](../AGENTS.md).*
