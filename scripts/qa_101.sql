-- qa_101.sql — subir el estado de cuenta registra gastos y no duplica (migr. 101)
-- Como el comité; termina con RAISE → rollback. Contra la función VIEJA deben
-- fallar c1, c2, c3 (no registra gastos, no detecta el duplicado recortado).
DO $$
DECLARE
  v_col constant uuid := 'ce43b59c-529b-4960-8dd7-d975e43ac2fb';
  v_ok  int := 0;
  v_bad text := '';
  r     jsonb;
  t     text := md5(random()::text);
  h1 text := 'qa101-a-' || t;  h2 text := 'qa101-b-' || t;
  h3 text := 'qa101-c-' || t;  h4 text := 'qa101-d-' || t;
  v_cat text; v_est text; v_b text; v_n int;
BEGIN
  PERFORM set_config('request.jwt.claims',
    '{"sub":"69230445-3145-42b9-a331-bf86b1342bc3","role":"authenticated"}', true);

  -- fila «vieja» de otro archivo (concepto largo) para el caso del recortado
  INSERT INTO vecino.bank_movs (colonia_id, fecha, tipo, monto, concepto, banco_hash, estado)
  VALUES (v_col, current_date, 'cargo', 333.33, 'SERV BANCA QA101 COMISION 01 - 30 NOV', h4, 'pendiente');

  r := vecino.subir_corte_banco('qa101.xlsx', jsonb_build_array(
    jsonb_build_object('fecha', current_date, 'tipo','cargo','monto', 1234.56, 'concepto','PAGO CFE QA101 RFC: CFE 370814QI0','hash', h1),
    jsonb_build_object('fecha', current_date, 'tipo','cargo','monto', 987.65,  'concepto','SPEI ENVIADO PROVEEDOR DESCONOCIDO QA101','hash', h2),
    jsonb_build_object('fecha', current_date, 'tipo','cargo','monto', 333.33,  'concepto','SERV BANCA QA101 COMISION','hash', h3)));

  -- c1: cargo conocido → gasto clasificado CFE y banco 'gasto'
  SELECT e.categoria, e.estado INTO v_cat, v_est FROM vecino.colonia_expenses e WHERE e.banco_hash = h1;
  SELECT estado INTO v_b FROM vecino.bank_movs WHERE banco_hash = h1;
  IF v_cat = 'CFE (Luz)' AND v_est = 'clasificado' AND v_b = 'gasto' THEN v_ok := v_ok + 1;
  ELSE v_bad := v_bad || format('c1(%s/%s/%s) ', v_cat, v_est, v_b); END IF;

  -- c2: cargo desconocido → bandeja sin_clasificar
  SELECT e.estado INTO v_est FROM vecino.colonia_expenses e WHERE e.banco_hash = h2;
  IF v_est = 'sin_clasificar' THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || format('c2(%s) ', v_est); END IF;

  -- c3: el mismo cargo recortado de otro archivo → descartado, sin gasto
  SELECT estado INTO v_b FROM vecino.bank_movs WHERE banco_hash = h3;
  SELECT count(*) INTO v_n FROM vecino.colonia_expenses WHERE banco_hash = h3;
  IF v_b = 'descartado' AND v_n = 0 THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || format('c3(%s/%s) ', v_b, v_n); END IF;

  -- c4: volver a subir el mismo archivo no crea nada
  r := vecino.subir_corte_banco('qa101.xlsx', jsonb_build_array(
    jsonb_build_object('fecha', current_date, 'tipo','cargo','monto', 1234.56, 'concepto','PAGO CFE QA101 RFC: CFE 370814QI0','hash', h1)));
  SELECT count(*) INTO v_n FROM vecino.colonia_expenses WHERE banco_hash = h1;
  IF (r->>'nuevas')::int = 0 AND v_n = 1 THEN v_ok := v_ok + 1; ELSE v_bad := v_bad || format('c4(%s/%s) ', r->>'nuevas', v_n); END IF;

  RAISE EXCEPTION 'QA101 ok=%/4 fallas=[%]', v_ok, btrim(v_bad);
END $$
