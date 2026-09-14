-- m4: marcar una tarjeta ya no exige que sea de la villa de la caseta.
-- Debe poner en ROJO el caso 11.
CREATE OR REPLACE FUNCTION vecino.rfid_mark(p_token text, p_tag_id uuid, p_action text, p_motivo text DEFAULT 'mora'::text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_rows int; b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  IF p_action = 'suspend' THEN
    IF p_motivo NOT IN ('mora','manual') THEN
      RAISE EXCEPTION 'motivo invalido: %', p_motivo;
    END IF;
    UPDATE vecino.rfid_tags
       SET status = 'suspendido', motivo = p_motivo,
           suspended_at = now(), reactivated_at = NULL
     WHERE id = p_tag_id AND status = 'activo';
  ELSIF p_action = 'reactivate' THEN
    UPDATE vecino.rfid_tags
       SET status = 'activo', motivo = NULL, reactivated_at = now()
     WHERE id = p_tag_id AND status = 'suspendido' AND motivo IN ('mora','manual');
  ELSIF p_action = 'enroll' THEN
    UPDATE vecino.rfid_tags SET enrolled_at = now()
     WHERE id = p_tag_id AND enrolled_at IS NULL;
  ELSIF p_action = 'revoke' THEN
    UPDATE vecino.rfid_tags SET enrolled_at = NULL, revoked_at = now()
     WHERE id = p_tag_id AND status = 'baja';
  ELSE
    RAISE EXCEPTION 'accion invalida: %', p_action;
  END IF;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN jsonb_build_object('updated', v_rows);
END $function$;
