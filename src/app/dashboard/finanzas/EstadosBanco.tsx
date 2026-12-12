"use client";

import { useCallback, useEffect, useState } from "react";
import { supabaseBrowser } from "@/lib/supabase/browser";

// Estados de cuenta del banco (PDF) — migr. 104.
// · Residentes aprobados de la villa: ven la lista y descargan.
// · Comité: además sube, reemplaza y quita.
// El bucket es PRIVADO: cada descarga pide una liga firmada que vence en 5 min.
// Quién ve y quién escribe lo decide la BD (RLS); aquí sólo se esconden botones.

const BUCKET = "vecino-estados-banco";
const MAX_BYTES = 20 * 1024 * 1024;

type Estado = {
  id: string;
  periodo: string; // YYYY-MM-01
  archivo_path: string;
  nombre_archivo: string;
  tamano_bytes: number | null;
  updated_at: string;
};

const MESES = [
  "Enero", "Febrero", "Marzo", "Abril", "Mayo", "Junio",
  "Julio", "Agosto", "Septiembre", "Octubre", "Noviembre", "Diciembre",
];
const labelPeriodo = (p: string) => `${MESES[Number(p.slice(5, 7)) - 1]} ${p.slice(0, 4)}`;
const mb = (b: number | null) => (b ? `${(b / 1024 / 1024).toFixed(1)} MB` : "");

