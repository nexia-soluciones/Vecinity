"use client";

import Link from "next/link";
import { useEffect, useMemo, useState } from "react";
import { supabaseBrowser } from "@/lib/supabase/browser";

/**
 * Tarjetas de acceso por casa: qué tiene cada casa, cuáles ya están pagadas y
 * cuáles no. Sólo LEE card_requests (RLS: el vecino ve su casa, el comité su villa).
 *
 * - <TarjetasPorCasa coloniaId>  → comité: una fila por casa, buscador, filtro
 *   «entregadas sin pago», detalle por tarjeta y CSV.
 * - <TarjetasDeMiCasa houseId>   → vecino: resumen de su casa (Mi cuenta).
 *
 * Una tarjeta «viva» es la que no está cancelada ni rechazada. El pago se lee de
 * SU propio estado (pago_estado), no del estado de la tarjeta: una tarjeta ya
 * entregada puede tener el pago sin validar (migr. 087).
 */

export type Tarjeta = {
  id: string;
  house_id: string | null;
  tipo: "vehicular" | "peatonal" | "visita";
  estado: string;
  es_incluida: boolean;
  costo: number | null;
  costo_estimado: number;
  pago_estado: "no_requerido" | "pendiente" | "en_revision" | "aprobado" | "rechazado";
  comprobante_url: string | null;
  banco_hash: string | null;
  transaction_id: string | null;
  pago_validado_at: string | null;
  delivered_at: string | null;
  created_at: string;
  beneficiario_nombre: string | null;
  vehicle: { placa: string } | null;
  beneficiario: { nombre: string } | null;
  house?: { numero: string } | null;
};

const COLS = `id, house_id, tipo, estado, es_incluida, costo, costo_estimado, pago_estado,
  comprobante_url, banco_hash, transaction_id, pago_validado_at, delivered_at, created_at,
  beneficiario_nombre,
  vehicle:vehicles(placa),
  beneficiario:profiles!card_requests_beneficiario_profile_id_fkey(nombre)`;

const CERRADAS = ["cancelada", "rechazada"];
const YA_SALIO = ["en_cola", "impresa", "entregada"]; // ya se imprimió o va a imprimirse

const TIPO_EMOJI: Record<string, string> = { vehicular: "🚗", peatonal: "🚶", visita: "🧑‍🤝‍🧑" };
const ESTADO: Record<string, string> = {
  solicitada: "Solicitada",
  en_cola: "En impresión",
  impresa: "Lista para recoger",
  entregada: "Entregada",
};

const mxn = (n: number) => `$${Number(n ?? 0).toLocaleString("es-MX", { minimumFractionDigits: 0 })}`;
const fecha = (iso: string | null) =>
  iso ? new Date(iso).toLocaleDateString("es-MX", { day: "numeric", month: "short", year: "numeric" }) : "";

export const titularTarjeta = (t: Tarjeta) =>
  t.tipo === "vehicular"
    ? t.vehicle?.placa ?? "Vehículo"
    : t.tipo === "peatonal"
      ? t.beneficiario?.nombre ?? "Residente"
      : t.beneficiario_nombre ?? "Visita";

const monto = (t: Tarjeta) => Number(t.costo ?? t.costo_estimado ?? 0);

/** Situación de pago de UNA tarjeta viva. */
export function situacionPago(t: Tarjeta): {
  clave: "incluida" | "pagada" | "revision" | "sin_pago" | "sin_pago_salio";
  label: string;
  cls: string;
} {
  if (t.pago_estado === "no_requerido" || monto(t) === 0)
    return { clave: "incluida", label: "Incluida · sin costo", cls: "bg-slate-100 text-slate-600" };
  if (t.pago_estado === "aprobado")
    return { clave: "pagada", label: "Pagada", cls: "bg-emerald-50 text-emerald-700" };
  if (t.pago_estado === "en_revision")
    return { clave: "revision", label: "Comprobante en revisión", cls: "bg-sky-50 text-sky-700" };
  if (YA_SALIO.includes(t.estado))
    return { clave: "sin_pago_salio", label: "Sin pago · ya impresa", cls: "bg-red-50 text-red-700" };
  return { clave: "sin_pago", label: "Pago pendiente", cls: "bg-amber-50 text-amber-700" };
}

/** Cómo quedó registrado un pago aprobado. */
export function comoSePago(t: Tarjeta): string | null {
  if (t.pago_estado !== "aprobado") return null;
  if (t.banco_hash) return "Depósito confirmado en el banco";
  if (t.comprobante_url) return "Con comprobante";
  if (t.transaction_id) return "Cargada al saldo de la casa";
  return "Validada por el comité";
}

