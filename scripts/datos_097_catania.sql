-- datos_097_catania.sql — datos de Villa Catania para la migr. 097.
-- Antes estaban fijos en src/lib/recibo-pdf.ts (recibo) y en bot_config
-- (casa de escalamiento). Idempotente: sólo llena lo que esté vacío.
UPDATE vecino.colonias SET
  razon_social    = coalesce(razon_social,    'ASOCIACIÓN DE COLONOS DE VILLA CATANIA A.C.'),
  recibo_telefono = coalesce(recibo_telefono, '461 688 33 38'),
  recibo_banco    = coalesce(recibo_banco,    'Bancomer'),
  recibo_cuenta   = coalesce(recibo_cuenta,   '0110552925'),
  recibo_clabe    = coalesce(recibo_clabe,    '012215001105529255'),
  casa_escalacion = coalesce(casa_escalacion, (SELECT casa_escalacion FROM vecino.bot_config LIMIT 1))
WHERE slug = 'villa-catania-1';
