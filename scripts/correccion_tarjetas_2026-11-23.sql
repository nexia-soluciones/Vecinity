-- =============================================================================
-- correccion_tarjetas_2026-11-23.sql — Pagos de tarjeta acreditados como mantenimiento
-- (Vibe Check Juan 2026-11-23)
-- =============================================================================
-- El 10-ago (17:52) el Auto-conciliar de /conciliacion creó abonos de MANTENIMIENTO
-- (conciliar_abono, paso «casa explícita») con depósitos cuyo concepto dice
-- tarjeta/tag/acceso/cred: «tarjeta casa 107», «TAG Casa 188»… Esas tarjetas ya
-- estaban APROBADAS por comprobante → el mismo dinero pagó la tarjeta Y bajó el
-- saldo. 166 y 196 ya se habían revertido el 23-jul y volvieron a entrar.
--
-- Corrección (patrón de la limpieza 088): por cada abono
--   · transactions → 'rechazado' + nota, banco_hash NULL (como en 088)
--   · houses.saldo += monto (positivo = adeudo) + estatus (respeta en_convenio)
--   · bank_movs → 'tarjeta' (sale de mantenimiento; el candado de 100 lo protege)
--   · card_requests aprobadas de la casa sin banco_hash → ligadas (monto/150 tarjetas)
-- 13 abonos · 11 casas · $2,700. 140 y 147 quedan FUERA (dudosos, los ve el comité).
--
-- Uso: con v_dry = true termina con RAISE (rollback) y el resumen en el mensaje.
-- =============================================================================
DO $$
DECLARE
  v_dry  boolean := true;   -- ← false para aplicar
  v_col  constant uuid := 'ce43b59c-529b-4960-8dd7-d975e43ac2fb';
  v_ids  constant uuid[] := ARRAY[
    '266b7eea-b064-4b09-8063-e069e1fbcd1c','4f2e8be5-639b-452c-b66b-d5d3b1fc7289', -- 101
    '4f532b0e-8f0b-4113-a0e1-511b29fd1f49','54aec5a2-68e8-42e1-9c80-9cbd742940ed', -- 107
    '6b1b01ce-ae3e-40f8-92fd-18871816fdb7',                                        -- 110
    'c6f276fe-c79e-4e67-b802-c8fb1896bef2',                                        -- 111
    'ef8f9b7a-350e-48a3-9249-3f51810e6f29',                                        -- 127
    'dc34f885-18eb-461c-8d79-f26060df8005',                                        -- 166
    '95cdca86-a298-4fba-861e-2b61a563d8d4',                                        -- 175
    'f9965c96-52bb-4818-9751-0baf2a0f93a9',                                        -- 182
    '7020bfca-30eb-48d9-bf0d-c39570356ade',                                        -- 196
    'f8107d88-8628-41be-88d4-d46f68d9005d',                                        -- 250
    '39bba2dc-c6f2-4b15-b8d5-5d17c967071c']::uuid[];                               -- 254
  r       record;
  v_cards uuid[];
  v_n     int;
  v_tot   numeric := 0;
  v_lig   int := 0;
  v_res   text := '';
BEGIN
  -- Guard: los 13 siguen exactamente como se diagnosticaron.
  IF (SELECT count(*) FROM vecino.transactions t
        JOIN vecino.bank_movs b ON b.colonia_id = t.colonia_id AND b.banco_hash = t.banco_hash
       WHERE t.id = ANY(v_ids) AND t.colonia_id = v_col AND t.tipo = 'abono'
         AND t.estado = 'aprobado' AND b.estado = 'conciliado'
         AND b.concepto ~* '(tarj|\mtag\M|acceso|\mtac\M|\mcred|placa|\mtar\M)') <> 13 THEN
    RAISE EXCEPTION 'Estado cambió desde el diagnóstico: no son 13 abonos aprobados con banco conciliado.';
  END IF;

  FOR r IN
    SELECT t.id, t.house_id, t.monto, t.banco_hash, h.numero
      FROM vecino.transactions t JOIN vecino.houses h ON h.id = t.house_id
     WHERE t.id = ANY(v_ids) ORDER BY h.numero, t.created_at
  LOOP
    UPDATE vecino.transactions
       SET estado = 'rechazado', banco_hash = NULL,
           concepto = concepto || ' · REVERTIDO: era pago de tarjeta, no mantenimiento (Auto-conciliar 10-ago; corrección 2026-11-23)'
     WHERE id = r.id AND estado = 'aprobado';

    UPDATE vecino.houses SET saldo = saldo + r.monto WHERE id = r.house_id;
    UPDATE vecino.houses
       SET estatus = CASE
         WHEN estatus = 'en_convenio' THEN 'en_convenio'::vecino.estatus_casa
         WHEN saldo > 0 THEN 'con_adeudo'::vecino.estatus_casa
         ELSE 'al_corriente'::vecino.estatus_casa END
     WHERE id = r.house_id;

    -- tarjetas que paga este depósito: monto/150, aprobadas, sin banco ligado
    v_n := (r.monto / 150)::int;
    SELECT array_agg(id) INTO v_cards FROM (
      SELECT c.id FROM vecino.card_requests c
       WHERE c.house_id = r.house_id AND NOT c.es_incluida AND c.pago_estado = 'aprobado'
         AND c.banco_hash IS NULL AND c.estado NOT IN ('cancelada','rechazada')
       ORDER BY c.created_at, c.id LIMIT v_n) q;
    UPDATE vecino.card_requests SET banco_hash = r.banco_hash WHERE id = ANY(coalesce(v_cards,'{}'));
    v_lig := v_lig + coalesce(array_length(v_cards,1),0);

    UPDATE vecino.bank_movs
       SET estado = 'tarjeta', resuelto_id = coalesce(v_cards[1], resuelto_id), resuelto_at = now(),
           nota = 'Pago de tarjeta (estaba acreditado como mantenimiento; corrección 2026-11-23)'
     WHERE colonia_id = v_col AND banco_hash = r.banco_hash AND estado = 'conciliado';

    v_tot := v_tot + r.monto;
    v_res := v_res || r.numero || ':$' || r.monto || '/' || coalesce(array_length(v_cards,1),0) || 'tj ';
  END LOOP;

  -- Invariantes de salida
  IF v_tot <> 2700 THEN RAISE EXCEPTION 'Total % <> 2700', v_tot; END IF;
  IF (SELECT count(*) FROM vecino.transactions WHERE id = ANY(v_ids) AND estado = 'rechazado' AND banco_hash IS NULL) <> 13 THEN
    RAISE EXCEPTION 'No quedaron 13 abonos revertidos.';
  END IF;
  IF EXISTS (  -- libro = saldo en toda la villa
    SELECT 1 FROM vecino.houses h
      LEFT JOIN (SELECT house_id, sum(CASE WHEN tipo='cargo' THEN monto ELSE -monto END) l
                   FROM vecino.transactions WHERE estado='aprobado' GROUP BY 1) x ON x.house_id = h.id
     WHERE h.colonia_id = v_col AND abs(h.saldo - coalesce(x.l,0)) > 0.5) THEN
    RAISE EXCEPTION 'Saldo y libro descuadrados tras la corrección.';
  END IF;

  IF v_dry THEN
    RAISE EXCEPTION 'DRY-OK total=% tarjetas_ligadas=% | %', v_tot, v_lig, v_res;
  END IF;
  RAISE NOTICE 'APLICADO total=% tarjetas_ligadas=% | %', v_tot, v_lig, v_res;
END $$