export type Resumen = {
  vivas: number;
  incluidas: number;
  pagadas: number;
  montoPagado: number;
  revision: number;
  montoRevision: number;
  sinPago: number;
  montoSinPago: number;
  sinPagoSalio: number;
};

export function resumenTarjetas(ts: Tarjeta[]): Resumen {
  const r: Resumen = {
    vivas: 0, incluidas: 0, pagadas: 0, montoPagado: 0, revision: 0,
    montoRevision: 0, sinPago: 0, montoSinPago: 0, sinPagoSalio: 0,
  };
  for (const t of ts) {
    if (CERRADAS.includes(t.estado)) continue;
    r.vivas++;
    const s = situacionPago(t).clave;
    if (s === "incluida") r.incluidas++;
    else if (s === "pagada") { r.pagadas++; r.montoPagado += monto(t); }
    else if (s === "revision") { r.revision++; r.montoRevision += monto(t); }
    else {
      r.sinPago++; r.montoSinPago += monto(t);
      if (s === "sin_pago_salio") r.sinPagoSalio++;
    }
  }
  return r;
}

const numCasa = (n: string | undefined) => {
  const v = parseInt(n ?? "", 10);
  return Number.isNaN(v) ? Number.MAX_SAFE_INTEGER : v;
};

/** Lista de tarjetas (detalle) — compartida por comité y vecino. */
function ListaTarjetas({ ts, conComprobante }: { ts: Tarjeta[]; conComprobante: boolean }) {
  return (
    <ul className="flex flex-col gap-1.5">
      {ts.map((t) => {
        const s = situacionPago(t);
        const como = comoSePago(t);
        return (
          <li key={t.id} className="bg-slate-50 rounded-xl px-3 py-2 text-xs">
            <div className="flex items-center justify-between gap-2">
              <span className="font-semibold text-slate-700 truncate">
                {TIPO_EMOJI[t.tipo]} {titularTarjeta(t)}
              </span>
              <span className="font-semibold text-slate-600 shrink-0">
                {monto(t) > 0 ? mxn(monto(t)) : "—"}
              </span>
            </div>
            <div className="mt-1 flex flex-wrap items-center gap-1">
              <span className="px-2 py-0.5 rounded-full bg-white ring-1 ring-slate-200 text-slate-500">
                {ESTADO[t.estado] ?? t.estado}
                {t.estado === "entregada" && t.delivered_at ? ` ${fecha(t.delivered_at)}` : ""}
              </span>
              <span className={`px-2 py-0.5 rounded-full font-semibold ${s.cls}`}>{s.label}</span>
              {como && (
                <span className="text-slate-500">
                  · {como}
                  {t.pago_validado_at ? ` (${fecha(t.pago_validado_at)})` : ""}
                </span>
              )}
              {conComprobante && t.comprobante_url && (
                <a
                  href={t.comprobante_url}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="text-brand-600 font-semibold underline"
                >
                  📎 comprobante
                </a>
              )}
            </div>
          </li>
        );
      })}
    </ul>
  );
}

function Chip({ n, label, cls }: { n: string | number; label: string; cls: string }) {
  return (
    <div className={`rounded-xl px-3 py-2 ${cls}`}>
      <p className="text-lg font-extrabold leading-tight">{n}</p>
      <p className="text-[11px] font-medium opacity-80">{label}</p>
    </div>
  );
}

/* ═══════════════════════ Comité ═══════════════════════ */

type Casa = { houseId: string; numero: string; ts: Tarjeta[]; r: Resumen };
type Filtro = "todas" | "sin_pago_salio" | "sin_pago" | "revision";

