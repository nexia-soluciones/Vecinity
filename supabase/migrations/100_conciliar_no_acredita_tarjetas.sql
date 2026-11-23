-- =============================================================================
-- 100_conciliar_no_acredita_tarjetas.sql — Un pago de tarjeta no entra como mantenimiento
-- (Vibe Check Juan 2026-11-23)
-- =============================================================================
-- Incidente: el 10-ago el Auto-conciliar (conciliar_abono, paso «casa explícita»)
-- acreditó como MANTENIMIENTO 13 depósitos cuyo concepto decía tarjeta/tag/acceso
-- («tarjeta casa 107», «TAG Casa 188»…) de tarjetas YA aprobadas por comprobante:
-- doble conteo de $2,700 en 11 casas (corregido con
-- scripts/correccion_tarjetas_2026-11-23.sql). conciliar_abono sólo deduplicaba
-- contra transactions.banco_hash; nunca preguntaba si el dinero era de tarjeta,
-- ni si la fila del banco ya estaba marcada 'tarjeta' (migr. 088).
--
-- Candado (el invariante vive en la BD, no en la disciplina del botón):
--   1. SIEMPRE: una fila del banco en estado 'tarjeta' no se liga a un abono
--      (conciliar_abono, conciliar_auto, conciliar_confirmar).
--   2. POR OMISIÓN: conciliar_abono no acredita un depósito que PAREZCA tarjeta
--      (concepto con tarjeta/tag/acceso/cred/placa, o monto múltiplo de 150 ≤ $600;
--      la cuota de Catania es $750). Devuelve {parece_tarjeta, motivo} y el comité
--      decide: 🎫 marcar tarjeta, o reintentar con p_es_mantenimiento => true
--      (p.ej. un convenio semanal de $300).
--   3. conciliar_auto (match por clave de rastreo del comprobante del vecino) no
--      aprueba si el CONCEPTO del banco dice tarjeta (el monto solo no basta: el
--      vecino declaró ese comprobante como abono).
-- =============================================================================

-- --- 1. Helpers ---------------------------------------------------------------
CREATE OR REPLACE FUNCTION vecino._parece_tarjeta(p_concepto text, p_monto numeric)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN coalesce(p_concepto,'') ~* '(tarj|\mtag\M|acceso|ascceso|asceso|\mtac\M|\mtj\M|\mcred|placa|\mtar\M)'
      THEN 'concepto'
    WHEN coalesce(p_monto,0) > 0 AND p_monto <= 600 AND p_monto % 150 = 0
      THEN 'monto'
    ELSE NULL END
$$;

