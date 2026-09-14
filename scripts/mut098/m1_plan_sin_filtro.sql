-- m1: el plan de tarjetas ya conoce la villa del token, pero no filtra por ella.
-- Debe poner en ROJO los casos 3 y 4 (y el oráculo 6 en seco).
CREATE OR REPLACE FUNCTION vecino.rfid_reconcile_plan(p_token text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'vecino', 'public'
AS $function$
DECLARE v_plan jsonb; b vecino.puentes%ROWTYPE;
BEGIN
  b := vecino._puente(p_token);
  SELECT COALESCE(jsonb_agg(to_jsonb(x) - 'prio' ORDER BY x.prio), '[]'::jsonb)
    INTO v_plan FROM (
    SELECT 1 AS prio, t.id AS tag_id, t.codigo_tag, 'enroll' AS action, 'alta' AS motivo,
           h.numero AS casa, h.saldo, t.tipo::text AS tipo, NULL::text AS beneficiario
    FROM vecino.rfid_tags t
    JOIN vecino.houses h ON h.id = t.house_id
    JOIN vecino.colonias c ON c.id = h.colonia_id
    WHERE t.tipo IN ('vehiculo', 'visita')
      AND t.status = 'activo'
      AND t.enrolled_at IS NULL
      AND h.rfid_override <> 'forzar_suspendido'
      AND NOT (h.rfid_override = 'auto'
               AND h.saldo >= c.umbral_suspension_rfid
               AND NOT EXISTS (SELECT 1 FROM vecino.payment_plans pp
                               WHERE pp.house_id = h.id AND pp.activo))
  ) x;
  RETURN v_plan;
END $function$;
