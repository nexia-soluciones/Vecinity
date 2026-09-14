-- m7: el token viejo se resuelve por la puerta física en vez de por la marca
-- de transición, así que apagarla no lo revoca. Debe poner en ROJO el caso 40.
CREATE OR REPLACE FUNCTION vecino._puente(p_token text)
 RETURNS vecino.puentes LANGUAGE plpgsql STABLE SECURITY DEFINER
 SET search_path TO 'vecino', 'extensions'
AS $function$
DECLARE b vecino.puentes%ROWTYPE;
BEGIN
  IF coalesce(p_token, '') <> '' THEN
    SELECT * INTO b FROM vecino.puentes
     WHERE activo AND token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex');
    IF FOUND THEN RETURN b; END IF;
    IF EXISTS (SELECT 1 FROM vecino.bot_config WHERE token = p_token) THEN
      SELECT p.* INTO b FROM vecino.puentes p
        JOIN vecino.camera_state cs ON cs.colonia_id = p.colonia_id
       WHERE p.activo AND cs.camera = 'peatonal' LIMIT 1;
      IF FOUND THEN RETURN b; END IF;
    END IF;
  END IF;
  RAISE EXCEPTION 'token invalido';
END $function$;
