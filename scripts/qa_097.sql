-- qa_097.sql — arnés de 097: la casa de escalamiento de Caty es POR VILLA.
--
-- Corre contra PRODUCCIÓN dentro de BEGIN … ROLLBACK: funciones y tablas reales,
-- y no queda una sola fila. Los chats 99997000x no existen en el padrón.
-- bot_escalar sólo DEVUELVE los chats (quien manda el mensaje es n8n): aquí no
-- sale ningún Telegram. Los casos 1 y 3 son los que distinguen la regla nueva
-- de la vieja; el 4 cuida que el mismo número de casa en otra villa no reciba nada.
BEGIN;

CREATE TEMP TABLE _r(n int, caso text, ok boolean, detalle text) ON COMMIT DROP;

DO $$
DECLARE
  v_aur      uuid;
  v_cat      uuid;
  v_comite   uuid;
  v_vecino   uuid;
  v_num      text;   -- casa de la vecina demo en Villa Aurora
  v_tok      text;
  v_casa_cat text;   -- la casa de escalamiento según la regla VIEJA (bot_config)
  v_llama    uuid;
  v_llama_ch text;
  v_res      jsonb;
  v_got      text[];
  v_esp      text[];
  c_comite   text := '999970001';
  c_vecino   text := '999970002';
