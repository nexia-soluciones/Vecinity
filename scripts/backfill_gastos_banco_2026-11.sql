-- =============================================================================
-- backfill_gastos_banco_2026-11.sql — Los cargos del banco (jul–nov) a Gastos
-- (Vibe Check Juan 2026-11-23: «asegura que no se duplique y lo del banco manda»)
-- =============================================================================
-- Desde agosto nadie apretó «Importar gastos» en /conciliacion: el estado de cuenta
-- se subía (bank_movs) pero los cargos nunca pasaban a colonia_expenses → Gastos y
-- Finanzas vacíos desde julio. Este bloque:
--   1. Enseña al catálogo: SEGURIDAD → Vigilancia; RFC del jardinero → Jardinería.
--   2. Descarta 3 filas del banco DUPLICADAS entre exportaciones (mismo cargo, el
--      concepto recortado distinto → otra huella). Se queda la de concepto más largo.
--   3. Liga los 10 gastos de julio capturados a mano a su fila del banco (EL BANCO
--      MANDA: fecha, monto y concepto del banco; se conserva la categoría/descripción
--      que puso el comité). El trigger marca la fila 'gasto'.
--   4. Importa el resto con la MISMA función de la app (importar_gasto_banco,
--      impersonando al comité): recurrente conocido → clasificado; lo demás → bandeja.
-- Invariantes: 0 cargos pendientes, 0 huellas repetidas, gasto = banco por mes.
-- v_dry = true termina con RAISE (rollback) y el resumen.
-- =============================================================================
DO $$
DECLARE
  v_dry boolean := true;   -- ← false para aplicar
  v_col constant uuid := 'ce43b59c-529b-4960-8dd7-d975e43ac2fb';
  r     record;
  b     record;
  v_n   int;
  v_res jsonb;
  v_dup int := 0; v_lig int := 0; v_cla int := 0; v_ban int := 0;
  v_mes text := '';
