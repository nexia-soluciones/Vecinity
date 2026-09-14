-- m3: la copia local de la caseta vuelve a bajar las casas de todas las villas.
-- Debe poner en ROJO los casos 8, 9 y 10 (y el oráculo 7 en seco).
CREATE OR REPLACE FUNCTION vecino.caseta_pull(p_token text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'public'
AS $function$
DECLARE b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  RETURN jsonb_build_object(
    'pulled_at', now(),
    'colonias', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, nombre, umbral_reserva, umbral_suspension_rfid, cuota_mensual
        FROM vecino.colonias) x),
    'houses', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, colonia_id, numero, street, propietario, tel_1, tel_2,
               saldo, estatus, tipo_residente, esta_rentada, nombre_arrendatario,
               rfid_override
        FROM vecino.houses) x),
    'profiles', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, house_id, nombre, telefono, role
        FROM vecino.profiles
        WHERE is_active AND approval_status = 'aprobado') x),
    'vehicles', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, house_id, placa, color, estado FROM vecino.vehicles) x),
    'rfid_tags', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, house_id, codigo_tag, tipo, status, motivo FROM vecino.rfid_tags) x),
    'common_areas', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, colonia_id, nombre, activa, reservable, exclusiva,
               cantidad_espacios, requiere_aforo, capacidad_personas,
               max_personas_casa, hora_apertura, hora_cierre,
               duracion_min_horas, duracion_max_horas, costo,
               aprobacion_automatica
        FROM vecino.common_areas) x),
    'reservations', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, area_id, house_id, fecha_hora_inicio, fecha_hora_fin,
               estado, cantidad_personas
        FROM vecino.reservations
        WHERE fecha_hora_fin >= now() - interval '1 day'
          AND fecha_hora_inicio <= now() + interval '60 days'
          AND estado NOT IN ('rechazada','cancelada')) x),
    'visitors', (
      SELECT COALESCE(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (
        SELECT id, house_id, nombre, plate_detected, fecha_programada,
               estado, fecha_hora_entrada
        FROM vecino.visitors
        WHERE estado = 'adentro'
           OR fecha_programada >= now() - interval '1 day') x)
  );
END $function$;
