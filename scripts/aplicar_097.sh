#!/bin/zsh
# aplicar_097.sh — aplica en PRODUCCIÓN la migr. 097 y los datos de Catania,
# juntos en UNA transacción (/pg/query es atómico: si algo falla, no queda nada).
# Antes: `SECO=1 zsh scripts/qa_097_mutaciones.sh` debe salir verde.
# Después: `zsh scripts/qa_097_mutaciones.sh` (sin SECO) contra lo aplicado.
set -e
cd "$(dirname "$0")/.."
set -a && . ./.env.local && set +a
P="${TMPDIR:-/tmp}/_apply097.json"
python3 -c "
import json
sql = (open('supabase/migrations/097_recibo_y_escalacion_por_colonia.sql').read()
       + '\n' + open('scripts/datos_097_catania.sql').read())
print(json.dumps({'query': sql}))" > "$P"
curl -sS -X POST "$NEXT_PUBLIC_SUPABASE_URL/pg/query" \
  -H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY" \
  -H "Content-Type: application/json" --data-binary @"$P"
echo
