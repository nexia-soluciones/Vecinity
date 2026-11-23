-- qa_100.sql — candado «un pago de tarjeta no entra como mantenimiento» (migr. 100)
-- Corre como el comité (casa 128) sobre filas del banco de PRUEBA; termina con RAISE
-- → rollback total, no deja rastro. Contra las funciones VIEJAS debe dar fallas en
-- c1, c2, c4, c6, c7 (mutación = sin migración 100); con la 100, 0 fallas.
DO $$
DECLARE
  v_col  constant uuid := 'ce43b59c-529b-4960-8dd7-d975e43ac2fb';
  v_casa uuid;
  v_s0   numeric;
  r      jsonb;
  v_ok   int := 0;
  v_bad  text := '';
  v_n    int;
  h1 text := 'qa100-' || md5(random()::text);
  h2 text := 'qa100-' || md5(random()::text);
  h4 text := 'qa100-' || md5(random()::text);
  h5 text := 'qa100-' || md5(random()::text);
  h7 text := 'qa100-' || md5(random()::text);
BEGIN
  PERFORM set_config('request.jwt.claims',
    '{"sub":"69230445-3145-42b9-a331-bf86b1342bc3","role":"authenticated"}', true);
  SELECT id, saldo INTO v_casa, v_s0 FROM vecino.houses WHERE colonia_id = v_col AND numero = '101';

  INSERT INTO vecino.bank_movs (colonia_id, fecha, tipo, monto, concepto, banco_hash, estado) VALUES
    (v_col, current_date, 'abono', 150, 'SPEI tarjeta casa 101', h1, 'pendiente'),
    (v_col, current_date, 'abono', 300, 'BNET convenio semanal C101', h2, 'pendiente'),
    (v_col, current_date, 'abono', 750, 'BNET C101 mtto', h4, 'tarjeta'),
    (v_col, current_date, 'abono', 750, 'SPEI C 101 mes julio', h5, 'pendiente'),
    (v_col, current_date, 'abono', 150, 'BNET acceso C101', h7, 'tarjeta');

  -- c1: concepto de tarjeta → no se acredita
  BEGIN
    r := vecino.conciliar_abono(v_casa, 150, 'Pago banco · SPEI tarjeta casa 101', h1, NULL, current_date);
    SELECT count(*) INTO v_n FROM vecino.transactions WHERE banco_hash = h1;
    IF v_n = 0 AND r->>'motivo' = 'concepto' THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || 'c1 '; END IF;
  EXCEPTION WHEN OTHERS THEN v_bad := v_bad || 'c1(' || SQLERRM || ') '; END;

  -- c2: monto 300 sin palabra clave → se detiene por monto
  BEGIN
    r := vecino.conciliar_abono(v_casa, 300, 'Pago banco · BNET convenio semanal C101', h2, NULL, current_date);
    SELECT count(*) INTO v_n FROM vecino.transactions WHERE banco_hash = h2;
    IF v_n = 0 AND r->>'motivo' = 'monto' THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || 'c2 '; END IF;
  EXCEPTION WHEN OTHERS THEN v_bad := v_bad || 'c2(' || SQLERRM || ') '; END;

  -- c3: el comité confirma mantenimiento → entra y baja el saldo 300
  BEGIN
    r := vecino.conciliar_abono(v_casa, 300, 'Pago banco · BNET convenio semanal C101', h2, NULL, current_date, true);
    IF (r->>'ok')::boolean AND (SELECT saldo FROM vecino.houses WHERE id = v_casa) = v_s0 - 300
      THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || 'c3 '; END IF;
  EXCEPTION WHEN OTHERS THEN v_bad := v_bad || 'c3(' || SQLERRM || ') '; END;

  -- c4: fila ya 'tarjeta' → ni forzando entra
  BEGIN
    r := vecino.conciliar_abono(v_casa, 750, 'Pago banco · BNET C101 mtto', h4, NULL, current_date, true);
    SELECT count(*) INTO v_n FROM vecino.transactions WHERE banco_hash = h4;
    IF v_n = 0 AND (r->>'tarjeta')::boolean THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || 'c4 '; END IF;
  EXCEPTION WHEN OTHERS THEN v_bad := v_bad || 'c4(' || SQLERRM || ') '; END;

  -- c5: control — cuota normal de $750 sigue entrando sola
  BEGIN
    r := vecino.conciliar_abono(v_casa, 750, 'Pago banco · SPEI C 101 mes julio', h5, NULL, current_date);
    IF (r->>'ok')::boolean AND (SELECT saldo FROM vecino.houses WHERE id = v_casa) = v_s0 - 1050
      THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || 'c5 '; END IF;
  EXCEPTION WHEN OTHERS THEN v_bad := v_bad || 'c5(' || SQLERRM || ') '; END;

  -- c6: conciliar_auto con concepto de tarjeta → no aprueba
  BEGIN
    r := vecino.conciliar_auto(h1, 'SPEI tarjeta casa 101', 150, current_date);
    IF (r->>'parece_tarjeta')::boolean THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || 'c6 '; END IF;
  EXCEPTION WHEN OTHERS THEN v_bad := v_bad || 'c6(' || SQLERRM || ') '; END;

  -- c7: conciliar_confirmar sobre fila 'tarjeta' → rechazo con su mensaje
  BEGIN
    r := vecino.conciliar_confirmar(gen_random_uuid(), h7, current_date);
    v_bad := v_bad || 'c7(sin rechazo) ';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%marcado como pago de tarjeta%' THEN v_ok := v_ok + 1;
    ELSE v_bad := v_bad || 'c7(' || SQLERRM || ') '; END IF;
  END;

  -- c8: clasificador — falsos positivos conocidos
  BEGIN
    IF vecino._parece_tarjeta('JULIO C 222', 750) IS NULL
       AND vecino._parece_tarjeta('Pago mtto casa 110', 1500) IS NULL
       AND vecino._parece_tarjeta('TAG Casa 188', 150) = 'concepto'
       AND vecino._parece_tarjeta('Casa 188 Octubre', 600) = 'monto'
      THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || 'c8 '; END IF;
  EXCEPTION WHEN OTHERS THEN v_bad := v_bad || 'c8(' || SQLERRM || ') '; END;

  RAISE EXCEPTION 'QA100 ok=%/8 fallas=[%]', v_ok, btrim(v_bad);
END $$
