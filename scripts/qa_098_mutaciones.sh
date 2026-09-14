#!/bin/zsh
# qa_098_mutaciones.sh — arnés de 098 (cada caseta sólo ve su villa) y sus mutaciones.
#
# Todo corre dentro del BEGIN…ROLLBACK de scripts/qa_098.sql. Lo que se inyecta
# entra en la marca «-- @@INYECTAR@@», DESPUÉS de sembrar y de fotografiar los
# planes con las funciones tal como estén (el oráculo).
# SECO=1 inyecta la migración 098 y los datos de Catania (ensayo antes de
# aplicarla: el oráculo compara funciones viejas contra nuevas). Sin SECO corre
# contra lo que ya está aplicado y el oráculo no aplica.
set -e
cd "$(dirname "$0")/.."
set -a && . ./.env.local && set +a
PAYLOAD="${TMPDIR:-/tmp}/_qa098_payload.json"

corre() {  # $1 = archivo de mutación (o vacío = sin mutar)
  python3 - "$1" <<'PY' > "$PAYLOAD"
import json, os, sys
qa = open('scripts/qa_098.sql').read()
pre = ''
if os.environ.get('SECO') == '1':
    pre = (open('supabase/migrations/098_puentes_por_villa.sql').read()
           + '\n' + open('scripts/datos_098_catania.sql').read())
mut = open(sys.argv[1]).read() if sys.argv[1] else ''
# Una marca que empata 0 veces se lee igual que "la mutación no muerde".
marca = '\n-- @@INYECTAR@@\n'
veces = qa.count(marca)
assert veces == 1, f'la marca empata {veces} veces (debe ser 1)'
print(json.dumps({'query': qa.replace(marca, '\n' + pre + '\n' + mut + '\n', 1)}))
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
    print("abortó|"+str(d.get("message") or raw)[:300]); raise SystemExit
if not d: print("abortó|sin aserciones"); raise SystemExit
mal=[str(x["n"])+" "+x["caso"] for x in d if x["r"].strip()!="OK"]
print(("rojo|"+"; ".join(mal)) if mal else "verde|"+str(len(d))+" casos")'
}

echo "\nBase (sin mutar)${SECO:+ · SECO}"
BASE_JSON=$(corre "")
BASE=$(print -r -- "$BASE_JSON" | veredicto)
echo "  → ${BASE%%|*} ${BASE#*|}"
if [[ "${BASE%%|*}" != "verde" ]]; then
  print -r -- "$BASE_JSON" | python3 -c '
import sys,json
try: d=json.loads(sys.stdin.read())
except Exception: raise SystemExit
if isinstance(d,list):
    for x in d: print("   ", x["r"], x["n"], x["caso"], x.get("detalle") or "")
else: print("   ", d)'
  echo "  la base no está verde, no tiene caso mutar"; exit 1
fi

echo "\nMutaciones"
MALAS=0
for f in scripts/mut098/*.sql; do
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
