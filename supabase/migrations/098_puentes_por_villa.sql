-- 098_puentes_por_villa.sql
--
-- Cada caseta (la Orin) se identificaba con el MISMO token que Caty (la única
-- fila de `bot_config`) y la base no sabía QUÉ caseta llamaba: las funciones del
-- puente contestaban con datos de TODAS las villas. Con una segunda caseta eso
-- significa, verificado en las funciones de hoy:
--   · `bridge_fast_poll` tomaba cualquier apertura pendiente → un vecino de una
--     villa toca «abrir» y se abre la puerta de OTRA villa;
--   · `face_sync_plan` enrolaba en su terminal los rostros de la otra villa;
--   · `rfid_reconcile_plan` daba de alta y suspendía las tarjetas de la otra;
--   · `caseta_pull` bajaba casas, propietarios y teléfonos de TODAS las villas
--     al disco de cada caseta;
--   · `caseta_replay` escribía en la villa de la casa que venía en el payload.
--
-- El lado del comité tenía el mismo hueco: `rfid_panel_data`, `face_panel_data`,
-- `face_review`, `face_retire`, `rfid_set_override`, `rfid_set_umbral` y
-- `baja_vehiculo_comite` sólo exigían `is_admin()`, sin mirar la villa — el
-- comité de una villa (o la cuenta demo que se usa con prospectos) podía
-- aprobar un rostro para la puerta de otra, suspenderle las tarjetas a una casa
-- ajena o borrarle un vehículo. Y `face_photo`/`face_retire` además fallaban por
-- NULL: `house_id NOT IN (… house_id del perfil …)` da NULL para un perfil SIN
-- casa (propietario externo, guardia) y el guard no dispara — esa persona podía
-- ver cualquier foto biométrica y retirar cualquier rostro.
--
-- Aquí: cada caseta es una fila en `puentes` con su propio token, y todas esas
-- funciones filtran por la villa de quien llama.
--
-- TRANSICIÓN: la caseta marcada `acepta_token_legado` sigue aceptando el token
-- de `bot_config`, así la Orin de Catania no se toca. Después se le da su token
-- propio (`puente_rotar`) y se apaga el legado con:
--   UPDATE vecino.puentes SET acepta_token_legado = false;
-- Los datos de Catania van en scripts/datos_098_catania.sql (se aplican juntos).

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. Las casetas
-- ─────────────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS vecino.puentes (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  colonia_id          uuid NOT NULL REFERENCES vecino.colonias(id) ON DELETE CASCADE,
  nombre              text NOT NULL CHECK (btrim(nombre) <> ''),
  token_hash          text UNIQUE,          -- sha256 hex; el token en claro sólo vive en el .env de la Orin
  acepta_token_legado boolean NOT NULL DEFAULT false,
  activo              boolean NOT NULL DEFAULT true,
  last_seen_at        timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now(),
  UNIQUE (colonia_id, nombre)
);

-- Una sola caseta activa por villa: dos puentes en la misma villa se pelearían
-- el plan de tarjetas y las aperturas.
CREATE UNIQUE INDEX IF NOT EXISTS puentes_uno_por_villa
  ON vecino.puentes (colonia_id) WHERE activo;
-- Y un solo legado en todo el sistema (el token de bot_config es uno).
CREATE UNIQUE INDEX IF NOT EXISTS puentes_un_solo_legado
  ON vecino.puentes ((true)) WHERE acepta_token_legado;

ALTER TABLE vecino.puentes ENABLE ROW LEVEL SECURITY;  -- sin políticas: sólo definer / service_role
REVOKE ALL ON TABLE vecino.puentes FROM anon, authenticated;

COMMENT ON TABLE vecino.puentes IS
  'Casetas (Orin) que hablan con la BD. El token vive hasheado; la villa del token decide qué ve.';
COMMENT ON COLUMN vecino.puentes.acepta_token_legado IS
  'Transición de la migr. 098: esta caseta también acepta el token de bot_config. Apagar con UPDATE … = false.';

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. Token → villa
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION vecino._puente(p_token text)
 RETURNS vecino.puentes
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'vecino', 'extensions'
AS $function$
DECLARE b vecino.puentes%ROWTYPE;
BEGIN
  IF coalesce(p_token, '') <> '' THEN
    SELECT * INTO b FROM vecino.puentes
     WHERE activo AND token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex');
    IF FOUND THEN RETURN b; END IF;
    -- TRANSICIÓN: el token de Caty/bot_config sigue siendo la caseta legada.
    IF EXISTS (SELECT 1 FROM vecino.bot_config WHERE token = p_token) THEN
      SELECT * INTO b FROM vecino.puentes WHERE activo AND acepta_token_legado;
      IF FOUND THEN RETURN b; END IF;
    END IF;
  END IF;
  RAISE EXCEPTION 'token invalido';
END $function$;