CREATE OR REPLACE FUNCTION vecino._mov_es_tarjeta(p_col uuid, p_banco_hash text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = vecino AS $$
  SELECT coalesce((SELECT estado = 'tarjeta' FROM vecino.bank_movs
                    WHERE colonia_id = p_col AND banco_hash = p_banco_hash), false)
$$;

-- --- 2. conciliar_abono v3: + p_es_mantenimiento --------------------------------
--     Param nuevo con DEFAULT → DROP de la firma vieja (sobrecarga ambigua en PostgREST).
DROP FUNCTION IF EXISTS vecino.conciliar_abono(uuid, numeric, text, text, text, date);
CREATE OR REPLACE FUNCTION vecino.conciliar_abono(
  p_house_id uuid, p_monto numeric, p_concepto text, p_banco_hash text,
  p_ref_key text DEFAULT NULL, p_fecha date DEFAULT NULL,
  p_es_mantenimiento boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'auth' AS $function$
DECLARE
  v_col          uuid := vecino.my_colonia_id();
  v_id           uuid;
  v_match_id     uuid;
  v_match_estado vecino.approval_state;
  v_motivo       text;
BEGIN
  IF NOT vecino.is_admin() THEN RAISE EXCEPTION 'Solo el comité.'; END IF;
  IF p_house_id IS NULL THEN RAISE EXCEPTION 'Selecciona la casa.'; END IF;
  IF coalesce(p_monto,0) <= 0 THEN RAISE EXCEPTION 'El monto debe ser mayor a 0.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM vecino.houses WHERE id = p_house_id AND colonia_id = v_col) THEN
    RAISE EXCEPTION 'La casa no pertenece a tu colonia.';
  END IF;

  -- Dedup: si esa fila del banco ya se importó, no la dupliques.
  IF p_banco_hash IS NOT NULL AND EXISTS (
       SELECT 1 FROM vecino.transactions
        WHERE colonia_id = v_col AND banco_hash = p_banco_hash) THEN
    RETURN jsonb_build_object('ok', false, 'dup', true);
  END IF;

  -- 🔒 1: ya es pago de tarjeta → nunca mantenimiento (sin excepción).
  IF p_banco_hash IS NOT NULL AND vecino._mov_es_tarjeta(v_col, p_banco_hash) THEN
    RETURN jsonb_build_object('ok', false, 'tarjeta', true);
  END IF;

  -- 🔒 2: parece tarjeta → el comité decide (salvo que confirme mantenimiento).
  IF NOT coalesce(p_es_mantenimiento, false) THEN
    v_motivo := vecino._parece_tarjeta(
      coalesce((SELECT concepto FROM vecino.bank_movs
                 WHERE colonia_id = v_col AND banco_hash = p_banco_hash), p_concepto),
      p_monto);
    IF v_motivo IS NOT NULL THEN
      RETURN jsonb_build_object('ok', false, 'parece_tarjeta', true, 'motivo', v_motivo);
    END IF;
  END IF;

  -- CANDADO anti-dup: ¿el vecino ya subió un comprobante para este pago? → enlázalo.
  SELECT t.id, t.estado
    INTO v_match_id, v_match_estado
    FROM vecino.transactions t
   WHERE t.colonia_id = v_col
     AND t.house_id   = p_house_id
     AND t.tipo = 'abono'
     AND t.estado IN ('pendiente','aprobado')
     AND t.banco_hash IS NULL
     AND t.comprobante_url IS NOT NULL
     AND t.monto = p_monto
     AND (p_fecha IS NULL OR abs(
           coalesce(
             CASE WHEN (t.comprobante_ocr->>'fecha') ~ '^\d{4}-\d{2}-\d{2}$'
                  THEN (t.comprobante_ocr->>'fecha')::date END,
             (t.created_at AT TIME ZONE 'America/Mexico_City')::date
           ) - p_fecha) <= 3)
   ORDER BY t.created_at DESC
   LIMIT 1;

  IF v_match_id IS NOT NULL THEN
    UPDATE vecino.transactions
       SET banco_hash = p_banco_hash,
           concepto = concepto || ' · conciliado banco '
                      || coalesce(p_fecha::text, to_char(now(),'YYYY-MM-DD'))
     WHERE id = v_match_id;
    IF v_match_estado = 'pendiente' THEN
      PERFORM vecino.resolver_transaccion(v_match_id, true);
    END IF;

    IF p_ref_key IS NOT NULL AND btrim(p_ref_key) <> '' THEN
      INSERT INTO vecino.bank_ref_map (colonia_id, ref_key, house_id)
      VALUES (v_col, btrim(p_ref_key), p_house_id)
      ON CONFLICT (colonia_id, ref_key)
        DO UPDATE SET house_id = EXCLUDED.house_id,
                      veces = vecino.bank_ref_map.veces + 1,
                      updated_at = now();
    END IF;

    RETURN jsonb_build_object('ok', true, 'id', v_match_id, 'linked', true);
  END IF;

  INSERT INTO vecino.transactions (colonia_id, house_id, tipo, monto, concepto, estado, banco_hash)
  VALUES (v_col, p_house_id, 'abono', p_monto,
          coalesce(nullif(btrim(p_concepto), ''), 'Pago conciliado (banco)'),
          'pendiente', p_banco_hash)
  RETURNING id INTO v_id;

  PERFORM vecino.resolver_transaccion(v_id, true);

  IF p_ref_key IS NOT NULL AND btrim(p_ref_key) <> '' THEN
    INSERT INTO vecino.bank_ref_map (colonia_id, ref_key, house_id)
    VALUES (v_col, btrim(p_ref_key), p_house_id)
    ON CONFLICT (colonia_id, ref_key)
      DO UPDATE SET house_id = EXCLUDED.house_id,
                    veces = vecino.bank_ref_map.veces + 1,
                    updated_at = now();
  END IF;

  RETURN jsonb_build_object('ok', true, 'id', v_id, 'linked', false);
END $function$;
GRANT EXECUTE ON FUNCTION vecino.conciliar_abono(uuid, numeric, text, text, text, date, boolean) TO authenticated;

-- --- 3. conciliar_auto: no aprueba un depósito de tarjeta ------------------------
CREATE OR REPLACE FUNCTION vecino.conciliar_auto(
  p_banco_hash text, p_banco_concepto text, p_monto numeric, p_fecha date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'auth' AS $function$
DECLARE
  v_col     uuid := vecino.my_colonia_id();
  v_refnorm text := vecino._norm_ref(p_banco_concepto);
  v_id      uuid;
  v_house   uuid;
  v_num     text;
  v_cnt     int;
BEGIN
  IF NOT vecino.is_admin() THEN RAISE EXCEPTION 'Solo el comité.'; END IF;

  IF p_banco_hash IS NOT NULL AND EXISTS (
       SELECT 1 FROM vecino.transactions
        WHERE colonia_id = v_col AND banco_hash = p_banco_hash) THEN
    RETURN jsonb_build_object('ok', false, 'dup', true);
  END IF;

  -- 🔒 tarjeta: ya marcada, o el concepto del banco lo dice.
  IF p_banco_hash IS NOT NULL AND vecino._mov_es_tarjeta(v_col, p_banco_hash) THEN
    RETURN jsonb_build_object('ok', true, 'matched', false, 'tarjeta', true);
  END IF;
  IF vecino._parece_tarjeta(p_banco_concepto, NULL) = 'concepto' THEN
    RETURN jsonb_build_object('ok', true, 'matched', false, 'parece_tarjeta', true, 'motivo', 'concepto');
  END IF;

  WITH cand AS (
    SELECT t.id, t.house_id
    FROM vecino.transactions t
    WHERE t.colonia_id = v_col
      AND t.tipo = 'abono'
      AND t.estado = 'pendiente'
      AND t.ref_rastreo IS NOT NULL
      AND length(t.ref_rastreo) >= 6
      AND position(t.ref_rastreo IN v_refnorm) > 0
      AND (p_monto IS NULL OR t.monto = p_monto)
  )
  SELECT count(*), (array_agg(id))[1], (array_agg(house_id))[1]
    INTO v_cnt, v_id, v_house FROM cand;

  IF v_cnt = 0 THEN
    RETURN jsonb_build_object('ok', true, 'matched', false, 'ambiguo', false);
  ELSIF v_cnt > 1 THEN
    RETURN jsonb_build_object('ok', true, 'matched', false, 'ambiguo', true);
  END IF;

  UPDATE vecino.transactions
     SET banco_hash = p_banco_hash,
         concepto = concepto || ' · conciliado banco ' || coalesce(p_fecha::text, to_char(now(),'YYYY-MM-DD'))
   WHERE id = v_id;
  PERFORM vecino.resolver_transaccion(v_id, true);

  SELECT numero INTO v_num FROM vecino.houses WHERE id = v_house;
  RETURN jsonb_build_object('ok', true, 'matched', true, 'abono_id', v_id, 'casa', v_num);
END $function$;

-- --- 4. conciliar_confirmar: tampoco liga una fila 'tarjeta' ---------------------
CREATE OR REPLACE FUNCTION vecino.conciliar_confirmar(
  p_abono_id uuid, p_banco_hash text, p_fecha date DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'auth' AS $function$
DECLARE
  v_col   uuid := vecino.my_colonia_id();
  t       vecino.transactions%ROWTYPE;
  v_num   text;
BEGIN
  IF NOT vecino.is_admin() THEN RAISE EXCEPTION 'Solo el comité.'; END IF;

  IF p_banco_hash IS NOT NULL AND EXISTS (
       SELECT 1 FROM vecino.transactions
        WHERE colonia_id = v_col AND banco_hash = p_banco_hash) THEN
    RETURN jsonb_build_object('ok', false, 'dup', true);
  END IF;

  IF p_banco_hash IS NOT NULL AND vecino._mov_es_tarjeta(v_col, p_banco_hash) THEN
    RAISE EXCEPTION 'Ese depósito ya está marcado como pago de tarjeta; no puede ir a mantenimiento.';
  END IF;

  SELECT * INTO t FROM vecino.transactions WHERE id = p_abono_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'El abono no existe.'; END IF;
  IF t.colonia_id <> v_col THEN RAISE EXCEPTION 'El abono no es de tu colonia.'; END IF;
  IF t.tipo <> 'abono' OR t.estado <> 'pendiente' THEN
    RAISE EXCEPTION 'Ese abono ya no está pendiente.';
  END IF;

  UPDATE vecino.transactions
     SET banco_hash = p_banco_hash,
         concepto = concepto || ' · conciliado banco '
                    || coalesce(p_fecha::text, to_char(now(),'YYYY-MM-DD'))
   WHERE id = p_abono_id;

  PERFORM vecino.resolver_transaccion(p_abono_id, true);

  SELECT numero INTO v_num FROM vecino.houses WHERE id = t.house_id;
  RETURN jsonb_build_object('ok', true, 'abono_id', p_abono_id, 'casa', v_num);
END $function$;

NOTIFY pgrst, 'reload schema';
