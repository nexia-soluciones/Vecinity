#!/bin/zsh
# aplicar_098.sh — aplica en PRODUCCIÓN la migr. 098 (cada caseta sólo ve su
# villa) y la caseta de Catania, juntas en UNA transacción (/pg/query es
# atómico: si algo falla, no queda nada). Van juntas a propósito: sin la fila
# de la caseta de Catania, la Orin se quedaría sin token válido.
# Antes: `SECO=1 zsh scripts/qa_098_mutaciones.sh` debe salir verde.
# Después: `zsh scripts/qa_098_mutaciones.sh` (sin SECO) contra lo aplicado.
set -e
cd "$(dirname "$0")/.."
set -a && . ./.env.local && set +a
P="${TMPDIR:-/tmp}/_apply098.json"
python3 -c "
import json
sql = (open('supabase/migrations/098_puentes_por_villa.sql').read()
       + '\n' + open('scripts/datos_098_catania.sql').read())
print(json.dumps({'query': sql}))" > "$P"
curl -sS -X POST "$NEXT_PUBLIC_SUPABASE_URL/pg/query" \
  -H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY" \
  -H "Content-Type: application/json" --data-binary @"$P"
echo
