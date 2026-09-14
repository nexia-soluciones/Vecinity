-- m5: vuelve el guard viejo de la foto del rostro, el del NOT IN.
-- Un perfil SIN casa mete un NULL en la lista, la comparación da NULL y el
-- guard no dispara. Debe poner en ROJO el caso 37 (y el 29).
CREATE OR REPLACE FUNCTION vecino.face_photo(p_id uuid)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'public'
AS $function$
DECLARE r record;
BEGIN
  SELECT house_id, photo_b64 INTO r FROM vecino.face_enrollments WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Registro no encontrado.'; END IF;
  IF NOT vecino.is_admin() AND r.house_id NOT IN (
      SELECT house_id FROM vecino.profiles WHERE id = auth.uid()
      UNION SELECT house_id FROM vecino.house_members WHERE profile_id = auth.uid()) THEN
    RAISE EXCEPTION 'Ese rostro no es de tu casa.';
  END IF;
  RETURN jsonb_build_object('ok', true, 'photo_b64', r.photo_b64);
END $function$;