export function TarjetasPorCasa({ coloniaId }: { coloniaId: string }) {
  const [rows, setRows] = useState<Tarjeta[] | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [q, setQ] = useState("");
  const [filtro, setFiltro] = useState<Filtro>("todas");
  const [abierta, setAbierta] = useState<string | null>(null);

  useEffect(() => {
    let vivo = true;
    (async () => {
      const { data, error } = await supabaseBrowser
        .from("card_requests")
        .select(`${COLS}, house:houses(numero)`)
        .eq("colonia_id", coloniaId)
        .not("estado", "in", "(cancelada,rechazada)")
        .order("created_at")
        .limit(5000);
      if (!vivo) return;
      if (error) setErr(error.message);
      setRows((data as unknown as Tarjeta[]) ?? []);
    })();
    return () => {
      vivo = false;
    };
  }, [coloniaId]);

  const casas = useMemo<Casa[]>(() => {
    const m = new Map<string, Tarjeta[]>();
    for (const t of rows ?? []) {
      if (!t.house_id) continue;
      m.set(t.house_id, [...(m.get(t.house_id) ?? []), t]);
    }
    return [...m.entries()]
      .map(([houseId, ts]) => ({
        houseId,
        numero: ts[0].house?.numero ?? "?",
        ts,
        r: resumenTarjetas(ts),
      }))
      .sort((a, b) => numCasa(a.numero) - numCasa(b.numero) || a.numero.localeCompare(b.numero));
  }, [rows]);

  const total = useMemo(() => resumenTarjetas(rows ?? []), [rows]);

  const visibles = casas.filter((c) => {
    if (q.trim() && !c.numero.toLowerCase().includes(q.trim().toLowerCase())) return false;
    if (filtro === "sin_pago_salio") return c.r.sinPagoSalio > 0;
    if (filtro === "sin_pago") return c.r.sinPago > 0;
    if (filtro === "revision") return c.r.revision > 0;
    return true;
  });

  function bajarCsv() {
    const esc = (v: string | number) => `"${String(v).replace(/"/g, '""')}"`;
    const head = ["Casa", "Tipo", "Titular", "Estado tarjeta", "Pago", "Cómo se pagó", "Fecha validación", "Monto"];
    const lineas = visibles.flatMap((c) =>
      c.ts.map((t) =>
        [
          c.numero,
          t.tipo,
          titularTarjeta(t),
          ESTADO[t.estado] ?? t.estado,
          situacionPago(t).label,
          comoSePago(t) ?? "",
          fecha(t.pago_validado_at),
          monto(t),
        ]
          .map(esc)
          .join(","),
      ),
    );
    const blob = new Blob(["﻿" + [head.map(esc).join(","), ...lineas].join("\n")], {
      type: "text/csv;charset=utf-8",
    });
    const a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = `tarjetas_por_casa_${new Date().toISOString().slice(0, 10)}.csv`;
    a.click();
    URL.revokeObjectURL(a.href);
  }

  const FILTROS: { k: Filtro; label: string; n: number }[] = [
    { k: "todas", label: "Todas", n: casas.length },
    { k: "sin_pago_salio", label: "Entregadas sin pago", n: casas.filter((c) => c.r.sinPagoSalio > 0).length },
    { k: "sin_pago", label: "Con pago pendiente", n: casas.filter((c) => c.r.sinPago > 0).length },
    { k: "revision", label: "Comprobante en revisión", n: casas.filter((c) => c.r.revision > 0).length },
  ];

  return (
    <section className="mt-6 bg-white rounded-2xl ring-1 ring-slate-100 p-4">
      <div className="flex items-center justify-between gap-2">
        <h2 className="text-sm font-bold text-slate-700">Tarjetas por casa</h2>
        <button
          onClick={bajarCsv}
          disabled={!rows || visibles.length === 0}
          className="press-soft rounded-xl border border-slate-200 text-slate-600 text-xs font-semibold px-3 py-1.5 hover:bg-slate-50 disabled:opacity-40"
        >
          ⬇ CSV
        </button>
      </div>
      <p className="text-xs text-slate-500 mt-0.5">
        Lo que tiene cada casa y si ya está pagado. No incluye canceladas ni rechazadas.
      </p>

      {err && <p className="mt-2 text-xs text-red-600">{err}</p>}
      {!rows ? (
        <p className="mt-3 text-sm text-slate-400">Cargando…</p>
      ) : (
        <>
          <div className="grid grid-cols-2 sm:grid-cols-4 gap-2 mt-3">
            <Chip n={total.incluidas} label="Incluidas (sin costo)" cls="bg-slate-50 text-slate-700" />
            <Chip n={total.pagadas} label={`Pagadas · ${mxn(total.montoPagado)}`} cls="bg-emerald-50 text-emerald-800" />
            <Chip n={total.revision} label={`En revisión · ${mxn(total.montoRevision)}`} cls="bg-sky-50 text-sky-800" />
            <Chip
              n={total.sinPago}
              label={`Sin pago · ${mxn(total.montoSinPago)}${total.sinPagoSalio ? ` (${total.sinPagoSalio} ya impresas)` : ""}`}
              cls="bg-amber-50 text-amber-800"
            />
          </div>

          <div className="mt-3 flex flex-col sm:flex-row gap-2">
            <input
              value={q}
              onChange={(e) => setQ(e.target.value)}
              placeholder="Buscar casa…"
              inputMode="numeric"
              className="rounded-xl border border-slate-200 px-3 py-2 text-sm sm:w-40"
            />
            <div className="flex flex-wrap gap-1.5">
              {FILTROS.map((f) => (
                <button
                  key={f.k}
                  onClick={() => setFiltro(f.k)}
                  className={`rounded-full px-3 py-1.5 text-xs font-semibold ring-1 ${
                    filtro === f.k
                      ? "bg-brand-600 text-white ring-brand-600"
                      : "bg-white text-slate-600 ring-slate-200 hover:bg-slate-50"
                  }`}
                >
                  {f.label} ({f.n})
                </button>
              ))}
            </div>
          </div>

          {visibles.length === 0 ? (
            <p className="mt-3 text-sm text-slate-400">Ninguna casa con ese filtro.</p>
          ) : (
            <ul className="mt-3 flex flex-col divide-y divide-slate-100">
              {visibles.map((c) => (
                <li key={c.houseId} className="py-2">
                  <button
                    onClick={() => setAbierta(abierta === c.houseId ? null : c.houseId)}
                    className="w-full flex items-center justify-between gap-2 text-left"
                  >
                    <span className="font-semibold text-slate-800 whitespace-nowrap shrink-0">Casa {c.numero}</span>
                    <span className="flex flex-wrap justify-end gap-1 text-[11px] font-semibold">
                      {c.r.incluidas > 0 && (
                        <span className="px-2 py-0.5 rounded-full bg-slate-100 text-slate-600">
                          {c.r.incluidas} incluida{c.r.incluidas > 1 ? "s" : ""}
                        </span>
                      )}
                      {c.r.pagadas > 0 && (
                        <span className="px-2 py-0.5 rounded-full bg-emerald-50 text-emerald-700">
                          {c.r.pagadas} pagada{c.r.pagadas > 1 ? "s" : ""} · {mxn(c.r.montoPagado)}
                        </span>
                      )}
                      {c.r.revision > 0 && (
                        <span className="px-2 py-0.5 rounded-full bg-sky-50 text-sky-700">
                          {c.r.revision} en revisión
                        </span>
                      )}
                      {c.r.sinPago > 0 && (
                        <span
                          className={`px-2 py-0.5 rounded-full ${
                            c.r.sinPagoSalio > 0 ? "bg-red-50 text-red-700" : "bg-amber-50 text-amber-700"
                          }`}
                        >
                          {c.r.sinPago} sin pago · {mxn(c.r.montoSinPago)}
                        </span>
                      )}
                      <span className="text-slate-400">{abierta === c.houseId ? "▴" : "▾"}</span>
                    </span>
                  </button>
                  {abierta === c.houseId && (
                    <div className="mt-2">
                      <ListaTarjetas ts={c.ts} conComprobante />
                    </div>
                  )}
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </section>
  );
}

/* ═══════════════════════ Vecino ═══════════════════════ */

/** Resumen de las tarjetas de UNA casa (para Mi cuenta y Credenciales). */
export function ResumenTarjetasCasa({ ts }: { ts: Tarjeta[] }) {
  const r = resumenTarjetas(ts);
  if (r.vivas === 0) return null;
  return (
    <div className="grid grid-cols-3 gap-2">
      <Chip n={r.incluidas} label="Incluida (sin costo)" cls="bg-slate-50 text-slate-700 ring-1 ring-slate-100" />
      <Chip n={r.pagadas} label={`Pagadas · ${mxn(r.montoPagado)}`} cls="bg-emerald-50 text-emerald-800" />
      <Chip
        n={r.sinPago + r.revision}
        label={
          r.sinPago + r.revision === 0
            ? "Por pagar"
            : `Por pagar · ${mxn(r.montoSinPago + r.montoRevision)}`
        }
        cls={r.sinPago > 0 ? "bg-amber-50 text-amber-800" : "bg-slate-50 text-slate-700 ring-1 ring-slate-100"}
      />
    </div>
  );
}

export function TarjetasDeMiCasa({ houseId }: { houseId: string }) {
  const [ts, setTs] = useState<Tarjeta[] | null>(null);

  useEffect(() => {
    let vivo = true;
    (async () => {
      const { data } = await supabaseBrowser
        .from("card_requests")
        .select(COLS)
        .eq("house_id", houseId)
        .not("estado", "in", "(cancelada,rechazada)")
        .order("created_at");
      if (vivo) setTs((data as unknown as Tarjeta[]) ?? []);
    })();
    return () => {
      vivo = false;
    };
  }, [houseId]);

  if (!ts || ts.length === 0) return null;
  const r = resumenTarjetas(ts);

  return (
    <section className="mt-6">
      <h2 className="text-sm font-bold text-slate-700 mb-2">
        Tarjetas de acceso <span className="text-slate-400 font-medium">({r.vivas})</span>
      </h2>
      <div className="bg-white rounded-2xl ring-1 ring-slate-100 p-3.5 flex flex-col gap-3">
        <ResumenTarjetasCasa ts={ts} />
        <ListaTarjetas ts={ts} conComprobante={false} />
        {r.sinPago > 0 && (
          <Link
            href="/dashboard/credenciales"
            className="self-start rounded-xl bg-brand-500 text-white text-xs font-semibold px-3 py-2 hover:bg-brand-600"
          >
            📎 Subir comprobante de las que faltan
          </Link>
        )}
      </div>
    </section>
  );
}
