-- 104 · Estados de cuenta del banco (PDF) — el comité los sube, los residentes los descargan.
-- Pedido en la asamblea del 10-dic-2026. Decisión del comité (Juan, 11-dic): el PDF se publica
-- COMPLETO a los residentes aprobados de la villa (trae nombres y cuentas de quien paga).
--
-- Diseño:
--   · Tabla vecino.estados_banco: un PDF por villa y mes (único colonia+periodo).
--   · Bucket PRIVADO vecino-estados-banco: ruta <colonia_id>/<archivo>.pdf, sólo PDF, ≤ 20 MB.
--     Se descarga con liga firmada temporal (createSignedUrl), nunca con liga pública.
--   · Ver: residente/capitán/comité/admin APROBADO y activo de esa villa (el guardia no).
--   · Subir, reemplazar y quitar: sólo el comité de esa villa.
--   · La regla de «quién ve» vive en UNA función que usan la tabla y el bucket.

-- ── quién puede ver ─────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION vecino.puede_ver_estados_banco()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO 'vecino', 'auth'
AS $$
  SELECT EXISTS (
    SELECT 1 FROM vecino.profiles
     WHERE id = auth.uid()
       AND approval_status = 'aprobado'
       AND coalesce(is_active, true)
       AND role IN ('residente','capitan','comite','admin'))
$$;
REVOKE ALL ON FUNCTION vecino.puede_ver_estados_banco() FROM public;
GRANT EXECUTE ON FUNCTION vecino.puede_ver_estados_banco() TO authenticated;

-- ── tabla ───────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS vecino.estados_banco (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  colonia_id     uuid NOT NULL REFERENCES vecino.colonias(id) ON DELETE CASCADE,
  periodo        date NOT NULL CHECK (periodo = date_trunc('month', periodo)::date),
  archivo_path   text NOT NULL,
  nombre_archivo text NOT NULL,
  tamano_bytes   integer,
  subido_por     uuid DEFAULT auth.uid(),
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (colonia_id, periodo),
  -- el archivo debe vivir en la carpeta de su propia villa
  CHECK (split_part(archivo_path, '/', 1) = colonia_id::text)
);

ALTER TABLE vecino.estados_banco ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS estados_banco_read ON vecino.estados_banco;
CREATE POLICY estados_banco_read ON vecino.estados_banco FOR SELECT TO authenticated
  USING (colonia_id = vecino.my_colonia_id() AND vecino.puede_ver_estados_banco());

DROP POLICY IF EXISTS estados_banco_admin ON vecino.estados_banco;
CREATE POLICY estados_banco_admin ON vecino.estados_banco FOR ALL TO authenticated
  USING (colonia_id = vecino.my_colonia_id() AND vecino.is_admin())
  WITH CHECK (colonia_id = vecino.my_colonia_id() AND vecino.is_admin());

GRANT SELECT, INSERT, UPDATE, DELETE ON vecino.estados_banco TO authenticated;

-- ── bucket privado ──────────────────────────────────────────────────────────
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('vecino-estados-banco', 'vecino-estados-banco', false, 20971520, ARRAY['application/pdf'])
ON CONFLICT (id) DO UPDATE
  SET public = false, file_size_limit = 20971520, allowed_mime_types = ARRAY['application/pdf'];

DROP POLICY IF EXISTS vecino_estados_banco_read ON storage.objects;
CREATE POLICY vecino_estados_banco_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'vecino-estados-banco'
         AND split_part(name, '/', 1) = vecino.my_colonia_id()::text
         AND vecino.puede_ver_estados_banco());

DROP POLICY IF EXISTS vecino_estados_banco_insert ON storage.objects;
CREATE POLICY vecino_estados_banco_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'vecino-estados-banco'
              AND split_part(name, '/', 1) = vecino.my_colonia_id()::text
              AND vecino.is_admin());

DROP POLICY IF EXISTS vecino_estados_banco_update ON storage.objects;
CREATE POLICY vecino_estados_banco_update ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'vecino-estados-banco'
         AND split_part(name, '/', 1) = vecino.my_colonia_id()::text
         AND vecino.is_admin());

DROP POLICY IF EXISTS vecino_estados_banco_delete ON storage.objects;
CREATE POLICY vecino_estados_banco_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'vecino-estados-banco'
         AND split_part(name, '/', 1) = vecino.my_colonia_id()::text
         AND vecino.is_admin());

NOTIFY pgrst, 'reload schema';