// Mes anterior (el estado de cuenta que normalmente se sube)
const mesAnterior = () => {
  const d = new Date();
  d.setDate(1);
  d.setMonth(d.getMonth() - 1);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}`;
};

export function EstadosBanco({ coloniaId, esComite }: { coloniaId: string; esComite: boolean }) {
  const [lista, setLista] = useState<Estado[]>([]);
  const [cargando, setCargando] = useState(true);
  const [mes, setMes] = useState(mesAnterior);
  const [archivo, setArchivo] = useState<File | null>(null);
  const [subiendo, setSubiendo] = useState(false);
  const [aviso, setAviso] = useState<{ ok: boolean; txt: string } | null>(null);
  const [bajando, setBajando] = useState<string | null>(null);
  const [porQuitar, setPorQuitar] = useState<string | null>(null);
  const [inputKey, setInputKey] = useState(0);

  // La lista se recarga subiendo «version»; el setState ocurre en el .then
  // (no síncrono dentro del efecto: react-hooks/set-state-in-effect).
  const [version, setVersion] = useState(0);
  const cargar = useCallback(() => setVersion((v) => v + 1), []);

  useEffect(() => {
    let vivo = true;
    supabaseBrowser
      .from("estados_banco")
      .select("id, periodo, archivo_path, nombre_archivo, tamano_bytes, updated_at")
      .order("periodo", { ascending: false })
      .then(({ data }) => {
        if (!vivo) return;
        setLista((data as unknown as Estado[]) ?? []);
        setCargando(false);
        if (window.location.hash === "#estados-banco")
          requestAnimationFrame(() =>
            document.getElementById("estados-banco")?.scrollIntoView({ behavior: "smooth" })
          );
      });
    return () => {
      vivo = false;
    };
  }, [version]);

  const descargar = async (e: Estado) => {
    setBajando(e.id);
    setAviso(null);
    const { data, error } = await supabaseBrowser.storage
      .from(BUCKET)
      .createSignedUrl(e.archivo_path, 300, {
        download: `Estado de cuenta ${labelPeriodo(e.periodo)}.pdf`,
      });
    setBajando(null);
    if (error || !data?.signedUrl) {
      setAviso({ ok: false, txt: "No se pudo descargar. Intenta de nuevo." });
      return;
    }
    window.location.assign(data.signedUrl);
  };

  const subir = async () => {
    setAviso(null);
    if (!archivo) return setAviso({ ok: false, txt: "Elige el PDF del estado de cuenta." });
    if (!/^\d{4}-\d{2}$/.test(mes)) return setAviso({ ok: false, txt: "Elige el mes." });
    const esPdf = archivo.type === "application/pdf" || /\.pdf$/i.test(archivo.name);
    if (!esPdf) return setAviso({ ok: false, txt: "Sólo se aceptan archivos PDF." });
    if (archivo.size > MAX_BYTES) return setAviso({ ok: false, txt: "El PDF pasa de 20 MB." });

    setSubiendo(true);
    const periodo = `${mes}-01`;
    const path = `${coloniaId}/${mes}-${crypto.randomUUID()}.pdf`;
    const anterior = lista.find((x) => x.periodo === periodo) ?? null;

    const { error: upErr } = await supabaseBrowser.storage
      .from(BUCKET)
      .upload(path, archivo, { contentType: "application/pdf", upsert: false });
    if (upErr) {
      setSubiendo(false);
      return setAviso({ ok: false, txt: `No se pudo subir el PDF: ${upErr.message}` });
    }

    const fila = {
      archivo_path: path,
      nombre_archivo: archivo.name,
      tamano_bytes: archivo.size,
      updated_at: new Date().toISOString(),
    };
    const { error: dbErr } = anterior
      ? await supabaseBrowser.from("estados_banco").update(fila).eq("id", anterior.id)
      : await supabaseBrowser
          .from("estados_banco")
          .insert({ ...fila, colonia_id: coloniaId, periodo });

    if (dbErr) {
      // sin registro, el PDF quedaría huérfano: se retira
      await supabaseBrowser.storage.from(BUCKET).remove([path]);
      setSubiendo(false);
      return setAviso({ ok: false, txt: `No se pudo registrar: ${dbErr.message}` });
    }
    // el PDF que se reemplazó ya no lo apunta nadie
    if (anterior) await supabaseBrowser.storage.from(BUCKET).remove([anterior.archivo_path]);

    setSubiendo(false);
    setArchivo(null);
    setInputKey((k) => k + 1);
    setAviso({
      ok: true,
      txt: `${anterior ? "Reemplazado" : "Publicado"}: ${labelPeriodo(periodo)}. Ya lo pueden descargar los vecinos.`,
    });
    cargar();
  };

  const quitar = async (e: Estado) => {
    setPorQuitar(null);
    setAviso(null);
    const { error } = await supabaseBrowser.from("estados_banco").delete().eq("id", e.id);
    if (error) return setAviso({ ok: false, txt: `No se pudo quitar: ${error.message}` });
    await supabaseBrowser.storage.from(BUCKET).remove([e.archivo_path]);
    setAviso({ ok: true, txt: `Quitado: ${labelPeriodo(e.periodo)}.` });
    cargar();
  };

  return (
    <section id="estados-banco" className="mt-6 scroll-mt-4">
      <h2 className="text-sm font-bold text-slate-700 mb-2">🏦 Estados de cuenta del banco</h2>

      {esComite && (
        <div className="bg-white rounded-2xl p-4 ring-1 ring-slate-100 mb-3 flex flex-col gap-3">
          <p className="text-xs font-bold text-slate-500 uppercase">Comité · subir estado de cuenta</p>
          <label className="text-xs text-slate-600 flex flex-col gap-1">
            Mes del estado de cuenta
            <input
              type="month"
              value={mes}
              onChange={(e) => setMes(e.target.value)}
              className="rounded-lg ring-1 ring-slate-200 px-3 py-2 text-sm text-slate-800"
            />
          </label>
          <label className="text-xs text-slate-600 flex flex-col gap-1">
            PDF del banco
            <input
              key={inputKey}
              type="file"
              accept="application/pdf,.pdf"
              onChange={(e) => setArchivo(e.target.files?.[0] ?? null)}
              className="text-sm text-slate-700"
            />
          </label>
          {lista.some((x) => x.periodo === `${mes}-01`) && (
            <p className="text-xs text-amber-700 bg-amber-50 rounded-lg px-3 py-2">
              Ya hay un estado de cuenta de {labelPeriodo(`${mes}-01`)}: al subir éste se reemplaza.
            </p>
          )}
          <button
            onClick={subir}
            disabled={subiendo}
            className="rounded-xl bg-brand-500 text-white font-bold text-sm py-2.5 disabled:opacity-50"
          >
            {subiendo ? "Subiendo…" : "Publicar estado de cuenta"}
          </button>
          <p className="text-[11px] text-slate-400">
            Lo descargan todos los residentes aprobados de la villa, completo como viene del banco.
          </p>
        </div>
      )}

      {aviso && (
        <p
          className={`text-xs rounded-lg px-3 py-2 mb-2 ${
            aviso.ok ? "bg-emerald-50 text-emerald-700" : "bg-red-50 text-red-600"
          }`}
        >
          {aviso.txt}
        </p>
      )}

      {cargando ? (
        <p className="text-slate-400 text-sm">Cargando…</p>
      ) : lista.length === 0 ? (
        <p className="text-slate-400 text-sm bg-white rounded-2xl p-4 ring-1 ring-slate-100">
          Aún no se han publicado estados de cuenta.
        </p>
      ) : (
        <ul className="flex flex-col gap-2">
          {lista.map((e) => (
            <li
              key={e.id}
              className="bg-white rounded-2xl px-4 py-3 ring-1 ring-slate-100 flex items-center justify-between gap-2"
            >
              <div className="min-w-0">
                <p className="font-bold text-slate-800 text-sm">{labelPeriodo(e.periodo)}</p>
                <p className="text-[11px] text-slate-400 truncate">
                  PDF {mb(e.tamano_bytes)}
                </p>
              </div>
              <div className="flex items-center gap-2 shrink-0">
                {esComite &&
                  (porQuitar === e.id ? (
                    <>
                      <button onClick={() => quitar(e)} className="text-xs font-bold text-red-600">
                        Sí, quitar
                      </button>
                      <button onClick={() => setPorQuitar(null)} className="text-xs text-slate-500">
                        No
                      </button>
                    </>
                  ) : (
                    <button onClick={() => setPorQuitar(e.id)} className="text-xs text-slate-400">
                      Quitar
                    </button>
                  ))}
                <button
                  onClick={() => descargar(e)}
                  disabled={bajando === e.id}
                  className="rounded-lg bg-brand-50 text-brand-700 font-bold text-xs px-3 py-2 ring-1 ring-brand-200 disabled:opacity-50"
                >
                  {bajando === e.id ? "…" : "⬇ Descargar"}
                </button>
              </div>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