CREATE OR REPLACE FUNCTION vecino.puente_crear(p_colonia uuid, p_nombre text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'extensions'
AS $function$
DECLARE v_token text := encode(extensions.gen_random_bytes(32), 'hex'); v_id uuid;
BEGIN
  INSERT INTO vecino.puentes (colonia_id, nombre, token_hash)
  VALUES (p_colonia, btrim(p_nombre),
          encode(extensions.digest(v_token, 'sha256'), 'hex'))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('id', v_id, 'token', v_token,
    'aviso', 'El token se muestra UNA vez: va al .env de la Orin (VECINO_BOT_TOKEN).');
END $function$;

CREATE OR REPLACE FUNCTION vecino.puente_rotar(p_puente uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'extensions'
AS $function$
DECLARE v_token text := encode(extensions.gen_random_bytes(32), 'hex');
BEGIN
  UPDATE vecino.puentes
     SET token_hash = encode(extensions.digest(v_token, 'sha256'), 'hex')
   WHERE id = p_puente;
  IF NOT FOUND THEN RAISE EXCEPTION 'Caseta no encontrada.'; END IF;
  RETURN jsonb_build_object('id', p_puente, 'token', v_token,
    'aviso', 'El token se muestra UNA vez. El anterior deja de servir al guardarlo.');
END $function$;

REVOKE EXECUTE ON FUNCTION vecino._puente(text)                FROM PUBLIC, authenticated, anon;
REVOKE EXECUTE ON FUNCTION vecino.puente_crear(uuid, text)     FROM PUBLIC, authenticated, anon;
REVOKE EXECUTE ON FUNCTION vecino.puente_rotar(uuid)           FROM PUBLIC, authenticated, anon;
GRANT  EXECUTE ON FUNCTION vecino.puente_crear(uuid, text)     TO service_role;
GRANT  EXECUTE ON FUNCTION vecino.puente_rotar(uuid)           TO service_role;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. Los dispositivos ya no se llaman todos «peatonal»
--    (hoy un CHECK impide que exista una segunda puerta en el sistema)
-- ─────────────────────────────────────────────────────────────────────────────
DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT rel.relname, c.conname
      FROM pg_constraint c
      JOIN pg_class rel ON rel.oid = c.conrelid
      JOIN pg_namespace n ON n.oid = rel.relnamespace
     WHERE n.nspname = 'vecino' AND c.contype = 'c'
       AND ( (rel.relname = 'camera_state'   AND pg_get_constraintdef(c.oid) LIKE '%camera = ''peatonal''%')
          OR (rel.relname = 'door_commands'  AND pg_get_constraintdef(c.oid) LIKE '%door = ''peatonal''%') )
  LOOP
    EXECUTE format('ALTER TABLE vecino.%I DROP CONSTRAINT %I', r.relname, r.conname);
  END LOOP;
END $$;

ALTER TABLE vecino.camera_state  DROP CONSTRAINT IF EXISTS camera_state_nombre_ck;
ALTER TABLE vecino.door_commands DROP CONSTRAINT IF EXISTS door_commands_door_ck;
ALTER TABLE vecino.camera_state  ADD CONSTRAINT camera_state_nombre_ck
  CHECK (camera ~ '^[a-z0-9][a-z0-9_-]{0,40}$');
ALTER TABLE vecino.door_commands ADD CONSTRAINT door_commands_door_ck
  CHECK (door ~ '^[a-z0-9][a-z0-9_-]{0,40}$');

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. Las funciones del puente: cada caseta, su villa
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION vecino.rfid_reconcile_plan(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_plan jsonb; b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  -- 'prio' ordena el plan (UNION ALL no garantiza orden) y se quita del JSON
  -- que ve la Orin: la baja de la vieja va antes del alta de la nueva.
  SELECT COALESCE(jsonb_agg(to_jsonb(x) - 'prio' ORDER BY x.prio), '[]'::jsonb)
    INTO v_plan FROM (
    -- BAJA: tarjeta reemplazada o perdida que el panel todavía conoce.
    SELECT 0 AS prio, t.id AS tag_id, t.codigo_tag, 'revoke' AS action,
           COALESCE(t.motivo, 'reemplazo') AS motivo, h.numero AS casa, h.saldo,
           t.tipo::text AS tipo, NULL::text AS beneficiario
    FROM vecino.rfid_tags t
    JOIN vecino.houses h ON h.id = t.house_id
    WHERE t.status = 'baja'
      AND t.enrolled_at IS NOT NULL
      AND t.colonia_id = b.colonia_id
    UNION ALL
    -- ALTA en panel: tag vehicular o de visita activo aún sin enrolar
    -- (tarjeta nueva del sistema). Las casas en mora o forzadas a suspensión
    -- NO se enrolan: sin alta el panel niega el paso (mismo efecto que
    -- suspendida) y al regularizarse el ciclo la enrola solo.
    -- 'beneficiario' (solo visitas): a quién se emitió, para el aviso.
    SELECT 1, t.id AS tag_id, t.codigo_tag, 'enroll' AS action, 'alta' AS motivo,
           h.numero AS casa, h.saldo, t.tipo::text AS tipo, ben.beneficiario
    FROM vecino.rfid_tags t
    JOIN vecino.houses h ON h.id = t.house_id
    JOIN vecino.colonias c ON c.id = h.colonia_id
    LEFT JOIN LATERAL (
      SELECT cr.beneficiario_nombre AS beneficiario
      FROM vecino.card_inventory ci
      JOIN vecino.card_requests cr ON cr.id = ci.card_request_id
      WHERE ci.colonia_id = t.colonia_id AND ci.serial = t.codigo_tag
      LIMIT 1
    ) ben ON t.tipo = 'visita'
    WHERE t.tipo IN ('vehiculo', 'visita')
      AND t.status = 'activo'
      AND t.enrolled_at IS NULL
      AND t.colonia_id = b.colonia_id
      AND h.rfid_override <> 'forzar_suspendido'
      AND NOT (h.rfid_override = 'auto'
               AND h.saldo >= c.umbral_suspension_rfid
               AND NOT EXISTS (SELECT 1 FROM vecino.payment_plans pp
                               WHERE pp.house_id = h.id AND pp.activo))
    UNION ALL
    -- SUSPENDER por mora: override 'auto', casa en mora (umbral de su colonia) sin convenio
    SELECT 2, t.id AS tag_id, t.codigo_tag, 'suspend' AS action, 'mora' AS motivo,
           h.numero AS casa, h.saldo, t.tipo::text, NULL::text
    FROM vecino.rfid_tags t
    JOIN vecino.houses h ON h.id = t.house_id
    JOIN vecino.colonias c ON c.id = h.colonia_id
    WHERE t.status = 'activo'
      AND t.enrolled_at IS NOT NULL      -- solo lo que el panel ya conoce
      AND t.colonia_id = b.colonia_id
      AND h.rfid_override = 'auto'
      AND h.saldo >= c.umbral_suspension_rfid
      AND NOT EXISTS (SELECT 1 FROM vecino.payment_plans pp
                      WHERE pp.house_id = h.id AND pp.activo)
    UNION ALL
    -- SUSPENDER manual: el comité forzó la suspensión de la casa
    SELECT 2, t.id, t.codigo_tag, 'suspend', 'manual', h.numero, h.saldo,
           t.tipo::text, NULL::text
    FROM vecino.rfid_tags t
    JOIN vecino.houses h ON h.id = t.house_id
    WHERE t.status = 'activo'
      AND t.enrolled_at IS NOT NULL      -- solo lo que el panel ya conoce
      AND t.colonia_id = b.colonia_id
      AND h.rfid_override = 'forzar_suspendido'
    UNION ALL
    -- REACTIVAR: tag suspendido por nosotros (mora o manual) cuando el comité
    -- fuerza activo, o en 'auto' la casa ya no cumple la condición de mora
    SELECT 3, t.id, t.codigo_tag, 'reactivate', t.motivo, h.numero, h.saldo,
           t.tipo::text, NULL::text
    FROM vecino.rfid_tags t
    JOIN vecino.houses h ON h.id = t.house_id
    JOIN vecino.colonias c ON c.id = h.colonia_id
    WHERE t.status = 'suspendido'
      AND t.motivo IN ('mora','manual')
      AND t.colonia_id = b.colonia_id
      AND (
        h.rfid_override = 'forzar_activo'
        OR (h.rfid_override = 'auto'
            AND NOT (h.saldo >= c.umbral_suspension_rfid
                     AND NOT EXISTS (SELECT 1 FROM vecino.payment_plans pp
                                     WHERE pp.house_id = h.id AND pp.activo)))
      )
  ) x;
  RETURN v_plan;
END $function$;

CREATE OR REPLACE FUNCTION vecino.rfid_mark(p_token text, p_tag_id uuid, p_action text, p_motivo text DEFAULT 'mora'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_rows int; b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  IF p_action = 'suspend' THEN
    IF p_motivo NOT IN ('mora','manual') THEN
      RAISE EXCEPTION 'motivo invalido: %', p_motivo;
    END IF;
    UPDATE vecino.rfid_tags
       SET status = 'suspendido', motivo = p_motivo,
           suspended_at = now(), reactivated_at = NULL
     WHERE id = p_tag_id AND status = 'activo' AND colonia_id = b.colonia_id;
  ELSIF p_action = 'reactivate' THEN
    -- Reactivamos solo lo que nosotros suspendimos (mora o manual);
    -- otros motivos (p. ej. tarjeta perdida) no se tocan.
    UPDATE vecino.rfid_tags
       SET status = 'activo', motivo = NULL, reactivated_at = now()
     WHERE id = p_tag_id AND status = 'suspendido' AND motivo IN ('mora','manual')
       AND colonia_id = b.colonia_id;
  ELSIF p_action = 'enroll' THEN
    UPDATE vecino.rfid_tags
       SET enrolled_at = now()
     WHERE id = p_tag_id AND enrolled_at IS NULL AND colonia_id = b.colonia_id;
  ELSIF p_action = 'revoke' THEN
    -- El panel ya no la conoce: enrolled_at vuelve a NULL y no se re-emite.
    UPDATE vecino.rfid_tags
       SET enrolled_at = NULL, revoked_at = now()
     WHERE id = p_tag_id AND status = 'baja' AND colonia_id = b.colonia_id;
  ELSE
    RAISE EXCEPTION 'accion invalida: %', p_action;
  END IF;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN jsonb_build_object('updated', v_rows);
END $function$;

CREATE OR REPLACE FUNCTION vecino.rfid_notify(p_token text, p_text text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_n int := 0; r record; b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  FOR r IN SELECT telegram_chat_id FROM vecino.profiles
           WHERE role::text = 'comite' AND colonia_id = b.colonia_id
             AND telegram_chat_id IS NOT NULL LOOP
    PERFORM vecino.tg_send(r.telegram_chat_id, p_text);
    v_n := v_n + 1;
  END LOOP;
  RETURN jsonb_build_object('sent', v_n);
END $function$;

CREATE OR REPLACE FUNCTION vecino.rfid_heartbeat(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  UPDATE vecino.puentes SET last_seen_at = now() WHERE id = b.id;
  RETURN jsonb_build_object('ok', true);
END $function$;

CREATE OR REPLACE FUNCTION vecino.face_sync_plan(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_plan jsonb; b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) INTO v_plan FROM (
    -- ENROLAR: aprobada por el comité, aún no en la terminal
    SELECT f.id, f.enroll_no, f.nombre, 'enroll' AS action, NULL::text AS motivo,
           h.numero AS casa, h.saldo, f.photo_b64
    FROM vecino.face_enrollments f
    JOIN vecino.houses h ON h.id = f.house_id
    WHERE f.status = 'aprobada'
      AND h.colonia_id = b.colonia_id
    UNION ALL
    -- BORRAR de la terminal: retirada que sí llegó a enrolarse
    SELECT f.id, f.enroll_no, f.nombre, 'remove', NULL, h.numero, h.saldo, NULL
    FROM vecino.face_enrollments f
    JOIN vecino.houses h ON h.id = f.house_id
    WHERE f.status = 'retirada'
      AND f.enrolled_at IS NOT NULL
      AND f.terminal_removed_at IS NULL
      AND h.colonia_id = b.colonia_id
  ) x;
  RETURN v_plan;
END $function$;

CREATE OR REPLACE FUNCTION vecino.face_mark(p_token text, p_id uuid, p_action text, p_motivo text DEFAULT 'mora'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE
  v_rows   int := 0;
  v_motivo text;
  r_face   record;
  rec      record;
  v_casa   text;
  b        vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);

  IF p_action = 'enroll' THEN
    UPDATE vecino.face_enrollments f
       SET status = 'enrolada', enrolled_at = now()
     WHERE f.id = p_id AND f.status = 'aprobada'
       AND EXISTS (SELECT 1 FROM vecino.houses h
                    WHERE h.id = f.house_id AND h.colonia_id = b.colonia_id);
    GET DIAGNOSTICS v_rows = ROW_COUNT;

  ELSIF p_action = 'remove' THEN
    UPDATE vecino.face_enrollments f
       SET terminal_removed_at = now()
     WHERE f.id = p_id AND f.status = 'retirada'
       AND EXISTS (SELECT 1 FROM vecino.houses h
                    WHERE h.id = f.house_id AND h.colonia_id = b.colonia_id);
    GET DIAGNOSTICS v_rows = ROW_COUNT;

  ELSIF p_action = 'error' THEN
    -- La terminal no reconoció el rostro (statusCode 6 u otra falla de calidad).
    -- Se regresa a 'rechazada' con motivo amigable para que el vecino re-tome la foto.
    v_motivo := CASE
      WHEN p_motivo IS NULL OR btrim(p_motivo) IN ('', 'mora')
        THEN 'No se pudo reconocer el rostro en la foto. Toma otra de frente, con buena luz, sin gorra ni lentes oscuros, y vuelve a enviarla.'
      ELSE p_motivo
    END;
    UPDATE vecino.face_enrollments f
       SET status = 'rechazada', motivo = v_motivo
     WHERE f.id = p_id AND f.status IN ('aprobada', 'enrolada')
       AND EXISTS (SELECT 1 FROM vecino.houses h
                    WHERE h.id = f.house_id AND h.colonia_id = b.colonia_id)
    RETURNING * INTO r_face;
    GET DIAGNOSTICS v_rows = ROW_COUNT;

    -- Aviso de Caty por Telegram a los vecinos de la casa con chat ligado.
    IF v_rows > 0 THEN
      SELECT numero INTO v_casa FROM vecino.houses WHERE id = r_face.house_id;
      FOR rec IN
        SELECT telegram_chat_id FROM vecino.profiles
         WHERE house_id = r_face.house_id AND telegram_chat_id IS NOT NULL
        UNION
        SELECT p.telegram_chat_id FROM vecino.house_members hm
          JOIN vecino.profiles p ON p.id = hm.profile_id
         WHERE hm.house_id = r_face.house_id AND p.telegram_chat_id IS NOT NULL
      LOOP
        PERFORM vecino.tg_send(rec.telegram_chat_id,
          format('Hola 👋 La foto de %s (Casa %s) no se pudo activar en la puerta porque no se reconocio bien el rostro. Toma otra de frente, con buena luz y sin gorra ni lentes oscuros, y vuelvela a enviar desde la app. — Caty',
                 r_face.nombre, v_casa));
      END LOOP;
    END IF;

  ELSE
    RAISE EXCEPTION 'accion invalida: %', p_action;
  END IF;

  RETURN jsonb_build_object('updated', v_rows);
END $function$;

CREATE OR REPLACE FUNCTION vecino.bridge_fast_poll(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_cmds jsonb; v_watch boolean; b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  -- Vencidos sin ejecutar → 'expirado' (jamás se abren tarde)
  UPDATE vecino.door_commands
     SET result = 'expirado'
   WHERE result IS NULL AND expires_at <= now()
     AND door IN (SELECT camera FROM vecino.camera_state
                   WHERE colonia_id = b.colonia_id);
  -- Tomar los vivos DE SUS DISPOSITIVOS (FOR UPDATE SKIP LOCKED por si algún
  -- día hay 2 consumidores). Sin el filtro, una caseta abría la puerta de otra villa.
  WITH tomados AS (
    SELECT id FROM vecino.door_commands
     WHERE result IS NULL AND taken_at IS NULL AND expires_at > now()
       AND door IN (SELECT camera FROM vecino.camera_state
                     WHERE colonia_id = b.colonia_id)
     ORDER BY requested_at
     FOR UPDATE SKIP LOCKED
  ), upd AS (
    UPDATE vecino.door_commands d
       SET taken_at = now()
      FROM tomados t WHERE d.id = t.id
    RETURNING d.id, d.door, d.action
  )
  SELECT COALESCE(jsonb_agg(to_jsonb(upd)), '[]'::jsonb) INTO v_cmds FROM upd;
  SELECT EXISTS (SELECT 1 FROM vecino.camera_state
                 WHERE watch_until > now() AND colonia_id = b.colonia_id) INTO v_watch;
  RETURN jsonb_build_object('commands', v_cmds, 'watch', v_watch);
END $function$;

CREATE OR REPLACE FUNCTION vecino.door_mark(p_token text, p_id uuid, p_ok boolean, p_error text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  UPDATE vecino.door_commands
     SET executed_at = CASE WHEN p_ok THEN now() ELSE executed_at END,
         result = CASE WHEN p_ok THEN 'ok' ELSE 'error' END,
         error = p_error
   WHERE id = p_id AND result IS NULL
     AND door IN (SELECT camera FROM vecino.camera_state
                   WHERE colonia_id = b.colonia_id);
  RETURN jsonb_build_object('ok', true);
END $function$;

CREATE OR REPLACE FUNCTION vecino.camera_push(p_token text, p_b64 text, p_camera text DEFAULT 'peatonal'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  UPDATE vecino.camera_state
     SET frame_b64 = p_b64, frame_at = now()
   WHERE camera = p_camera AND colonia_id = b.colonia_id AND watch_until > now();
  RETURN jsonb_build_object('ok', true);
END $function$;

CREATE OR REPLACE FUNCTION vecino.caseta_pull(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  -- La copia local de una caseta es de SU villa: antes bajaba casas,
  -- propietarios y teléfonos de todas.
  RETURN jsonb_build_object(
    'pulled_at', now(),
    'colonias', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, nombre, umbral_reserva, umbral_suspension_rfid, cuota_mensual
        FROM vecino.colonias WHERE id = b.colonia_id) x),
    'houses', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, colonia_id, numero, street, propietario, tel_1, tel_2,
               saldo, estatus, tipo_residente, esta_rentada, nombre_arrendatario,
               rfid_override
        FROM vecino.houses WHERE colonia_id = b.colonia_id) x),
    'profiles', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, house_id, nombre, telefono, role
        FROM vecino.profiles
        WHERE is_active AND approval_status = 'aprobado'
          AND colonia_id = b.colonia_id) x),
    'vehicles', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, house_id, placa, color, estado
        FROM vecino.vehicles WHERE colonia_id = b.colonia_id) x),
    'rfid_tags', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, house_id, codigo_tag, tipo, status, motivo
        FROM vecino.rfid_tags WHERE colonia_id = b.colonia_id) x),
    'common_areas', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, colonia_id, nombre, activa, reservable, exclusiva,
               cantidad_espacios, requiere_aforo, capacidad_personas,
               max_personas_casa, hora_apertura, hora_cierre,
               duracion_min_horas, duracion_max_horas, costo,
               aprobacion_automatica
        FROM vecino.common_areas WHERE colonia_id = b.colonia_id) x),
    'reservations', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, area_id, house_id, fecha_hora_inicio, fecha_hora_fin,
               estado, cantidad_personas
        FROM vecino.reservations
        WHERE colonia_id = b.colonia_id
          AND fecha_hora_fin >= now() - interval '1 day'
          AND fecha_hora_inicio <= now() + interval '60 days'
          AND estado NOT IN ('rechazada','cancelada')) x),
    'visitors', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, house_id, nombre, plate_detected, fecha_programada,
               estado, fecha_hora_entrada
        FROM vecino.visitors
        WHERE colonia_id = b.colonia_id
          AND (estado = 'adentro'
               OR fecha_programada >= now() - interval '1 day')) x)
  );
