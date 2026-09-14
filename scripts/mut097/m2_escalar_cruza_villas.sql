-- m2: la casa de escalamiento se empata por NÚMERO sin exigir que el residente
-- sea de la villa del que escala. Debe poner en ROJO el caso 4.
CREATE OR REPLACE FUNCTION vecino.bot_escalar(p_token text, p_chat text, p_tema text, p_texto text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'auth'
AS $function$
DECLARE p vecino.profiles%ROWTYPE; v_chats jsonb;
BEGIN
  p := vecino._bot_perfil(p_token, p_chat);
  SELECT coalesce(jsonb_agg(DISTINCT x.chat), '[]'::jsonb) INTO v_chats
  FROM (
    SELECT pr.telegram_chat_id AS chat FROM vecino.profiles pr
     WHERE pr.colonia_id = p.colonia_id AND pr.role IN ('admin','comite')
       AND pr.telegram_chat_id IS NOT NULL AND pr.telegram_chat_id <> p_chat
    UNION
    SELECT pr.telegram_chat_id FROM vecino.profiles pr
      JOIN vecino.houses h   ON h.id = pr.house_id
      JOIN vecino.colonias c ON c.id = p.colonia_id AND h.numero = c.casa_escalacion
     WHERE pr.telegram_chat_id IS NOT NULL AND pr.telegram_chat_id <> p_chat
  ) x;
  RETURN jsonb_build_object('ok', true, 'chats', v_chats);
END $function$;