BEGIN
  SELECT id INTO v_aur FROM vecino.colonias WHERE slug = 'villa-aurora-demo';
  SELECT id INTO v_cat FROM vecino.colonias WHERE slug = 'villa-catania-1';
  SELECT id INTO v_comite FROM vecino.profiles
   WHERE email = 'comite.demo@vecinity.app' AND approval_status = 'aprobado' AND is_active;
  SELECT id INTO v_vecino FROM vecino.profiles
   WHERE email = 'vecino.demo@vecinity.app' AND approval_status = 'aprobado' AND is_active;
  SELECT h.numero INTO v_num FROM vecino.profiles p JOIN vecino.houses h ON h.id = p.house_id
   WHERE p.id = v_vecino;
  SELECT token, casa_escalacion INTO v_tok, v_casa_cat FROM vecino.bot_config LIMIT 1;

  -- Guard de fixture: si algo falta, las aserciones de abajo saldrían verdes
  -- sin haber probado nada. Se para en rojo.
  IF v_aur IS NULL OR v_cat IS NULL OR v_comite IS NULL OR v_vecino IS NULL
     OR v_num IS NULL OR v_tok IS NULL OR v_casa_cat IS NULL THEN
    INSERT INTO _r VALUES (0, 'fixture completo', false,
      format('aurora=%s catania=%s comite=%s vecino=%s casa=%s token=%s casa_cat=%s',
             v_aur IS NOT NULL, v_cat IS NOT NULL, v_comite IS NOT NULL,
             v_vecino IS NOT NULL, v_num, v_tok IS NOT NULL, v_casa_cat));
    RETURN;
  END IF;

  UPDATE vecino.profiles SET telegram_chat_id = NULL WHERE telegram_chat_id IN (c_comite, c_vecino);
  UPDATE vecino.profiles SET telegram_chat_id = c_comite WHERE id = v_comite;
  UPDATE vecino.profiles SET telegram_chat_id = c_vecino WHERE id = v_vecino;

  -- 1. La villa nombra su casa de escalamiento → esa casa recibe.
  UPDATE vecino.colonias SET casa_escalacion = v_num WHERE id = v_aur;
  v_res := vecino.bot_escalar(v_tok, c_comite, 'qa 097', 'caso 1');
  INSERT INTO _r VALUES (1, 'la casa de escalamiento de la villa recibe la escalación',
    coalesce(v_res->'chats' ? c_vecino, false), v_res->>'chats');

  -- 2. Sin casa de escalamiento → sólo el comité.
  UPDATE vecino.colonias SET casa_escalacion = NULL WHERE id = v_aur;
  v_res := vecino.bot_escalar(v_tok, c_comite, 'qa 097', 'caso 2');
  INSERT INTO _r VALUES (2, 'sin casa de escalamiento no va a ninguna casa',
    coalesce((v_res->>'ok')::boolean, false) AND NOT coalesce(v_res->'chats' ? c_vecino, false),
    v_res->>'chats');

  -- 3. La columna vieja ya no decide: bot_config apunta a la casa de la vecina
  --    y la villa no tiene casa de escalamiento → la vecina NO recibe.
  UPDATE vecino.bot_config SET casa_escalacion = v_num WHERE casa_escalacion IS NOT NULL;
  v_res := vecino.bot_escalar(v_tok, c_comite, 'qa 097', 'caso 3');
  INSERT INTO _r VALUES (3, 'bot_config.casa_escalacion ya no decide nada',
    NOT coalesce(v_res->'chats' ? c_vecino, false), v_res->>'chats');

  -- 4. El mismo número de casa en OTRA villa no recibe nada.
  UPDATE vecino.colonias SET casa_escalacion = v_casa_cat WHERE id = v_aur;
  v_res := vecino.bot_escalar(v_tok, c_comite, 'qa 097', 'caso 4');
  INSERT INTO _r VALUES (4, 'el mismo número de casa en otra villa no recibe nada',
    NOT EXISTS (SELECT 1 FROM vecino.profiles p
                 WHERE p.colonia_id <> v_aur
                   AND p.telegram_chat_id IN (SELECT jsonb_array_elements_text(v_res->'chats'))),
    jsonb_array_length(v_res->'chats')::text || ' chats');

  -- 5. Catania recibe EXACTAMENTE lo mismo que con la regla vieja (el oráculo
  --    es la consulta vieja con la casa que tenía bot_config).
  SELECT p.id, p.telegram_chat_id INTO v_llama, v_llama_ch FROM vecino.profiles p
   WHERE p.colonia_id = v_cat AND p.telegram_chat_id IS NOT NULL
     AND p.approval_status = 'aprobado' AND p.is_active
   ORDER BY p.id LIMIT 1;
  IF v_llama IS NULL THEN
    INSERT INTO _r VALUES (5, 'Catania: hay un perfil con Telegram para probar', false, 'ninguno');
  ELSE
    v_res := vecino.bot_escalar(v_tok, v_llama_ch, 'qa 097', 'caso 5');
    SELECT coalesce(array_agg(x ORDER BY x), '{}') INTO v_got
      FROM jsonb_array_elements_text(v_res->'chats') x;
    SELECT coalesce(array_agg(DISTINCT s.chat ORDER BY s.chat), '{}') INTO v_esp FROM (
      SELECT pr.telegram_chat_id AS chat FROM vecino.profiles pr
       WHERE pr.colonia_id = v_cat AND pr.role IN ('admin','comite')
         AND pr.telegram_chat_id IS NOT NULL AND pr.telegram_chat_id <> v_llama_ch
      UNION
      SELECT pr.telegram_chat_id FROM vecino.profiles pr
        JOIN vecino.houses h ON h.id = pr.house_id
       WHERE pr.colonia_id = v_cat AND h.numero = v_casa_cat
         AND pr.telegram_chat_id IS NOT NULL AND pr.telegram_chat_id <> v_llama_ch
    ) s;
    -- Sin esperados la igualdad sería trivial: se exige al menos uno.
    INSERT INTO _r VALUES (5, 'Catania recibe exactamente lo mismo que con la regla vieja',
      v_got = v_esp AND cardinality(v_esp) > 0,
      format('%s chats vs %s esperados', cardinality(v_got), cardinality(v_esp)));
  END IF;

  -- 6. Catania tiene los datos del recibo (sin ellos imprimiría sólo el nombre).
  INSERT INTO _r VALUES (6, 'Catania tiene razón social, cuenta y CLABE para el recibo',
    coalesce((SELECT razon_social IS NOT NULL AND recibo_cuenta IS NOT NULL AND recibo_clabe IS NOT NULL
                FROM vecino.colonias WHERE id = v_cat), false), '');
END $$;

SELECT n,
       CASE WHEN ok THEN '  OK  ' ELSE '*FALLA' END AS r,
       caso,
       CASE WHEN ok THEN '' ELSE detalle END AS detalle
  FROM _r ORDER BY n;

ROLLBACK;
