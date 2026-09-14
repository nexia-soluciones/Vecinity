-- 097_recibo_y_escalacion_por_colonia.sql
--
-- Dos cosas estaban fijas para UNA villa y ya no pueden estarlo:
--
-- 1) Los datos del recibo (razón social, teléfono, banco, cuenta y CLABE) vivían
--    en src/lib/recibo-pdf.ts: una villa nueva habría entregado recibos con el
--    nombre y la CUENTA BANCARIA de Villa Catania. Pasan a columnas de `colonias`.
--
-- 2) La casa de escalamiento de Caty era bot_config.casa_escalacion (una fila
--    para todas las villas) y se buscaba por NÚMERO dentro de la villa del
--    vecino: en otra villa, quien viviera en la casa con ese número recibía las
--    escalaciones de sus vecinos. Pasa a colonias.casa_escalacion; NULL = sólo
--    el comité.
--
-- Esta migración es sólo estructura. Los datos de Villa Catania van en
-- scripts/datos_097_catania.sql, para que la migración se pueda aplicar a una
-- copia sin arrastrar datos reales.

ALTER TABLE vecino.colonias
  ADD COLUMN IF NOT EXISTS razon_social    text,
  ADD COLUMN IF NOT EXISTS recibo_telefono text,
  ADD COLUMN IF NOT EXISTS recibo_banco    text,
  ADD COLUMN IF NOT EXISTS recibo_cuenta   text,
  ADD COLUMN IF NOT EXISTS recibo_clabe    text,
  ADD COLUMN IF NOT EXISTS casa_escalacion text;

COMMENT ON COLUMN vecino.colonias.razon_social IS
  'Encabezado del recibo. NULL = se imprime el nombre de la villa.';
COMMENT ON COLUMN vecino.colonias.recibo_banco IS
  'Etiqueta de la cuenta en el recibo (p. ej. Bancomer). Sin recibo_cuenta no se imprime la línea.';
COMMENT ON COLUMN vecino.colonias.casa_escalacion IS
  'Número de casa que recibe las escalaciones de Caty además del comité. NULL = sólo el comité.';
COMMENT ON COLUMN vecino.bot_config.casa_escalacion IS
  'OBSOLETA desde la migr. 097: bot_escalar lee colonias.casa_escalacion. Nada la lee.';

CREATE OR REPLACE FUNCTION vecino.bot_escalar(p_token text, p_chat text, p_tema text, p_texto text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'vecino', 'auth'
AS $function$
DECLARE p vecino.profiles%ROWTYPE; v_casa text; v_chats jsonb; v_msg text;
BEGIN
  p := vecino._bot_perfil(p_token, p_chat);
  SELECT numero INTO v_casa FROM vecino.houses WHERE id = p.house_id;
  v_msg := '🙋 ' || coalesce(p.nombre,'Vecino') ||
           coalesce(' (casa '||v_casa||')', ' (sin casa: propietario)') ||
           ' necesita ayuda con ' || coalesce(p_tema,'un tema') || ':' || E'\n' ||
           coalesce(p_texto,'');
  INSERT INTO vecino.notifications (colonia_id, house_id, tipo, mensaje, canal, estado_envio, enviado_at)
  VALUES (p.colonia_id, p.house_id, 'escalacion', v_msg, 'telegram', 'enviado', now());

  -- Destinatarios: comité/admin de la villa con Telegram + residentes de la casa
  -- de escalamiento DE ESA VILLA (colonias.casa_escalacion; NULL = nadie más).
  SELECT coalesce(jsonb_agg(DISTINCT x.chat), '[]'::jsonb) INTO v_chats
  FROM (
    SELECT pr.telegram_chat_id AS chat FROM vecino.profiles pr
     WHERE pr.colonia_id = p.colonia_id AND pr.role IN ('admin','comite')
       AND pr.telegram_chat_id IS NOT NULL AND pr.telegram_chat_id <> p_chat
    UNION
    SELECT pr.telegram_chat_id FROM vecino.profiles pr
      JOIN vecino.houses h    ON h.id = pr.house_id
      JOIN vecino.colonias c  ON c.id = p.colonia_id
                             AND h.colonia_id = c.id
                             AND h.numero = c.casa_escalacion
     WHERE pr.colonia_id = p.colonia_id
       AND pr.telegram_chat_id IS NOT NULL AND pr.telegram_chat_id <> p_chat
  ) x;
  RETURN jsonb_build_object('ok', true, 'mensaje', v_msg, 'chats', v_chats);
END $function$;

NOTIFY pgrst, 'reload schema';
