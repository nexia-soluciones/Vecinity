-- qa_098.sql — arnés de 098: cada caseta sólo ve y toca SU villa, y el comité
-- de una villa no alcanza el acceso físico de otra.
--
-- Corre contra PRODUCCIÓN dentro de BEGIN … ROLLBACK: funciones, tablas y
-- guards reales, y no queda una sola fila. Siembra en la villa DEMO (Villa
-- Aurora) y en Catania, y fotografía los planes ANTES de la marca de inyección
-- para poder comparar la función vieja con la nueva (oráculo, sólo en seco).
-- bot_escalar/tg_send no llegan a Telegram: pg_net encola en la transacción y
-- el ROLLBACK se lo lleva.
BEGIN;

CREATE TEMP TABLE _r(n int, caso text, ok boolean, detalle text) ON COMMIT DROP;
CREATE TEMP TABLE _f(k text PRIMARY KEY, v text) ON COMMIT DROP;
CREATE TEMP TABLE _viejo(k text PRIMARY KEY, v jsonb) ON COMMIT DROP;

-- ── Siembra (antes de inyectar: el oráculo tiene que verla con la función vieja)
DO $$
DECLARE v_aur uuid; v_cat uuid; v_haur uuid; v_hcat uuid; v_id uuid;
BEGIN
  SELECT id INTO v_aur FROM vecino.colonias WHERE slug = 'villa-aurora-demo';
  SELECT id INTO v_cat FROM vecino.colonias WHERE slug = 'villa-catania-1';
  -- Casas al corriente y en 'auto' (así el plan emite 'enroll' para su tag nuevo).
  SELECT h.id INTO v_haur FROM vecino.houses h JOIN vecino.colonias c ON c.id = h.colonia_id
   WHERE h.colonia_id = v_aur AND h.rfid_override = 'auto'
     AND h.saldo < c.umbral_suspension_rfid ORDER BY h.numero LIMIT 1;
  SELECT h.id INTO v_hcat FROM vecino.houses h JOIN vecino.colonias c ON c.id = h.colonia_id
   WHERE h.colonia_id = v_cat AND h.rfid_override = 'auto'
     AND h.saldo < c.umbral_suspension_rfid ORDER BY h.numero LIMIT 1;

  IF v_aur IS NULL OR v_cat IS NULL OR v_haur IS NULL OR v_hcat IS NULL THEN
    INSERT INTO _r VALUES (0, 'fixture: villas y casas', false,
      format('aurora=%s catania=%s casa_aur=%s casa_cat=%s',
             v_aur IS NOT NULL, v_cat IS NOT NULL, v_haur, v_hcat));
    RETURN;
  END IF;

  INSERT INTO _f VALUES ('aur', v_aur::text), ('cat', v_cat::text),
                        ('haur', v_haur::text), ('hcat', v_hcat::text);

  INSERT INTO vecino.rfid_tags (colonia_id, house_id, codigo_tag, tipo, status)
  VALUES (v_aur, v_haur, 'QA098-AUR', 'vehiculo', 'activo') RETURNING id INTO v_id;
  INSERT INTO _f VALUES ('tag_aur', v_id::text);
  INSERT INTO vecino.rfid_tags (colonia_id, house_id, codigo_tag, tipo, status)
  VALUES (v_cat, v_hcat, 'QA098-CAT', 'vehiculo', 'activo') RETURNING id INTO v_id;
  INSERT INTO _f VALUES ('tag_cat', v_id::text);

  INSERT INTO vecino.face_enrollments (house_id, nombre, photo_b64, status)
  VALUES (v_haur, 'QA098 Aurora', 'eA==', 'aprobada') RETURNING id INTO v_id;
  INSERT INTO _f VALUES ('face_aur', v_id::text);
  INSERT INTO vecino.face_enrollments (house_id, nombre, photo_b64, status)
  VALUES (v_hcat, 'QA098 Catania', 'eA==', 'aprobada') RETURNING id INTO v_id;
  INSERT INTO _f VALUES ('face_cat', v_id::text);
  INSERT INTO vecino.face_enrollments (house_id, nombre, photo_b64, status)
  VALUES (v_haur, 'QA098 Aurora por revisar', 'eA==', 'recibida') RETURNING id INTO v_id;
  INSERT INTO _f VALUES ('face_aur_rec', v_id::text);
  INSERT INTO vecino.face_enrollments (house_id, nombre, photo_b64, status)
  VALUES (v_hcat, 'QA098 Catania por revisar', 'eA==', 'recibida') RETURNING id INTO v_id;
  INSERT INTO _f VALUES ('face_cat_rec', v_id::text);