END $function$;

CREATE OR REPLACE FUNCTION vecino.caseta_replay(p_token text, p_id uuid, p_kind text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE
  a vecino.common_areas%ROWTYPE;
  v_house_id uuid;
  v_colonia_id uuid;
  v_solapadas int;
  v_estado text;
  v_inicio timestamptz;
  v_fin timestamptz;
  b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);

  IF p_kind = 'reserva' THEN
    IF EXISTS (SELECT 1 FROM vecino.reservations WHERE id = p_id) THEN
      RETURN jsonb_build_object('status','duplicate');
    END IF;
    v_house_id := (p_payload->>'house_id')::uuid;
    v_inicio   := (p_payload->>'inicio')::timestamptz;
    v_fin      := (p_payload->>'fin')::timestamptz;
    -- La caseta sólo escribe en SU villa (antes tomaba la villa de la casa
    -- que venía en el payload).
    IF NOT EXISTS (SELECT 1 FROM vecino.houses
                    WHERE id = v_house_id AND colonia_id = b.colonia_id) THEN
      RETURN jsonb_build_object('status','conflict',
        'reason','la casa no es de esta villa');
    END IF;
    SELECT * INTO a FROM vecino.common_areas
     WHERE id = (p_payload->>'area_id')::uuid AND colonia_id = b.colonia_id;
    IF NOT FOUND OR NOT a.activa OR NOT a.reservable THEN
      RETURN jsonb_build_object('status','conflict',
        'reason','área no disponible');
    END IF;
    IF a.exclusiva THEN
      SELECT count(*) INTO v_solapadas FROM vecino.reservations r
       WHERE r.area_id = a.id
         AND r.estado IN ('pendiente','aprobada','en_uso')
         AND r.fecha_hora_inicio < v_fin
         AND r.fecha_hora_fin    > v_inicio;
      IF v_solapadas >= a.cantidad_espacios THEN
        RETURN jsonb_build_object('status','conflict',
          'reason','franja ocupada por reserva hecha en línea');
      END IF;
    END IF;
    v_estado := CASE WHEN a.aprobacion_automatica THEN 'aprobada' ELSE 'pendiente' END;
    INSERT INTO vecino.reservations
      (id, colonia_id, area_id, house_id, fecha_hora_inicio, fecha_hora_fin,
       estado, cantidad_personas)
    VALUES (p_id, b.colonia_id, a.id, v_house_id, v_inicio, v_fin, v_estado,
            NULLIF(p_payload->>'personas','')::int);
    RETURN jsonb_build_object('status','ok','estado',v_estado);

  ELSIF p_kind = 'visita' THEN
    IF EXISTS (SELECT 1 FROM vecino.visitors WHERE id = p_id) THEN
      RETURN jsonb_build_object('status','duplicate');
    END IF;
    v_house_id := (p_payload->>'house_id')::uuid;
    IF NOT EXISTS (SELECT 1 FROM vecino.houses
                    WHERE id = v_house_id AND colonia_id = b.colonia_id) THEN
      RETURN jsonb_build_object('status','conflict',
        'reason','la casa no es de esta villa');
    END IF;
    INSERT INTO vecino.visitors
      (id, colonia_id, house_id, nombre, plate_detected, fecha_programada,
       estado, fecha_hora_entrada, fecha_hora_salida, origen_registro)
    VALUES (p_id, b.colonia_id, v_house_id, p_payload->>'nombre',
            NULLIF(p_payload->>'placa',''),
            (p_payload->>'entrada_at')::timestamptz,
            CASE WHEN p_payload->>'salida_at' IS NOT NULL
                 THEN 'completada' ELSE 'adentro' END::vecino.visit_status,
            (p_payload->>'entrada_at')::timestamptz,
            (p_payload->>'salida_at')::timestamptz,
            'caseta_offline');
    RETURN jsonb_build_object('status','ok');

  ELSIF p_kind = 'pago' THEN
    IF EXISTS (SELECT 1 FROM vecino.transactions WHERE id = p_id) THEN
      RETURN jsonb_build_object('status','duplicate');
    END IF;
    -- Entra PENDIENTE: el comité lo verifica igual que un abono normal.
    -- No toca houses.saldo (eso pasa al aprobarse, flujo existente).
    v_house_id := (p_payload->>'house_id')::uuid;
    IF NOT EXISTS (SELECT 1 FROM vecino.houses
                    WHERE id = v_house_id AND colonia_id = b.colonia_id) THEN
      RETURN jsonb_build_object('status','conflict',
        'reason','la casa no es de esta villa');
    END IF;
    INSERT INTO vecino.transactions
      (id, colonia_id, house_id, tipo, monto, concepto, estado)
    VALUES (p_id, b.colonia_id, v_house_id, 'abono',
            (p_payload->>'monto')::numeric,
            '[Caseta offline ' || to_char((p_payload->>'capturado_at')::timestamptz
               AT TIME ZONE 'America/Mexico_City','YYYY-MM-DD HH24:MI') || '] '
              || COALESCE(p_payload->>'concepto','Pago en caseta'),
            'pendiente');
    RETURN jsonb_build_object('status','ok');

  ELSIF p_kind = 'incidente' THEN
    IF EXISTS (SELECT 1 FROM vecino.incident_reports WHERE id = p_id) THEN
      RETURN jsonb_build_object('status','duplicate');
    END IF;
    v_house_id := NULLIF(p_payload->>'house_id','')::uuid;
    IF v_house_id IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM vecino.houses
                        WHERE id = v_house_id AND colonia_id = b.colonia_id) THEN
      RETURN jsonb_build_object('status','conflict',
        'reason','la casa no es de esta villa');
    END IF;
    -- La villa la decide la CASETA, no el payload.
    v_colonia_id := b.colonia_id;
    INSERT INTO vecino.incident_reports
      (id, colonia_id, infractor_house_id, descripcion, placa_reportada, estado)
    VALUES
      (p_id, v_colonia_id, v_house_id,
       '[Caseta offline] ' || (p_payload->>'descripcion'),
       NULLIF(p_payload->>'placa',''), 'pendiente');
    RETURN jsonb_build_object('status','ok');
  END IF;

  RETURN jsonb_build_object('status','error','reason','kind desconocido: '||p_kind);
