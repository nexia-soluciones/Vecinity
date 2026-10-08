# qa_099_mutaciones.py — prueba EN SECO del trigger 099 contra producción: cada corrida aplica la
# migración + 8 casos dentro de un DO que termina en RAISE (rollback). Control verde y m1-m3 en rojo.
# Uso: python3 -I scripts/qa_099_mutaciones.py

import json, os, re, sys, subprocess, tempfile
repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
env = {}
for l in open(f'{repo}/.env.local'):
    if '=' in l and not l.startswith('#'):
        k, v = l.strip().split('=', 1); env[k] = v.strip('"')
mig = open(f'{repo}/supabase/migrations/099_incidencia_misma_villa.sql').read()
mig = mig.replace('BEGIN;', '').replace('COMMIT;', '')
MUT = {
 'm1_sin_grandfather': ("v_cat := v_col OR NEW.categoria_id        IS DISTINCT FROM OLD.categoria_id;", "v_cat := true;"),
 'm2_sin_categoria':   ("IF v_cat AND NEW.categoria_id IS NOT NULL THEN", "IF false THEN"),
 'm3_sin_infractor':   ("IF v_inf AND NEW.infractor_house_id IS NOT NULL THEN", "IF false THEN"),
}
CASOS = r"""
DO $qa$
DECLARE
  cat uuid := 'ce43b59c-529b-4960-8dd7-d975e43ac2fb';
  aur uuid := '2a7c0627-f498-4745-9a84-438c13a969fd';
  srv uuid := '50087279-7bcb-41ba-a9d1-f25dc2a61597';
  cat_c uuid; cat_a uuid; h_c uuid; h_a uuid; viejo uuid; inc_c uuid;
  r text := ''; e text;
BEGIN
  SELECT id INTO cat_c FROM vecino.fine_categories WHERE colonia_id=cat LIMIT 1;
  SELECT id INTO cat_a FROM vecino.fine_categories WHERE colonia_id=aur LIMIT 1;
  SELECT id INTO h_c FROM vecino.houses WHERE colonia_id=cat LIMIT 1;
  SELECT id INTO h_a FROM vecino.houses WHERE colonia_id=aur LIMIT 1;
  SELECT id INTO viejo FROM vecino.incident_reports WHERE colonia_id=srv LIMIT 1;
  SELECT id INTO inc_c FROM vecino.incident_reports WHERE colonia_id=cat AND infractor_house_id IS NOT NULL LIMIT 1;

  -- c1 fila vieja cruzada: tocar categoria sin cambiarla pasa
  BEGIN UPDATE vecino.incident_reports SET categoria_id=categoria_id, reportante_house_id=reportante_house_id WHERE id=viejo; r:=r||'c1:ok '; EXCEPTION WHEN others THEN r:=r||'c1:RECHAZO '; END;
  -- c2 mover la vieja a Catania con infractor de otra colonia: rechaza por infractora
  BEGIN UPDATE vecino.incident_reports SET colonia_id=cat WHERE id=viejo; r:=r||'c2:ok '; EXCEPTION WHEN others THEN r:=r||'c2:'||CASE WHEN SQLERRM ~ 'infractora' THEN 'rechazo_infractora' ELSE 'otro' END||' '; END;
  -- c3 categoria ajena
  BEGIN INSERT INTO vecino.incident_reports(colonia_id,categoria_id) VALUES (cat,cat_a); r:=r||'c3:ok '; EXCEPTION WHEN others THEN r:=r||'c3:'||CASE WHEN SQLERRM ~ 'categoría' THEN 'rechazo_categoria' ELSE 'otro' END||' '; END;
  -- c4 reportante ajeno
  BEGIN INSERT INTO vecino.incident_reports(colonia_id,categoria_id,reportante_house_id) VALUES (cat,cat_c,h_a); r:=r||'c4:ok '; EXCEPTION WHEN others THEN r:=r||'c4:'||CASE WHEN SQLERRM ~ 'reporta' THEN 'rechazo_reporta' ELSE 'otro' END||' '; END;
  -- c5 infractor ajeno
  BEGIN INSERT INTO vecino.incident_reports(colonia_id,categoria_id,infractor_house_id) VALUES (cat,cat_c,h_a); r:=r||'c5:ok '; EXCEPTION WHEN others THEN r:=r||'c5:'||CASE WHEN SQLERRM ~ 'infractora' THEN 'rechazo_infractora' ELSE 'otro' END||' '; END;
  -- c6 todo de Catania
  BEGIN INSERT INTO vecino.incident_reports(colonia_id,categoria_id,reportante_house_id,infractor_house_id) VALUES (cat,cat_c,h_c,h_c); r:=r||'c6:ok '; EXCEPTION WHEN others THEN r:=r||'c6:RECHAZO '; END;
  -- c7 todo NULL
  BEGIN INSERT INTO vecino.incident_reports(colonia_id) VALUES (cat); r:=r||'c7:ok '; EXCEPTION WHEN others THEN r:=r||'c7:RECHAZO '; END;
  -- c8 reasignar infractor de una de Catania a casa ajena
  BEGIN UPDATE vecino.incident_reports SET infractor_house_id=h_a WHERE id=inc_c; r:=r||'c8:ok '; EXCEPTION WHEN others THEN r:=r||'c8:'||CASE WHEN SQLERRM ~ 'infractora' THEN 'rechazo_infractora' ELSE 'otro' END||' '; END;
  RAISE EXCEPTION 'QA_RESULT %', r;
END $qa$;
"""
ESPERADO = {'c1':'ok','c2':'rechazo_infractora','c3':'rechazo_categoria','c4':'rechazo_reporta','c5':'rechazo_infractora','c6':'ok','c7':'ok','c8':'rechazo_infractora'}
def post(sql):
    f = tempfile.NamedTemporaryFile('w', delete=False, suffix='.json'); json.dump({'query': sql}, f); f.close()
    return subprocess.run(['curl','-sS','-X','POST',env['NEXT_PUBLIC_SUPABASE_URL']+'/pg/query','-H','apikey: '+env['SUPABASE_SERVICE_ROLE_KEY'],'-H','Authorization: Bearer '+env['SUPABASE_SERVICE_ROLE_KEY'],'-H','Content-Type: application/json','--data-binary','@'+f.name],capture_output=True,text=True).stdout
def run(sql):
    body = post(sql)
    m = re.search(r'QA_RESULT (.*?)(?:"|\\n|$)', body)
    if not m: return None, body[:400]
    return dict(x.split(':',1) for x in m.group(1).split()), None
def check(name, m):
    res, err = run(m + CASOS)
    if res is None: print(name, 'ABORTÓ', err); return None
    bad = {k:(v,res.get(k)) for k,v in ESPERADO.items() if res.get(k)!=v}
    print(name, 'VERDE' if not bad else f'ROJO {bad}'); return not bad
ok = check('control', mig)
for k,(a,b) in MUT.items():
    assert a in mig, k
    check(k, mig.replace(a,b))
print('residuo:', post("select (select count(*) from pg_trigger where tgname='trg_incidencia_misma_villa') trg, (select count(*) from pg_proc where proname='_incidencia_misma_villa') fn, (select count(*) from vecino.incident_reports) inc, (select count(*) from vecino.incident_reports where colonia_id='50087279-7bcb-41ba-a9d1-f25dc2a61597') srv"))