END $$;

-- ── Foto previa (con las funciones tal como estén): oráculo del filtro
INSERT INTO _viejo SELECT 'es_viejo', to_jsonb(to_regclass('vecino.puentes') IS NULL);
INSERT INTO _viejo SELECT 'rfid', vecino.rfid_reconcile_plan((SELECT token FROM vecino.bot_config LIMIT 1));
INSERT INTO _viejo SELECT 'face', vecino.face_sync_plan((SELECT token FROM vecino.bot_config LIMIT 1));
INSERT INTO _viejo SELECT 'pull', vecino.caseta_pull((SELECT token FROM vecino.bot_config LIMIT 1));

-- @@INYECTAR@@

DO $$
DECLARE
  v_aur uuid; v_cat uuid; v_haur uuid; v_hcat uuid;
  v_tag_aur uuid; v_tag_cat uuid;
  v_face_aur uuid; v_face_cat uuid; v_face_aur_rec uuid; v_face_cat_rec uuid;
  v_comite uuid; v_guardia uuid; v_veh uuid;
  v_leg text; v_tok text; v_viejo boolean;
  v_pa jsonb; v_pc jsonb; v_fa jsonb; v_fc jsonb; v_pull_a jsonb; v_pull_c jsonb;
  v_res jsonb; v_err text; v_cmd_aur uuid; v_cmd_cat uuid;
  v_n int; v_esp int; v_lost int; v_extra int; v_ajenas int;
  v_seen_cat timestamptz; v_ok boolean;