END $function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. El lado del comité: el acceso físico de una villa sólo lo toca esa villa
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION vecino.rfid_panel_data()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_col uuid;
BEGIN
  IF NOT vecino.is_admin() THEN
    RAISE EXCEPTION 'Solo el comité puede ver este panel.';
  END IF;
  v_col := vecino.my_colonia_id();
  RETURN jsonb_build_object(
    'orin_last_seen_at', (SELECT max(last_seen_at) FROM vecino.puentes
                           WHERE colonia_id = v_col AND activo),
    'colonias', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
               'id', c.id, 'nombre', c.nombre, 'umbral', c.umbral_suspension_rfid)
               ORDER BY c.nombre), '[]'::jsonb)
      FROM vecino.colonias c WHERE c.id = v_col
    ),
    'casas', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.numero), '[]'::jsonb) FROM (
        SELECT h.id, h.numero, h.street, h.saldo,
               h.rfid_override, h.rfid_override_motivo, h.rfid_override_at,
               (h.saldo >= c.umbral_suspension_rfid
                AND NOT EXISTS (SELECT 1 FROM vecino.payment_plans pp
                                WHERE pp.house_id = h.id AND pp.activo)) AS en_mora,
               (SELECT COALESCE(jsonb_agg(jsonb_build_object(
                        'id', t.id, 'codigo_tag', t.codigo_tag, 'status', t.status,
                        'motivo', t.motivo, 'suspended_at', t.suspended_at)
                        ORDER BY t.codigo_tag), '[]'::jsonb)
                FROM vecino.rfid_tags t WHERE t.house_id = h.id) AS tags
        FROM vecino.houses h
        JOIN vecino.colonias c ON c.id = h.colonia_id
        WHERE h.colonia_id = v_col
          AND (h.rfid_override <> 'auto'
               OR EXISTS (SELECT 1 FROM vecino.rfid_tags t WHERE t.house_id = h.id))
      ) x
    ),
    'log', (
      SELECT COALESCE(jsonb_agg(to_jsonb(l) ORDER BY l.changed_at DESC), '[]'::jsonb) FROM (
        SELECT pl.tipo, pl.valor_anterior, pl.valor_nuevo, pl.motivo, pl.changed_at,
               h.numero AS casa, c.nombre AS colonia, pr.nombre AS quien
        FROM vecino.rfid_panel_log pl
        LEFT JOIN vecino.houses h ON h.id = pl.house_id
        LEFT JOIN vecino.colonias c ON c.id = pl.colonia_id
        LEFT JOIN vecino.profiles pr ON pr.id = pl.changed_by
        WHERE COALESCE(pl.colonia_id, h.colonia_id) = v_col
        ORDER BY pl.changed_at DESC LIMIT 20
      ) l
    )
  );
