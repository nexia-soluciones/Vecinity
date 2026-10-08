-- ============================================================
-- 099 — Una incidencia y todo lo que cuelga de ella son de la MISMA villa
--
-- Hallazgo (7-oct): 130 incidencias de Catania vivían con colonia_id de
-- «Servicios y Áreas Comunes» (residuo del import: su infractor era la cuenta
-- de servicio Alberca/Jardinería/Vigilancia, que es de esa colonia). La
-- categoría y la casa que reportó eran de Catania. La RLS filtra por
-- colonia_id = my_colonia_id(), así que el comité de Catania NO las veía:
-- 118 pendientes invisibles, sin error en ningún lado.
--
-- Los datos se corrigen aparte (scripts/datos_099_catania.sql). Esta
-- migración pone el invariante en la BD para que no se repita: la categoría,
-- la casa reportante y la casa infractora deben ser de la villa de la
-- incidencia.
--
-- Sólo se revisa lo que CAMBIA (o todo, en un INSERT). Las incidencias viejas
-- cuyo infractor es una cuenta de servicio de otra colonia se pueden seguir
-- resolviendo, corrigiendo y cancelando; lo que ya no se puede es ASIGNAR una
-- casa, categoría o villa cruzada. No se movieron las 3 cuentas de servicio a
-- Catania: _cobros_colonia les cobraría la cuota mensual.
-- ============================================================

BEGIN;

CREATE OR REPLACE FUNCTION vecino._incidencia_misma_villa()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = vecino, pg_temp
AS $$
DECLARE
  v_ins  boolean := (TG_OP = 'INSERT');
  v_col  boolean := false;
  v_cat  boolean := false;
  v_rep  boolean := false;
  v_inf  boolean := false;
  v_otra uuid;
BEGIN
  -- PL/pgSQL no corta el OR al leer OLD: cada bandera en su propia rama.
  IF v_ins THEN
    v_col := true; v_cat := true; v_rep := true; v_inf := true;
  ELSE
    v_col := NEW.colonia_id IS DISTINCT FROM OLD.colonia_id;
    v_cat := v_col OR NEW.categoria_id        IS DISTINCT FROM OLD.categoria_id;
    v_rep := v_col OR NEW.reportante_house_id IS DISTINCT FROM OLD.reportante_house_id;
    v_inf := v_col OR NEW.infractor_house_id  IS DISTINCT FROM OLD.infractor_house_id;
  END IF;

  IF v_cat AND NEW.categoria_id IS NOT NULL THEN
    SELECT colonia_id INTO v_otra FROM vecino.fine_categories WHERE id = NEW.categoria_id;
    IF v_otra IS NULL OR v_otra <> NEW.colonia_id THEN
      RAISE EXCEPTION 'La categoría de la multa es de otra villa'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  IF v_rep AND NEW.reportante_house_id IS NOT NULL THEN
    SELECT colonia_id INTO v_otra FROM vecino.houses WHERE id = NEW.reportante_house_id;
    IF v_otra IS NULL OR v_otra <> NEW.colonia_id THEN
      RAISE EXCEPTION 'La casa que reporta es de otra villa'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  IF v_inf AND NEW.infractor_house_id IS NOT NULL THEN
    SELECT colonia_id INTO v_otra FROM vecino.houses WHERE id = NEW.infractor_house_id;
    IF v_otra IS NULL OR v_otra <> NEW.colonia_id THEN
      RAISE EXCEPTION 'La casa infractora es de otra villa'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_incidencia_misma_villa ON vecino.incident_reports;
CREATE TRIGGER trg_incidencia_misma_villa
  BEFORE INSERT OR UPDATE OF colonia_id, categoria_id, reportante_house_id, infractor_house_id
  ON vecino.incident_reports
  FOR EACH ROW EXECUTE FUNCTION vecino._incidencia_misma_villa();

COMMIT;