BEGIN
  PERFORM set_config('request.jwt.claims',
    '{"sub":"69230445-3145-42b9-a331-bf86b1342bc3","role":"authenticated"}', true);

  -- 1. catálogo
  INSERT INTO vecino.expense_cat_map (colonia_id, keyword, categoria, origen, veces)
  SELECT v_col, k, c, 'aprendido', 1
    -- RFC del jardinero (persona física): NO va en el repo (público). Ya está en
    -- vecino.expense_cat_map; para re-correr, sustituir el marcador por el RFC real.
    FROM (VALUES ('SEGURIDAD','Vigilancia'), ('<RFC_JARDINERO>','Jardinería')) x(k,c)
   WHERE NOT EXISTS (SELECT 1 FROM vecino.expense_cat_map m WHERE m.colonia_id = v_col AND m.keyword = x.k);

  -- 2. duplicados entre exportaciones: misma fecha+monto, un concepto es prefijo del otro
  FOR r IN
    SELECT CASE WHEN length(btrim(a.concepto)) < length(btrim(c.concepto)) THEN a.id ELSE c.id END AS corto
      FROM vecino.bank_movs a
      JOIN vecino.bank_movs c ON c.colonia_id = a.colonia_id AND c.tipo = a.tipo AND c.fecha = a.fecha
                              AND c.monto = a.monto AND c.id > a.id AND c.upload_id <> a.upload_id
                              AND (btrim(a.concepto) LIKE btrim(c.concepto) || '%' OR btrim(c.concepto) LIKE btrim(a.concepto) || '%')
     WHERE a.colonia_id = v_col AND a.tipo = 'cargo' AND a.estado = 'pendiente' AND c.estado = 'pendiente'
  LOOP
    UPDATE vecino.bank_movs SET estado = 'descartado', resuelto_at = now(),
           nota = 'Duplicado de exportación: el mismo cargo vino en otro archivo con el concepto recortado (backfill 2026-11-23)'
     WHERE id = r.corto AND estado = 'pendiente';
    v_dup := v_dup + 1;
  END LOOP;
  IF v_dup <> 3 THEN RAISE EXCEPTION 'Se esperaban 3 duplicados, hubo %', v_dup; END IF;

  -- 3. gastos capturados a mano en julio cuya huella no existe en el banco → ligar
  FOR r IN
    SELECT e.* FROM vecino.colonia_expenses e
     WHERE e.colonia_id = v_col AND e.fecha_pago >= '2026-07-01'
       AND NOT EXISTS (SELECT 1 FROM vecino.bank_movs x WHERE x.colonia_id = v_col AND x.banco_hash = e.banco_hash)
  LOOP
    SELECT count(*) INTO v_n FROM vecino.bank_movs x
     WHERE x.colonia_id = v_col AND x.tipo = 'cargo' AND x.estado = 'pendiente' AND x.monto = r.monto
       AND x.fecha BETWEEN r.fecha_pago - 10 AND r.fecha_pago
       AND x.concepto LIKE left(r.concepto_banco, 35) || '%';
    IF v_n <> 1 THEN RAISE EXCEPTION 'Gasto % ($%) tiene % gemelos en el banco (se esperaba 1)', r.id, r.monto, v_n; END IF;
    SELECT * INTO b FROM vecino.bank_movs x
     WHERE x.colonia_id = v_col AND x.tipo = 'cargo' AND x.estado = 'pendiente' AND x.monto = r.monto
       AND x.fecha BETWEEN r.fecha_pago - 10 AND r.fecha_pago
       AND x.concepto LIKE left(r.concepto_banco, 35) || '%';
    UPDATE vecino.colonia_expenses
       SET banco_hash = b.banco_hash, fecha_pago = b.fecha, monto = b.monto, concepto_banco = b.concepto
     WHERE id = r.id;
    v_lig := v_lig + 1;
  END LOOP;
  IF v_lig <> 10 THEN RAISE EXCEPTION 'Se esperaban 10 gastos ligados, hubo %', v_lig; END IF;

  -- 4. el resto, con la función de la app
  FOR b IN
    SELECT * FROM vecino.bank_movs
     WHERE colonia_id = v_col AND tipo = 'cargo' AND estado = 'pendiente' ORDER BY fecha, id
  LOOP
    v_res := vecino.importar_gasto_banco(b.fecha, b.monto, b.concepto, b.banco_hash);
    IF NOT coalesce((v_res->>'ok')::boolean, false) THEN
      RAISE EXCEPTION 'importar_gasto_banco no importó % (%): %', b.id, b.concepto, v_res;
    END IF;
    IF v_res->>'estado' = 'clasificado' THEN v_cla := v_cla + 1; ELSE v_ban := v_ban + 1; END IF;
  END LOOP;

  -- invariantes
  IF EXISTS (SELECT 1 FROM vecino.bank_movs WHERE colonia_id = v_col AND tipo = 'cargo' AND estado = 'pendiente') THEN
    RAISE EXCEPTION 'Quedaron cargos pendientes en el banco.';
  END IF;
  IF EXISTS (SELECT banco_hash FROM vecino.colonia_expenses WHERE colonia_id = v_col AND banco_hash IS NOT NULL
              GROUP BY 1 HAVING count(*) > 1) THEN
    RAISE EXCEPTION 'Hay gastos con la misma huella del banco.';
  END IF;
  FOR r IN
    SELECT q.mes, q.banco,
           (SELECT coalesce(sum(e.monto),0) FROM vecino.colonia_expenses e
             WHERE e.colonia_id = v_col AND to_char(e.fecha_pago,'YYYY-MM') = q.mes) gastos
      FROM (SELECT to_char(x.fecha,'YYYY-MM') mes, sum(x.monto) banco
              FROM vecino.bank_movs x
             WHERE x.colonia_id = v_col AND x.tipo = 'cargo' AND x.estado = 'gasto'
             GROUP BY 1) q
     ORDER BY 1
  LOOP
    IF r.banco <> r.gastos THEN RAISE EXCEPTION 'Mes %: banco % ≠ gastos %', r.mes, r.banco, r.gastos; END IF;
    v_mes := v_mes || r.mes || '=$' || r.banco || ' ';
  END LOOP;

  IF v_dry THEN
    RAISE EXCEPTION 'DRY-OK dup=% ligados=% clasificados=% bandeja=% | %', v_dup, v_lig, v_cla, v_ban, v_mes;
  END IF;
  RAISE NOTICE 'APLICADO dup=% ligados=% clasificados=% bandeja=% | %', v_dup, v_lig, v_cla, v_ban, v_mes;
END $$