END $function$;

CREATE OR REPLACE FUNCTION vecino.rfid_set_override(p_house_id uuid, p_override text, p_motivo text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_old text; v_numero text; v_col uuid;
BEGIN
  IF NOT vecino.is_admin() THEN
    RAISE EXCEPTION 'Solo el comité puede cambiar el acceso RFID.';
  END IF;
  IF p_override NOT IN ('auto','forzar_activo','forzar_suspendido') THEN
    RAISE EXCEPTION 'Estado inválido: %', p_override;
  END IF;
  IF p_override <> 'auto' AND COALESCE(btrim(p_motivo), '') = '' THEN
    RAISE EXCEPTION 'Indica el motivo del cambio.';
  END IF;
  v_col := vecino.my_colonia_id();
  SELECT rfid_override, numero INTO v_old, v_numero
    FROM vecino.houses WHERE id = p_house_id AND colonia_id = v_col FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Casa no encontrada.';
  END IF;
  UPDATE vecino.houses
     SET rfid_override = p_override,
         rfid_override_motivo = CASE WHEN p_override = 'auto' THEN NULL ELSE btrim(p_motivo) END,
         rfid_override_by = auth.uid(),
         rfid_override_at = now()
   WHERE id = p_house_id;
  INSERT INTO vecino.rfid_panel_log (tipo, colonia_id, house_id, valor_anterior, valor_nuevo, motivo, changed_by)
  VALUES ('override', v_col, p_house_id, v_old, p_override, btrim(p_motivo), auth.uid());
  RETURN jsonb_build_object('ok', true, 'casa', v_numero,
                            'anterior', v_old, 'nuevo', p_override);
END $function$;

CREATE OR REPLACE FUNCTION vecino.rfid_set_umbral(p_colonia_id uuid, p_umbral numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_old numeric; v_nombre text;
BEGIN
  IF NOT vecino.is_admin() THEN
    RAISE EXCEPTION 'Solo el comité puede cambiar el umbral.';
  END IF;
  IF p_umbral IS NULL OR p_umbral <= 0 OR p_umbral > 1000000 THEN
    RAISE EXCEPTION 'Umbral inválido: debe ser mayor a $0.';
  END IF;
  SELECT umbral_suspension_rfid, nombre INTO v_old, v_nombre
    FROM vecino.colonias
   WHERE id = p_colonia_id AND id = vecino.my_colonia_id() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Colonia no encontrada.';
  END IF;
  UPDATE vecino.colonias SET umbral_suspension_rfid = p_umbral WHERE id = p_colonia_id;
  INSERT INTO vecino.rfid_panel_log (tipo, colonia_id, valor_anterior, valor_nuevo, changed_by)
  VALUES ('umbral', p_colonia_id, v_old::text, p_umbral::text, auth.uid());
  RETURN jsonb_build_object('ok', true, 'colonia', v_nombre,
                            'anterior', v_old, 'nuevo', p_umbral);
END $function$;

CREATE OR REPLACE FUNCTION vecino.face_panel_data()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_col uuid;
BEGIN
  IF NOT vecino.is_admin() THEN
    RAISE EXCEPTION 'Solo el comité puede ver este panel.';
  END IF;
  v_col := vecino.my_colonia_id();
  RETURN jsonb_build_object(
    'pendientes', (
      SELECT COALESCE(jsonb_agg(to_jsonb(p) ORDER BY p.created_at), '[]'::jsonb) FROM (
        SELECT f.id, f.nombre, f.created_at, h.numero AS casa,
               pr.nombre AS subido_por
        FROM vecino.face_enrollments f
        JOIN vecino.houses h ON h.id = f.house_id
        LEFT JOIN vecino.profiles pr ON pr.id = f.profile_id
        WHERE f.status = 'recibida' AND h.colonia_id = v_col
      ) p
    ),
    'activos', (
      SELECT COALESCE(jsonb_agg(to_jsonb(a) ORDER BY a.casa, a.nombre), '[]'::jsonb) FROM (
        SELECT f.id, f.enroll_no, f.nombre, f.status, f.motivo,
               f.enrolled_at, f.suspended_at, h.numero AS casa
        FROM vecino.face_enrollments f
        JOIN vecino.houses h ON h.id = f.house_id
        WHERE f.status IN ('aprobada','enrolada','suspendida') AND h.colonia_id = v_col
      ) a
    ),
    'pendiente_borrado', (
      SELECT count(*) FROM vecino.face_enrollments f
        JOIN vecino.houses h ON h.id = f.house_id
      WHERE f.status = 'retirada' AND f.enrolled_at IS NOT NULL
        AND f.terminal_removed_at IS NULL AND h.colonia_id = v_col
    )
  );
END $function$;

-- face_photo / face_retire: el guard viejo era `house_id NOT IN (…)` y un
-- perfil SIN casa metía un NULL en la lista → la comparación daba NULL y el
-- guard no disparaba. Ahora es EXISTS, y el comité sólo alcanza a su villa.
CREATE OR REPLACE FUNCTION vecino.face_photo(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE r record;
BEGIN
  SELECT house_id, photo_b64 INTO r FROM vecino.face_enrollments WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Registro no encontrado.'; END IF;
  IF NOT vecino._face_alcanza(r.house_id) THEN
    RAISE EXCEPTION 'Ese rostro no es de tu casa.';
  END IF;
  RETURN jsonb_build_object('ok', true, 'photo_b64', r.photo_b64);
END $function$;

CREATE OR REPLACE FUNCTION vecino._face_alcanza(p_house_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'vecino', 'auth'
AS $function$
  SELECT p_house_id IS NOT NULL
     AND (
       -- El comité, sólo dentro de SU villa.
       (vecino.is_admin() AND EXISTS (
          SELECT 1 FROM vecino.houses h
           WHERE h.id = p_house_id AND h.colonia_id = vecino.my_colonia_id()))
       -- El vecino, sólo su casa (EXISTS: un perfil sin casa ya no pasa por NULL).
       OR EXISTS (SELECT 1 FROM vecino.profiles pr
                   WHERE pr.id = auth.uid() AND pr.house_id = p_house_id)
       OR EXISTS (SELECT 1 FROM vecino.house_members hm
                   WHERE hm.profile_id = auth.uid() AND hm.house_id = p_house_id)
     )
$function$;

CREATE OR REPLACE FUNCTION vecino.face_retire(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE r record;
BEGIN
  SELECT * INTO r FROM vecino.face_enrollments WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Registro no encontrado.'; END IF;
  IF NOT vecino._face_alcanza(r.house_id) THEN
    RAISE EXCEPTION 'Ese rostro no es de tu casa.';
  END IF;
  IF r.status = 'retirada' THEN RETURN jsonb_build_object('ok', true); END IF;
  UPDATE vecino.face_enrollments SET status = 'retirada' WHERE id = p_id;
  RETURN jsonb_build_object('ok', true,
    'pendiente_borrado', r.enrolled_at IS NOT NULL AND r.terminal_removed_at IS NULL);
END $function$;

CREATE OR REPLACE FUNCTION vecino.face_review(p_id uuid, p_aprobar boolean, p_motivo text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'public'
AS $function$
DECLARE r record;
BEGIN
  IF NOT vecino.is_admin() THEN
    RAISE EXCEPTION 'Solo el comité puede revisar rostros.';
  END IF;
  SELECT f.* INTO r FROM vecino.face_enrollments f
    JOIN vecino.houses h ON h.id = f.house_id
   WHERE f.id = p_id AND h.colonia_id = vecino.my_colonia_id()
   FOR UPDATE OF f;
  IF NOT FOUND THEN RAISE EXCEPTION 'Registro no encontrado.'; END IF;
  IF r.status <> 'recibida' THEN
    RAISE EXCEPTION 'Este rostro ya fue revisado (estado: %).', r.status;
  END IF;
  IF p_aprobar THEN
    UPDATE vecino.face_enrollments
       SET status = 'aprobada', approved_by = auth.uid(), approved_at = now(), motivo = NULL
     WHERE id = p_id;
  ELSE
    IF COALESCE(btrim(p_motivo), '') = '' THEN
      RAISE EXCEPTION 'Indica el motivo del rechazo (el vecino lo verá).';
    END IF;
    UPDATE vecino.face_enrollments
       SET status = 'rechazada', approved_by = auth.uid(), approved_at = now(),
           motivo = btrim(p_motivo)
     WHERE id = p_id;
  END IF;
  RETURN jsonb_build_object('ok', true, 'status',
    CASE WHEN p_aprobar THEN 'aprobada' ELSE 'rechazada' END);
END $function$;

CREATE OR REPLACE FUNCTION vecino.baja_vehiculo_comite(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'auth'
AS $function$
DECLARE
  v vecino.vehicles%ROWTYPE;
  v_casa text;
  v_tags_activos int;
BEGIN
  IF NOT vecino.is_admin() THEN
    RAISE EXCEPTION 'Solo el comité puede dar de baja vehículos.';
  END IF;

  SELECT * INTO v FROM vecino.vehicles
   WHERE id = p_id AND colonia_id = vecino.my_colonia_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'El vehículo no existe.'; END IF;

  SELECT numero INTO v_casa FROM vecino.houses WHERE id = v.house_id;

  -- Defensivo: hoy ningún tag del panel está ligado a vehículos, pero si
  -- algún día lo está, avisamos (el FK es ON DELETE SET NULL — el tag
  -- seguiría activo en el panel y hay que suspenderlo desde el panel RFID).
  SELECT count(*) INTO v_tags_activos
  FROM vecino.rfid_tags
  WHERE vehicle_id = p_id AND status = 'activo';

  DELETE FROM vecino.vehicles WHERE id = p_id;

  RETURN jsonb_build_object(
    'ok', true,
    'placa', v.placa,
    'casa', v_casa,
    'aviso_rfid', CASE WHEN v_tags_activos > 0
      THEN v_tags_activos || ' tag(s) RFID activos quedaron sin vehículo — revisa el panel de acceso.'
      ELSE NULL END
  );
END $function$;

REVOKE EXECUTE ON FUNCTION vecino._face_alcanza(uuid) FROM PUBLIC, authenticated, anon;

COMMENT ON TABLE vecino.rfid_service IS
  'OBSOLETA desde la migr. 098: el latido vive en puentes.last_seen_at (una fila por caseta).';

NOTIFY pgrst, 'reload schema';
