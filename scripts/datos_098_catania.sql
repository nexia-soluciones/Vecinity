-- datos_098_catania.sql — la caseta de Villa Catania como puente (migr. 098).
-- Nace aceptando el token viejo de bot_config, así la Orin sigue funcionando
-- sin tocarla. El latido arranca con el último que registró rfid_service para
-- que el panel del comité no se ponga en rojo mientras llega el siguiente
-- (cada 10 min). Idempotente.
INSERT INTO vecino.puentes (colonia_id, nombre, acepta_token_legado, last_seen_at)
SELECT c.id, 'caseta', true, (SELECT orin_last_seen_at FROM vecino.rfid_service WHERE id = 1)
  FROM vecino.colonias c
 WHERE c.slug = 'villa-catania-1'
ON CONFLICT (colonia_id, nombre) DO NOTHING;
