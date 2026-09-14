-- m2: la cola de aperturas no filtra por los dispositivos de la caseta.
-- Debe poner en ROJO el caso 15 (una caseta abre la puerta de otra villa).
CREATE OR REPLACE FUNCTION vecino.bridge_fast_poll(p_token text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_cmds jsonb; v_watch boolean; b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  UPDATE vecino.door_commands SET result = 'expirado'
   WHERE result IS NULL AND expires_at <= now();
  WITH tomados AS (
    SELECT id FROM vecino.door_commands
     WHERE result IS NULL AND taken_at IS NULL AND expires_at > now()
     ORDER BY requested_at FOR UPDATE SKIP LOCKED
  ), upd AS (
    UPDATE vecino.door_commands d SET taken_at = now()
      FROM tomados t WHERE d.id = t.id
    RETURNING d.id, d.door, d.action
  )
  SELECT COALESCE(jsonb_agg(to_jsonb(upd)), '[]'::jsonb) INTO v_cmds FROM upd;
  SELECT EXISTS (SELECT 1 FROM vecino.camera_state
                 WHERE watch_until > now() AND colonia_id = b.colonia_id) INTO v_watch;
  RETURN jsonb_build_object('commands', v_cmds, 'watch', v_watch);
END $function$;
