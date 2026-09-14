-- m6: el panel RFID del comité vuelve a enseñar todas las villas.
-- Debe poner en ROJO el caso 27.
CREATE OR REPLACE FUNCTION vecino.rfid_panel_data()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'public'
AS $function$
BEGIN
  IF NOT vecino.is_admin() THEN
    RAISE EXCEPTION 'Solo el comité puede ver este panel.';
  END IF;
  RETURN jsonb_build_object(
    'orin_last_seen_at', (SELECT max(last_seen_at) FROM vecino.puentes),
    'colonias', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
               'id', c.id, 'nombre', c.nombre, 'umbral', c.umbral_suspension_rfid)
               ORDER BY c.nombre), '[]'::jsonb)
      FROM vecino.colonias c
    ),
    'casas', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x) ORDER BY x.numero), '[]'::jsonb) FROM (
        SELECT h.id, h.numero, h.street, h.saldo,
               h.rfid_override, h.rfid_override_motivo, h.rfid_override_at,
               false AS en_mora, '[]'::jsonb AS tags
        FROM vecino.houses h
        WHERE h.rfid_override <> 'auto'
           OR EXISTS (SELECT 1 FROM vecino.rfid_tags t WHERE t.house_id = h.id)
      ) x
    ),
    'log', '[]'::jsonb
  );
END $function$;