BEGIN
  IF EXISTS (SELECT 1 FROM _r WHERE n = 0) THEN RETURN; END IF;

  v_aur := (SELECT v::uuid FROM _f WHERE k = 'aur');
  v_cat := (SELECT v::uuid FROM _f WHERE k = 'cat');
  v_haur := (SELECT v::uuid FROM _f WHERE k = 'haur');
  v_hcat := (SELECT v::uuid FROM _f WHERE k = 'hcat');
  v_tag_aur := (SELECT v::uuid FROM _f WHERE k = 'tag_aur');
  v_tag_cat := (SELECT v::uuid FROM _f WHERE k = 'tag_cat');
  v_face_aur := (SELECT v::uuid FROM _f WHERE k = 'face_aur');
  v_face_cat := (SELECT v::uuid FROM _f WHERE k = 'face_cat');
  v_face_aur_rec := (SELECT v::uuid FROM _f WHERE k = 'face_aur_rec');
  v_face_cat_rec := (SELECT v::uuid FROM _f WHERE k = 'face_cat_rec');
  v_viejo := (SELECT v = to_jsonb(true) FROM _viejo WHERE k = 'es_viejo');

  SELECT id INTO v_comite FROM vecino.profiles WHERE email = 'comite.demo@vecinity.app';
  SELECT id INTO v_guardia FROM vecino.profiles WHERE email = 'guardia.demo@vecinity.app';
  SELECT token INTO v_leg FROM vecino.bot_config LIMIT 1;
  SELECT id INTO v_veh FROM vecino.vehicles WHERE colonia_id = v_cat ORDER BY placa LIMIT 1;
  IF v_comite IS NULL OR v_guardia IS NULL OR v_leg IS NULL OR v_veh IS NULL THEN
    INSERT INTO _r VALUES (0, 'fixture: cuentas demo, token y vehículo', false,
      format('comite=%s guardia=%s token=%s vehiculo=%s',
             v_comite IS NOT NULL, v_guardia IS NOT NULL, v_leg IS NOT NULL, v_veh IS NOT NULL));
    RETURN;
  END IF;

  -- Caseta de prueba de la villa demo (sólo existe en esta transacción).
  v_tok := vecino.puente_crear(v_aur, 'qa098')->>'token';
  INSERT INTO _r VALUES (1, 'puente_crear entrega un token de 64 hex',
    v_tok ~ '^[0-9a-f]{64}$', left(coalesce(v_tok,'(nulo)'), 8) || '…');

  -- ── Planes (se calculan antes de los casos que mutan estado)
  v_pa := vecino.rfid_reconcile_plan(v_tok);
  v_pc := vecino.rfid_reconcile_plan(v_leg);
  v_fa := vecino.face_sync_plan(v_tok);
  v_fc := vecino.face_sync_plan(v_leg);
  v_pull_a := vecino.caseta_pull(v_tok);
  v_pull_c := vecino.caseta_pull(v_leg);

  INSERT INTO _r VALUES (2, 'la caseta demo ve su propia tarjeta',
    EXISTS (SELECT 1 FROM jsonb_array_elements(v_pa) e WHERE e->>'codigo_tag' = 'QA098-AUR'),
    jsonb_array_length(v_pa)::text || ' acciones');

  INSERT INTO _r VALUES (3, 'en el plan de la caseta demo no hay tarjetas de otra villa',
    NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pa) e
                  JOIN vecino.rfid_tags t ON t.id = (e->>'tag_id')::uuid
                 WHERE t.colonia_id <> v_aur), '');

  INSERT INTO _r VALUES (4, 'la caseta de Catania sigue viendo lo suyo y NO lo de la demo',
    EXISTS (SELECT 1 FROM jsonb_array_elements(v_pc) e WHERE e->>'codigo_tag' = 'QA098-CAT')
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pc) e WHERE e->>'codigo_tag' = 'QA098-AUR'),
    jsonb_array_length(v_pc)::text || ' acciones');

  INSERT INTO _r VALUES (5, 'rostros: cada terminal sólo los de su villa',
    EXISTS (SELECT 1 FROM jsonb_array_elements(v_fa) e WHERE (e->>'id')::uuid = v_face_aur)
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_fa) e WHERE (e->>'id')::uuid = v_face_cat)
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(v_fc) e WHERE (e->>'id')::uuid = v_face_cat)
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_fc) e WHERE (e->>'id')::uuid = v_face_aur),
    format('demo %s, catania %s', jsonb_array_length(v_fa), jsonb_array_length(v_fc)));

  -- ── Oráculo del filtro (sólo tiene sentido en seco: compara vieja vs nueva)
  IF v_viejo THEN
    SELECT count(*) INTO v_lost FROM (
      SELECT e->>'tag_id' t, e->>'action' a
        FROM jsonb_array_elements((SELECT v FROM _viejo WHERE k='rfid')) e
        JOIN vecino.rfid_tags t2 ON t2.id = (e->>'tag_id')::uuid
       WHERE t2.colonia_id = v_cat
      EXCEPT SELECT e->>'tag_id', e->>'action' FROM jsonb_array_elements(v_pc) e) x;
    SELECT count(*) INTO v_extra FROM (
      SELECT e->>'tag_id' t, e->>'action' a FROM jsonb_array_elements(v_pc) e
      EXCEPT SELECT e->>'tag_id', e->>'action'
        FROM jsonb_array_elements((SELECT v FROM _viejo WHERE k='rfid')) e) x;
    SELECT count(*) INTO v_ajenas FROM jsonb_array_elements((SELECT v FROM _viejo WHERE k='rfid')) e
      JOIN vecino.rfid_tags t3 ON t3.id = (e->>'tag_id')::uuid WHERE t3.colonia_id <> v_cat;
    INSERT INTO _r VALUES (6, 'oráculo: el plan de Catania es el de antes, filtrado a Catania',
      v_lost = 0 AND v_extra = 0,
      format('faltan %s, sobran %s (antes traía %s de otras villas)', v_lost, v_extra, v_ajenas));

    SELECT count(*) INTO v_lost FROM (
      SELECT e->>'id' i FROM jsonb_array_elements((SELECT v FROM _viejo WHERE k='pull')->'houses') e
        JOIN vecino.houses h ON h.id = (e->>'id')::uuid WHERE h.colonia_id = v_cat
      EXCEPT SELECT e->>'id' FROM jsonb_array_elements(v_pull_c->'houses') e) x;
    SELECT count(*) INTO v_extra FROM (
      SELECT e->>'id' i FROM jsonb_array_elements(v_pull_c->'houses') e
      EXCEPT SELECT e->>'id' FROM jsonb_array_elements((SELECT v FROM _viejo WHERE k='pull')->'houses') e) x;
    SELECT count(*) INTO v_ajenas FROM jsonb_array_elements((SELECT v FROM _viejo WHERE k='pull')->'houses') e
      JOIN vecino.houses h ON h.id = (e->>'id')::uuid WHERE h.colonia_id <> v_cat;
    INSERT INTO _r VALUES (7, 'oráculo: la copia local de Catania trae sus mismas casas',
      v_lost = 0 AND v_extra = 0,
      format('faltan %s, sobran %s (antes bajaba %s casas de otras villas)', v_lost, v_extra, v_ajenas));
  END IF;

  -- ── La copia local: cada sección, sólo la villa de la caseta
  v_ok := NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pull_a->'houses') e
                        JOIN vecino.houses t ON t.id=(e->>'id')::uuid WHERE t.colonia_id <> v_aur)
      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pull_a->'profiles') e
                        JOIN vecino.profiles t ON t.id=(e->>'id')::uuid WHERE t.colonia_id <> v_aur)
      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pull_a->'vehicles') e
                        JOIN vecino.vehicles t ON t.id=(e->>'id')::uuid WHERE t.colonia_id <> v_aur)
      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pull_a->'rfid_tags') e
                        JOIN vecino.rfid_tags t ON t.id=(e->>'id')::uuid WHERE t.colonia_id <> v_aur)
      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pull_a->'common_areas') e
                        JOIN vecino.common_areas t ON t.id=(e->>'id')::uuid WHERE t.colonia_id <> v_aur)
      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pull_a->'reservations') e
                        JOIN vecino.reservations t ON t.id=(e->>'id')::uuid WHERE t.colonia_id <> v_aur)
      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pull_a->'visitors') e
                        JOIN vecino.visitors t ON t.id=(e->>'id')::uuid WHERE t.colonia_id <> v_aur);
  INSERT INTO _r VALUES (8, 'la copia local de la caseta demo no trae nada de otra villa', v_ok,
    format('%s casas, %s perfiles, %s vehículos',
           jsonb_array_length(v_pull_a->'houses'), jsonb_array_length(v_pull_a->'profiles'),
           jsonb_array_length(v_pull_a->'vehicles')));

  INSERT INTO _r VALUES (9, 'la copia local trae UNA villa: la suya',
    jsonb_array_length(v_pull_a->'colonias') = 1
    AND (v_pull_a->'colonias'->0->>'id')::uuid = v_aur, v_pull_a->'colonias'->0->>'nombre');

  INSERT INTO _r VALUES (10, 'la copia local de Catania no trae casas de la demo',
    NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_pull_c->'houses') e
                  JOIN vecino.houses t ON t.id=(e->>'id')::uuid WHERE t.colonia_id = v_aur),
    jsonb_array_length(v_pull_c->'houses')::text || ' casas');

  -- ── Marcar: una caseta no toca las tarjetas ni los rostros de otra villa
  INSERT INTO _r VALUES (11, 'Catania no puede dar de alta la tarjeta de la demo',
    (vecino.rfid_mark(v_leg, v_tag_aur, 'enroll', 'alta')->>'updated')::int = 0
    AND (SELECT enrolled_at IS NULL FROM vecino.rfid_tags WHERE id = v_tag_aur), '');
  INSERT INTO _r VALUES (12, 'su propia caseta sí puede (el candado no estorba)',
    (vecino.rfid_mark(v_tok, v_tag_aur, 'enroll', 'alta')->>'updated')::int = 1, '');
  INSERT INTO _r VALUES (13, 'Catania no puede enrolar el rostro de la demo',
    (vecino.face_mark(v_leg, v_face_aur, 'enroll')->>'updated')::int = 0
    AND (SELECT status FROM vecino.face_enrollments WHERE id = v_face_aur) = 'aprobada', '');
  INSERT INTO _r VALUES (14, 'su propia caseta sí enrola su rostro',
    (vecino.face_mark(v_tok, v_face_aur, 'enroll')->>'updated')::int = 1, '');

  -- ── La puerta: lo más grave del cruce
  INSERT INTO vecino.camera_state (camera, colonia_id, watch_until)
  VALUES ('qa098-puerta', v_aur, now() + interval '1 minute');
  INSERT INTO vecino.door_commands (door, requested_by)
  VALUES ('qa098-puerta', v_comite) RETURNING id INTO v_cmd_aur;
  INSERT INTO vecino.door_commands (door, requested_by)
  VALUES ('peatonal', v_comite) RETURNING id INTO v_cmd_cat;

  v_res := vecino.bridge_fast_poll(v_tok);
  INSERT INTO _r VALUES (15, 'la caseta demo toma su apertura y NO la de Catania',
    EXISTS (SELECT 1 FROM jsonb_array_elements(v_res->'commands') e WHERE (e->>'id')::uuid = v_cmd_aur)
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_res->'commands') e WHERE (e->>'id')::uuid = v_cmd_cat),
    v_res->>'commands');
  INSERT INTO _r VALUES (16, 'la vigilancia de cámara también es por villa',
    (v_res->>'watch')::boolean, v_res->>'watch');

  v_res := vecino.bridge_fast_poll(v_leg);
  INSERT INTO _r VALUES (17, 'la caseta de Catania sí toma la suya',
    EXISTS (SELECT 1 FROM jsonb_array_elements(v_res->'commands') e WHERE (e->>'id')::uuid = v_cmd_cat), '');

  PERFORM vecino.door_mark(v_tok, v_cmd_cat, true);
  INSERT INTO _r VALUES (18, 'la caseta demo no puede marcar la apertura de Catania',
    (SELECT result IS NULL FROM vecino.door_commands WHERE id = v_cmd_cat), '');
  PERFORM vecino.door_mark(v_leg, v_cmd_cat, true);
  INSERT INTO _r VALUES (19, 'la de Catania sí marca la suya',
    (SELECT result FROM vecino.door_commands WHERE id = v_cmd_cat) = 'ok', '');

  UPDATE vecino.camera_state SET watch_until = now() + interval '1 minute', frame_b64 = 'antes'
   WHERE camera = 'peatonal';
  PERFORM vecino.camera_push(v_tok, 'QQ==', 'peatonal');
  INSERT INTO _r VALUES (20, 'la caseta demo no puede publicar imagen en la cámara de Catania',
    (SELECT frame_b64 FROM vecino.camera_state WHERE camera = 'peatonal') = 'antes', '');
  PERFORM vecino.camera_push(v_tok, 'QQ==', 'qa098-puerta');
  INSERT INTO _r VALUES (21, 'sí publica en la suya',
    (SELECT frame_b64 FROM vecino.camera_state WHERE camera = 'qa098-puerta') = 'QQ==', '');

  -- ── Modo sin internet: lo capturado se guarda en la villa de la CASETA
  v_res := vecino.caseta_replay(v_tok, gen_random_uuid(), 'visita',
    jsonb_build_object('house_id', v_hcat::text, 'nombre', 'QA098 cruzada',
                       'entrada_at', now()::text));
  INSERT INTO _r VALUES (22, 'la caseta demo no puede registrar una visita en una casa de Catania',
    v_res->>'status' = 'conflict', v_res::text);
  v_res := vecino.caseta_replay(v_tok, gen_random_uuid(), 'visita',
    jsonb_build_object('house_id', v_haur::text, 'nombre', 'QA098 propia',
                       'entrada_at', now()::text));
  INSERT INTO _r VALUES (23, 'y sí en una casa suya', v_res->>'status' = 'ok', v_res::text);

  v_cmd_aur := gen_random_uuid();
  v_res := vecino.caseta_replay(v_tok, v_cmd_aur, 'incidente',
    jsonb_build_object('descripcion', 'QA098', 'colonia_id', v_cat::text));
  INSERT INTO _r VALUES (24, 'un incidente sin casa se guarda en la villa de la caseta, no en la del payload',
    v_res->>'status' = 'ok'
    AND (SELECT colonia_id FROM vecino.incident_reports WHERE id = v_cmd_aur) = v_aur, v_res::text);

  -- ── Avisos y latido
  UPDATE vecino.profiles SET telegram_chat_id = NULL WHERE telegram_chat_id = '999980001';
  UPDATE vecino.profiles SET telegram_chat_id = '999980001' WHERE id = v_comite;
  SELECT count(*) INTO v_esp FROM vecino.profiles
   WHERE role::text = 'comite' AND colonia_id = v_aur AND telegram_chat_id IS NOT NULL;
  INSERT INTO _r VALUES (25, 'los avisos de la caseta van al comité de SU villa',
    (vecino.rfid_notify(v_tok, 'QA098')->>'sent')::int = v_esp AND v_esp > 0,
    format('%s de %s esperados', vecino.rfid_notify(v_tok, 'QA098')->>'sent', v_esp));

  SELECT last_seen_at INTO v_seen_cat FROM vecino.puentes WHERE acepta_token_legado;
  PERFORM vecino.rfid_heartbeat(v_tok);
  INSERT INTO _r VALUES (26, 'el latido es por caseta',
    (SELECT last_seen_at IS NOT NULL FROM vecino.puentes WHERE colonia_id = v_aur AND nombre = 'qa098')
    AND (SELECT last_seen_at FROM vecino.puentes WHERE acepta_token_legado) IS NOT DISTINCT FROM v_seen_cat, '');

  -- ── El lado del comité (actuando como el comité de la villa DEMO)
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_comite::text, 'role', 'authenticated')::text, true);

  v_res := vecino.rfid_panel_data();
  INSERT INTO _r VALUES (27, 'el panel RFID del comité demo sólo trae sus casas y su villa',
    NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_res->'casas') e
                  JOIN vecino.houses h ON h.id = (e->>'id')::uuid WHERE h.colonia_id <> v_aur)
    AND jsonb_array_length(v_res->'colonias') = 1
    AND (v_res->'colonias'->0->>'id')::uuid = v_aur,
    format('%s casas, %s villas', jsonb_array_length(v_res->'casas'), jsonb_array_length(v_res->'colonias')));

  v_res := vecino.face_panel_data();
  INSERT INTO _r VALUES (28, 'el panel de rostros del comité demo no enseña los de Catania',
    NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_res->'pendientes') e
                 WHERE (e->>'id')::uuid = v_face_cat_rec)
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(v_res->'pendientes') e
                 WHERE (e->>'id')::uuid = v_face_aur_rec), '');

  BEGIN PERFORM vecino.face_photo(v_face_cat); v_err := '(no falló)';
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (29, 'el comité demo no puede ver la foto de un rostro de Catania',
    v_err ILIKE '%no es de tu casa%', v_err);

  BEGIN PERFORM vecino.face_review(v_face_cat_rec, true); v_err := '(no falló)';
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (30, 'el comité demo no puede aprobar un rostro para la puerta de Catania',
    v_err ILIKE '%no encontrado%'
    AND (SELECT status FROM vecino.face_enrollments WHERE id = v_face_cat_rec) = 'recibida', v_err);

  BEGIN PERFORM vecino.face_retire(v_face_cat); v_err := '(no falló)';
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (31, 'ni retirar un rostro de Catania',
    v_err ILIKE '%no es de tu casa%', v_err);

  BEGIN PERFORM vecino.rfid_set_override(v_hcat, 'forzar_suspendido', 'QA098'); v_err := '(no falló)';
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (32, 'ni suspenderle las tarjetas a una casa de Catania',
    v_err ILIKE '%Casa no encontrada%'
    AND (SELECT rfid_override FROM vecino.houses WHERE id = v_hcat) = 'auto', v_err);

  BEGIN PERFORM vecino.rfid_set_umbral(v_cat, 99999); v_err := '(no falló)';
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (33, 'ni cambiarle el umbral de mora a Catania',
    v_err ILIKE '%Colonia no encontrada%', v_err);

  BEGIN PERFORM vecino.baja_vehiculo_comite(v_veh); v_err := '(no falló)';
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (34, 'ni dar de baja un vehículo de Catania',
    v_err ILIKE '%no existe%'
    AND EXISTS (SELECT 1 FROM vecino.vehicles WHERE id = v_veh), v_err);

  -- Control positivo: con lo suyo, el comité sí puede (si no, el candado estorba).
  BEGIN
    v_res := vecino.face_review(v_face_aur_rec, true);
    v_err := coalesce(v_res->>'status', '(sin status)');
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (35, 'el comité demo SÍ aprueba un rostro de su villa', v_err = 'aprobada', v_err);

  BEGIN
    v_res := vecino.rfid_set_override(v_haur, 'forzar_activo', 'QA098');
    v_err := coalesce(v_res->>'ok', '(sin ok)');
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (36, 'y SÍ exenta una casa suya', v_err = 'true', v_err);

  -- El hueco por NULL: un perfil SIN casa (el guardia) no es comité y no debe
  -- alcanzar ningún rostro. Con el guard viejo (NOT IN con NULL) pasaba.
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_guardia::text, 'role', 'authenticated')::text, true);
  BEGIN PERFORM vecino.face_photo(v_face_aur); v_err := '(no falló)';
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (37, 'un perfil sin casa no puede ver fotos de rostros (hueco por NULL)',
    v_err ILIKE '%no es de tu casa%', v_err);
  PERFORM set_config('request.jwt.claims', '', true);

  -- ── Permisos: las funciones de administración de casetas no son públicas
  INSERT INTO _r VALUES (38, 'anon y authenticated no pueden crear ni rotar casetas',
    NOT has_function_privilege('anon', 'vecino.puente_crear(uuid,text)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'vecino.puente_crear(uuid,text)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'vecino.puente_rotar(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'vecino._puente(text)', 'EXECUTE'), '');

  -- ── Token que no existe
  BEGIN PERFORM vecino.rfid_reconcile_plan('no-soy-un-token'); v_err := '(no falló)';
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (39, 'un token desconocido sigue diciendo «token invalido»',
    v_err = 'token invalido', v_err);

  -- ── Apagar la transición es UN UPDATE (paso 3 del plan)
  UPDATE vecino.puentes SET acepta_token_legado = false WHERE acepta_token_legado;
  BEGIN PERFORM vecino.rfid_reconcile_plan(v_leg); v_err := '(no falló)';
  EXCEPTION WHEN OTHERS THEN v_err := SQLERRM; END;
  INSERT INTO _r VALUES (40, 'al apagar el legado, el token de Caty deja de abrir hardware',
    v_err = 'token invalido', v_err);
END $$;

SELECT n,
       CASE WHEN ok THEN '  OK  ' ELSE '*FALLA' END AS r,
       caso,
       CASE WHEN ok THEN '' ELSE detalle END AS detalle
  FROM _r ORDER BY n;

ROLLBACK;
