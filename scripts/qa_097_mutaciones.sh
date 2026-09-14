#!/bin/zsh
# qa_097_mutaciones.sh — arnés de 097 (escalamiento por villa) y sus mutaciones.
#
# Todo corre dentro del BEGIN…ROLLBACK de scripts/qa_097.sql: la mutación se
# inyecta justo después del BEGIN y al terminar no queda nada.
# SECO=1 inyecta además la migración 097 y los datos de Catania (ensayo antes
# de aplicarla). Sin SECO corre contra lo que ya está aplicado.
set -e
cd "$(dirname "$0")/.."
set -a && . ./.env.local && set +a
PAYLOAD="${TMPDIR:-/tmp}/_qa097_payload.json"

corre() {  # $1 = archivo de mutación (o vacío = sin mutar)
  python3 - "$1" <<'PY' > "$PAYLOAD"
import json, os, sys
qa = open('scripts/qa_097.sql').read()
pre = ''
if os.environ.get('SECO') == '1':
    pre = (open('supabase/migrations/097_recibo_y_escalacion_por_colonia.sql').read()
           + '\n' + open('scripts/datos_097_catania.sql').read())
mut = open(sys.argv[1]).read() if sys.argv[1] else ''
# Un ancla que empata 0 veces se lee igual que "la mutación no muerde".
veces = qa.count('\nBEGIN;\n')
assert veces == 1, f'el ancla BEGIN; empata {veces} veces (debe ser 1)'
print(json.dumps({'query': qa.replace('\nBEGIN;\n', '\nBEGIN;\n' + pre + '\n' + mut + '\n', 1)}))
PY
  curl -sS -X POST "$NEXT_PUBLIC_SUPABASE_URL/pg/query" \
    -H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY" \
    -H "Content-Type: application/json" --data-binary @"$PAYLOAD"
}

veredicto() {  # lee el JSON de la corrida → verde | rojo | abortó
  python3 -c '
import sys,json
raw=sys.stdin.read()
try: d=json.loads(raw)
except Exception: print("abortó|no devolvió JSON"); raise SystemExit
if isinstance(d,dict):
    print("abortó|"+str(d.get("message") or raw)[:200]); raise SystemExit
if not d: print("abortó|sin aserciones"); raise SystemExit
mal=[str(x["n"])+" "+x["caso"] for x in d if x["r"].strip()!="OK"]
print(("rojo|"+"; ".join(mal)) if mal else "verde|"+str(len(d))+" casos")'
}

echo "\nBase (sin mutar)${SECO:+ · SECO}"
BASE=$(corre "" | veredicto)
echo "  → ${BASE%%|*} ${BASE#*|}"
[[ "${BASE%%|*}" == "verde" ]] || { echo "  la base no está verde, no tiene caso mutar"; corre "" ; exit 1; }

echo "\nMutaciones"
MALAS=0
for f in scripts/mut097/*.sql; do
  ESPERA=rojo; [[ "$f" == *control* ]] && ESPERA=verde
  R=$(corre "$f" | veredicto)
  EST="${R%%|*}"; DET="${R#*|}"
  if [[ "$EST" == "$ESPERA" ]]; then
    echo "  ✓ $(basename $f) → $EST ${DET:+· $DET}"
  else
    echo "  ✗ $(basename $f) → $EST (se esperaba $ESPERA) $DET"
    MALAS=$((MALAS+1))
  fi
done
[[ $MALAS -eq 0 ]] && echo "\nTodo en su lugar." || { echo "\n$MALAS mutación(es) fuera de lo esperado."; exit 1; }
