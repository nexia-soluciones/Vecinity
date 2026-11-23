-- =============================================================================
-- 101_corte_banco_registra_gastos.sql — Subir el estado de cuenta YA registra los gastos
-- (Vibe Check Juan 2026-11-23: «lo del banco manda», sin duplicar)
-- =============================================================================
-- Incidente: desde agosto el comité subía el Excel del banco (subir_corte_banco →
-- bank_movs) pero nadie apretaba el SEGUNDO botón «Importar gastos»: 115 cargos
-- ($394k, jul–nov) nunca llegaron a colonia_expenses y Gastos/Finanzas quedaron en
-- blanco. Backfill: scripts/backfill_gastos_banco_2026-11.sql.
--
-- Fix (el invariante vive en la BD, no en un botón):
--   1. Cada CARGO nuevo que entra en subir_corte_banco pasa en el mismo paso por
--      importar_gasto_banco: recurrente conocido → clasificado; lo demás → bandeja
--      «sin clasificar» de /gastos. El trigger trg_marcar_mov_banco_exp lo marca 'gasto'.
--   2. Una fila que ya vino en OTRO archivo con el concepto recortado (misma fecha,
--      tipo y monto; un concepto es prefijo del otro → otra huella) entra como
--      'descartado' con nota: el mismo movimiento no se cuenta dos veces (cargos y abonos).
-- Firma y llaves de respuesta previas intactas; se agregan gastos_* y duplicados_exportacion.
-- =============================================================================
CREATE OR REPLACE FUNCTION vecino.subir_corte_banco(p_archivo text, p_filas jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'auth' AS $function$
DECLARE
  v_col    uuid := vecino.my_colonia_id();
  v_upload uuid;
  v_tot    int := 0;
  v_nuevas int := 0;
  v_dup    int := 0;
  v_dupexp int := 0;
  v_gcla   int := 0;
  v_gban   int := 0;
  v_min    date;
  v_max    date;
  r        record;
  v_estado text;
  v_nota   text;
  v_res    jsonb;
BEGIN
  IF NOT vecino.is_admin() THEN RAISE EXCEPTION 'Solo el comité.'; END IF;
  IF p_filas IS NULL OR jsonb_typeof(p_filas) <> 'array' OR jsonb_array_length(p_filas) = 0 THEN
    RAISE EXCEPTION 'No hay filas que guardar.';
  END IF;

  INSERT INTO vecino.bank_uploads (colonia_id, subido_por, archivo)
  VALUES (v_col, auth.uid(), nullif(btrim(coalesce(p_archivo,'')),''))
  RETURNING id INTO v_upload;

  FOR r IN
    SELECT * FROM jsonb_to_recordset(p_filas)
      AS x(fecha date, tipo text, monto numeric, concepto text, hash text)
  LOOP
    CONTINUE WHEN r.hash IS NULL OR btrim(r.hash) = ''
             OR r.fecha IS NULL OR coalesce(r.monto,0) <= 0
             OR r.tipo NOT IN ('abono','cargo');
    v_tot := v_tot + 1;
    v_min := least(coalesce(v_min, r.fecha), r.fecha);
    v_max := greatest(coalesce(v_max, r.fecha), r.fecha);
    v_nota := NULL;

    -- si ya está resuelta en el sistema, entra marcada (no vuelve a pendientes)
    v_estado := CASE
      WHEN r.tipo = 'abono' AND EXISTS (
        SELECT 1 FROM vecino.transactions
         WHERE colonia_id = v_col AND banco_hash = r.hash) THEN 'conciliado'
      WHEN r.tipo = 'cargo' AND EXISTS (
        SELECT 1 FROM vecino.colonia_expenses
         WHERE colonia_id = v_col AND banco_hash = r.hash) THEN 'gasto'
      ELSE 'pendiente' END;

    -- 🔒 el mismo movimiento ya vino en otro archivo con el concepto recortado
    IF v_estado = 'pendiente'
       AND NOT EXISTS (SELECT 1 FROM vecino.bank_movs WHERE colonia_id = v_col AND banco_hash = r.hash)
       AND EXISTS (
         SELECT 1 FROM vecino.bank_movs b
          WHERE b.colonia_id = v_col AND b.tipo = r.tipo AND b.fecha = r.fecha AND b.monto = r.monto
            AND b.upload_id IS DISTINCT FROM v_upload AND b.estado <> 'descartado'
            AND (btrim(b.concepto) LIKE btrim(coalesce(r.concepto,'')) || '%'
                 OR btrim(coalesce(r.concepto,'')) LIKE btrim(b.concepto) || '%')) THEN
      v_estado := 'descartado';
      v_nota := 'Duplicado de exportación: el mismo movimiento ya vino en otro archivo con el concepto recortado';
    END IF;

    INSERT INTO vecino.bank_movs
      (colonia_id, upload_id, fecha, tipo, monto, concepto, banco_hash, estado, nota)
    VALUES (v_col, v_upload, r.fecha, r.tipo, r.monto,
            coalesce(btrim(r.concepto),''), r.hash, v_estado, v_nota)
    ON CONFLICT (colonia_id, banco_hash) DO NOTHING;

    IF FOUND THEN
      v_nuevas := v_nuevas + 1;
      IF v_estado = 'descartado' THEN v_dupexp := v_dupexp + 1; END IF;
      -- cargo nuevo → gasto de la colonia en el mismo paso
      IF r.tipo = 'cargo' AND v_estado = 'pendiente' THEN
        v_res := vecino.importar_gasto_banco(r.fecha, r.monto, coalesce(btrim(r.concepto),''), r.hash);
        IF v_res->>'estado' = 'clasificado' THEN v_gcla := v_gcla + 1;
        ELSIF coalesce((v_res->>'ok')::boolean, false) THEN v_gban := v_gban + 1; END IF;
      END IF;
    ELSE
      v_dup := v_dup + 1;
    END IF;
  END LOOP;

  UPDATE vecino.bank_uploads
     SET fecha_min = v_min, fecha_max = v_max,
         total_filas = v_tot, nuevas = v_nuevas, duplicadas = v_dup
   WHERE id = v_upload;

  RETURN jsonb_build_object('ok', true, 'upload_id', v_upload,
    'total', v_tot, 'nuevas', v_nuevas, 'ya_estaban', v_dup,
    'fecha_min', v_min, 'fecha_max', v_max,
    'gastos_clasificados', v_gcla, 'gastos_bandeja', v_gban,
    'duplicados_exportacion', v_dupexp);
END $function$;

NOTIFY pgrst, 'reload schema';
