"use client";

import Image from "next/image";
import { useRouter } from "next/navigation";
import { useCallback, useEffect, useState } from "react";
import * as XLSX from "xlsx";
import { supabaseBrowser } from "@/lib/supabase/browser";

// Candidato de match por monto+fecha contra un comprobante que subió el vecino.
type Propuesta = {
  abonoId: string;
  casa: string;
  comprobanteUrl: string | null;
  fechaOcr: string | null;
};

type Ingreso = {
  key: string; // id local
  fecha: string;
  concepto: string;
  monto: number;
  refKey: string;
  hash: string;
  casa: string; // número de casa (editable)
  sugerida: boolean; // vino del mapa aprendido o del concepto
  conf: "alta" | "media" | null; // confianza de la casa extraída del concepto
  incluir: boolean;
  dup: boolean;
  estado: "" | "ok" | "dup" | "error" | "propuesta";
  errorMsg?: string;
  // Migr. 100: la BD no acredita como mantenimiento lo que parece pago de tarjeta
  // (concepto con tarjeta/tag/acceso… o monto múltiplo de 150 ≤ $600) ni lo que
  // ya está marcado 'tarjeta'. El comité decide: 🎫 tarjeta, o confirma mantenimiento.
  pareceTarjeta?: "concepto" | "monto" | "marcada";
  forzarMtto?: boolean; // el comité confirmó que SÍ es mantenimiento
  // Propuestas por monto+fecha (comprobantes de vecinos que cuadran). El comité
  // aprueba una antes de aplicarla — nada se concilia solo por esta vía.
  propuestas?: Propuesta[];
  propuestaSel?: string; // abonoId elegido cuando hay varios candidatos
};

type RespTarjeta = { tarjeta?: boolean; parece_tarjeta?: boolean; motivo?: "concepto" | "monto" } | null;

// Lee la respuesta de conciliar_abono / conciliar_auto (migr. 100). Devuelve el
// parche de la fila si el depósito es (o parece) tarjeta; null si no.
function filaTarjeta(r: RespTarjeta): Partial<Ingreso> | null {
  if (r?.tarjeta)
    return {
      estado: "error",
      incluir: false,
      pareceTarjeta: "marcada",
      errorMsg: "Ya está marcado como pago de tarjeta — no entra a mantenimiento",
    };
  if (r?.parece_tarjeta)
    return {
      estado: "error",
      pareceTarjeta: r.motivo ?? "concepto",
      errorMsg:
        r.motivo === "monto"
          ? "Monto de tarjeta ($150–$600): ¿tarjeta o mantenimiento?"
          : "El concepto dice tarjeta: ¿tarjeta o mantenimiento?",
    };
  return null;
}

// Egreso (cargo) del estado de cuenta → gasto de la colonia (colonia_expenses).
// La categoría se auto-sugiere con expense_cat_map (semillas + aprendido, migr. 039).
type Egreso = {
  key: string;
  fecha: string;
  concepto: string;
  monto: number;
  hash: string;
  categoria: string | null; // preview del match (el servidor decide igual)
  incluir: boolean;
  dup: boolean;
  estado: "" | "ok" | "bandeja" | "dup" | "error";
  errorMsg?: string;
};

// Cobertura del banco: hasta qué fecha hay movimientos cargados (RPC cobertura_banco)
type Cobertura = {
  ultima_fecha: string | null;
  dias_atraso: number | null;
  pendientes_abonos: number;
  pendientes_cargos: number;
};

// Corte subido (bank_uploads): historial de estados de cuenta guardados
type Corte = {
  id: string;
  archivo: string | null;
  fecha_min: string | null;
  fecha_max: string | null;
  total_filas: number;
  nuevas: number;
  created_at: string;
};

const money = (n: number) =>
  new Intl.NumberFormat("es-MX", { style: "currency", currency: "MXN" }).format(n);

const fmtDia = (iso: string | null) =>
  iso
    ? new Date(`${iso.slice(0, 10)}T12:00:00`).toLocaleDateString("es-MX", {
        day: "numeric",
        month: "short",
      })
    : "—";

const normRef = (s: string) => s.toUpperCase().replace(/\s+/g, " ").trim();

// Extrae el número de casa del concepto del banco (los vecinos escriben C152,
// CASA 220, "mtto casa 184", o el número al final). Valida SIEMPRE contra las
// casas reales (todas de 3 dígitos, 100-258), así los números de cuenta/rastreo
// (10 díg.) y los códigos de banco (014, 002…) nunca cuelan.
//   conf 'alta'  = patrón explícito C###/CASA### → seguro para auto-conciliar.
//   conf 'media' = número de casa válido suelto en el texto → sugerencia a confirmar.
function extraerCasa(concepto: string, casasSet: Set<string>): { casa: string | null; conf: "alta" | "media" | null } {
  const limpio = String(concepto || "").toUpperCase().replace(/\d{4,}/g, " "); // quita cuentas/rastreo largos
  const valida = (n: string) => {
    const k = String(parseInt(n, 10));
    return casasSet.has(k) ? k : null;
  };
  const m = limpio.match(/\bCASA\s*(\d{1,3})\b/) || limpio.match(/\bC\s*(\d{1,3})\b/);
  if (m) {
    const k = valida(m[1]);
    if (k) return { casa: k, conf: "alta" };
  }
  let last: string | null = null;
  for (const n of limpio.match(/\b\d{1,3}\b/g) || []) {
    const k = valida(n);
    if (k) last = k;
  }
  if (last) return { casa: last, conf: "media" };
  return { casa: null, conf: null };
}

async function sha256(text: string): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(buf))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

const fmtFecha = (v: unknown): string => {
  if (v instanceof Date) {
    return `${v.getFullYear()}-${String(v.getMonth() + 1).padStart(2, "0")}-${String(
      v.getDate()
    ).padStart(2, "0")}`;
  }
  return String(v ?? "").slice(0, 10);
};

const toNum = (v: unknown): number => {
  if (typeof v === "number") return v;
  const n = parseFloat(String(v ?? "").replace(/[^0-9.-]/g, ""));
  return isNaN(n) ? 0 : n;
};

export default function ConciliacionPage() {
  const router = useRouter();
  const [ready, setReady] = useState(false);
  const [coloniaId, setColoniaId] = useState<string | null>(null);
  const [casas, setCasas] = useState<Record<string, string>>({}); // numero -> id
  const [refMap, setRefMap] = useState<Record<string, string>>({}); // refKey -> numero
  const [catMap, setCatMap] = useState<{ keyword: string; categoria: string }[]>([]);
  const [ingresos, setIngresos] = useState<Ingreso[]>([]);
  const [egresos, setEgresos] = useState<Egreso[]>([]);
  const [egresosBusy, setEgresosBusy] = useState(false);
  const [egresosResumen, setEgresosResumen] = useState<string | null>(null);
  const [fileMsg, setFileMsg] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [resumen, setResumen] = useState<string | null>(null);
  const [autoBusy, setAutoBusy] = useState(false);
  const [autoResumen, setAutoResumen] = useState<string | null>(null);
  // Corte: solo procesar movimientos DESDE esta fecha (evita re-contar lo histórico ya migrado).
  const [desde, setDesde] = useState("2026-07-01");
  const [cob, setCob] = useState<Cobertura | null>(null);
  const [cortes, setCortes] = useState<Corte[]>([]);

  const cargarMapas = useCallback(async () => {
    const { data: hs } = await supabaseBrowser.from("houses").select("id, numero");
    const casasDict: Record<string, string> = {};
    for (const h of (hs as unknown as { id: string; numero: string }[]) ?? [])
      casasDict[String(h.numero)] = h.id;
    setCasas(casasDict);

    // Mapa concepto→categoría de gastos (para el preview; el servidor re-decide igual)
    const { data: cm } = await supabaseBrowser
      .from("expense_cat_map")
      .select("keyword, categoria");
    const catList = (((cm as unknown as { keyword: string; categoria: string }[]) ?? []).slice()).sort(
      (a, b) => b.keyword.length - a.keyword.length
    );
    setCatMap(catList);

    const { data: rm } = await supabaseBrowser.from("bank_ref_map").select("ref_key, house_id");
    const idToNum: Record<string, string> = {};
    for (const [num, id] of Object.entries(casasDict)) idToNum[id] = num;
    const map: Record<string, string> = {};
    for (const r of (rm as unknown as { ref_key: string; house_id: string }[]) ?? [])
      if (idToNum[r.house_id]) map[r.ref_key] = idToNum[r.house_id];
    setRefMap(map);
    return { casasDict, refMapD: map, catList };
  }, []);

  // Cobertura: hasta qué fecha está cargado el banco + historial de cortes
  const cargarCobertura = useCallback(async () => {
    const { data } = await supabaseBrowser.rpc("cobertura_banco");
    if (data) setCob(data as unknown as Cobertura);
    const { data: ups } = await supabaseBrowser
      .from("bank_uploads")
      .select("id, archivo, fecha_min, fecha_max, total_filas, nuevas, created_at")
      .order("created_at", { ascending: false })
      .limit(8);
    setCortes((ups as unknown as Corte[]) ?? []);
  }, []);

  // Pendientes persistentes: filas del banco ya guardadas (bank_movs) que quedaron
  // sin resolver en visitas anteriores → se retoman sin volver a subir el Excel.
  const cargarStaged = useCallback(
    async (
      casasDict: Record<string, string>,
      refMapD: Record<string, string>,
      catList: { keyword: string; categoria: string }[]
    ) => {
      const { data } = await supabaseBrowser
        .from("bank_movs")
        .select("fecha, tipo, monto, concepto, banco_hash")
        .eq("estado", "pendiente")
        .order("fecha");
      const rows =
        (data as unknown as {
          fecha: string;
          tipo: string;
          monto: number;
          concepto: string;
          banco_hash: string;
        }[]) ?? [];
      if (rows.length === 0) return;
      const casasSet = new Set(Object.keys(casasDict));
      const ins: Ingreso[] = [];
      const egs: Egreso[] = [];
      for (const r of rows) {
        if (r.tipo === "cargo") {
          const up = r.concepto.toUpperCase();
          const cat = catList.find((m) => up.includes(m.keyword))?.categoria ?? null;
          egs.push({
            key: `s-${r.banco_hash.slice(0, 12)}`,
            fecha: r.fecha,
            concepto: r.concepto,
            monto: Number(r.monto),
            hash: r.banco_hash,
            categoria: cat,
            incluir: true,
            dup: false,
            estado: "",
          });
        } else {
          const refKey = normRef(r.concepto);
          const ext = extraerCasa(r.concepto, casasSet);
          const sugeridaNum = ext.casa ?? refMapD[refKey] ?? "";
          ins.push({
            key: `s-${r.banco_hash.slice(0, 12)}`,
            fecha: r.fecha,
            concepto: r.concepto,
            monto: Number(r.monto),
            refKey,
            hash: r.banco_hash,
            casa: sugeridaNum,
            sugerida: !!sugeridaNum,
            conf: ext.conf,
            incluir: true,
            dup: false,
            estado: "",
          });
        }
      }
      setIngresos(ins);
      setEgresos(egs);
      setFileMsg(
        `Retomando ${rows.length} movimientos pendientes de cortes anteriores ` +
          `(${ins.length} ingresos · ${egs.length} gastos). No hace falta volver a subir el Excel.`
      );
    },
    []
  );

  useEffect(() => {
    (async () => {
      const {
        data: { user },
      } = await supabaseBrowser.auth.getUser();
      if (!user) return router.replace("/login");
      const { data: prof } = await supabaseBrowser
        .from("profiles")
        .select("role, colonia_id, approval_status")
        .eq("id", user.id)
        .maybeSingle();
      const p = prof as unknown as {
        role: string;
        colonia_id: string | null;
        approval_status: string;
      } | null;
      if (!p || p.approval_status !== "aprobado") return router.replace("/esperando");
      if (p.role !== "admin" && p.role !== "comite") return router.replace("/dashboard");
      setColoniaId(p.colonia_id);
      const maps = await cargarMapas();
      await Promise.all([
        cargarCobertura(),
        cargarStaged(maps.casasDict, maps.refMapD, maps.catList),
      ]);
      setReady(true);
    })();
  }, [router, cargarMapas, cargarCobertura, cargarStaged]);

  async function onFile(file: File) {
    setFileMsg(null);
    setResumen(null);
    setIngresos([]);
    setEgresos([]);
    setEgresosResumen(null);
    try {
      const buf = await file.arrayBuffer();
      const wb = XLSX.read(buf, { cellDates: true });
      const ws = wb.Sheets[wb.SheetNames[0]];
      const rows = XLSX.utils.sheet_to_json<unknown[]>(ws, { header: 1, blankrows: false });

      // localizar fila de encabezado (contiene Abono y Cargo/Concepto)
      let hi = -1;
      for (let i = 0; i < Math.min(rows.length, 30); i++) {
        const cells = (rows[i] || []).map((c) => String(c ?? "").toLowerCase());
        if (cells.some((c) => c.includes("abono")) &&
            cells.some((c) => c.includes("cargo") || c.includes("concepto") || c.includes("referencia"))) {
          hi = i;
          break;
        }
      }
      if (hi < 0) {
        setFileMsg("No encontré las columnas del banco (Fecha · Concepto · Cargo · Abono · Saldo).");
        return;
      }
      const head = (rows[hi] as unknown[]).map((c) => String(c ?? "").toLowerCase());
      const col = (...names: string[]) =>
        head.findIndex((h) => names.some((n) => h.includes(n)));
      // "Día" a veces llega con el acento mal codificado ("DÃ­a") y col() no lo
      // encuentra → la fecha del banco es siempre la primera columna, úsala de respaldo.
      let iFecha = col("día", "dia", "fecha", "dã­a", "dÃ­a");
      if (iFecha < 0) iFecha = 0;
      const iConcepto = col("concepto", "referencia");
      const iAbono = col("abono");
      const iCargo = col("cargo");
      const iSaldo = col("saldo");

      // hashes ya importados (para marcar duplicados): abonos y gastos
      const [{ data: existentes }, { data: gastosExist }] = await Promise.all([
        supabaseBrowser.from("transactions").select("banco_hash").not("banco_hash", "is", null),
        supabaseBrowser.from("colonia_expenses").select("banco_hash").not("banco_hash", "is", null),
      ]);
      const yaImportados = new Set(
        ((existentes as unknown as { banco_hash: string }[]) ?? []).map((e) => e.banco_hash)
      );
      const gastosYa = new Set(
        ((gastosExist as unknown as { banco_hash: string }[]) ?? []).map((e) => e.banco_hash)
      );

      const casasSet = new Set(Object.keys(casas));
      const out: Ingreso[] = [];
      const outEg: Egreso[] = [];
      let saltadasPorFecha = 0;
      for (let i = hi + 1; i < rows.length; i++) {
        const r = rows[i] as unknown[];
        if (!r || r.length === 0) continue;
        const monto = toNum(r[iAbono]);
        const cargo = iCargo >= 0 ? toNum(r[iCargo]) : 0;
        if (monto <= 0 && cargo <= 0) continue;
        const concepto = String(r[iConcepto] ?? "").trim();
        const fecha = fmtFecha(r[iFecha]);
        // Corte: ignora movimientos anteriores a "desde" (histórico ya migrado)
        if (desde && fecha && fecha < desde) {
          saltadasPorFecha++;
          continue;
        }
        const saldo = iSaldo >= 0 ? toNum(r[iSaldo]) : 0;

        // ---- CARGO (egreso) → gasto de la colonia -------------------------
        if (cargo > 0) {
          const hash = await sha256(`${fecha}|${cargo}|${concepto}|${saldo}`);
          const dup = gastosYa.has(hash);
          // Preview de auto-categoría (keyword más larga gana, igual que el servidor)
          const up = concepto.toUpperCase();
          const cat = catMap.find((m) => up.includes(m.keyword))?.categoria ?? null;
          outEg.push({
            key: `e${i}-${hash.slice(0, 8)}`,
            fecha,
            concepto,
            monto: cargo,
            hash,
            categoria: cat,
            incluir: !dup,
            dup,
            estado: dup ? "dup" : "",
          });
          continue;
        }

        // ---- ABONO (ingreso) → conciliar a casa ---------------------------
        const refKey = normRef(concepto);
        const hash = await sha256(`${fecha}|${monto}|${concepto}|${saldo}`);
        // Casa: primero por el concepto del banco (C###/CASA###), luego el mapa aprendido.
        const ext = extraerCasa(concepto, casasSet);
        const sugeridaNum = ext.casa ?? refMap[refKey] ?? "";
        const dup = yaImportados.has(hash);
        out.push({
          key: `${i}-${hash.slice(0, 8)}`,
          fecha,
          concepto,
          monto,
          refKey,
          hash,
          casa: sugeridaNum,
          sugerida: !!sugeridaNum,
          conf: ext.conf,
          incluir: !dup,
          dup,
          estado: dup ? "dup" : "",
        });
      }
      if (out.length === 0 && outEg.length === 0) {
        setFileMsg(
          saltadasPorFecha > 0
            ? `No hay movimientos desde ${desde} (${saltadasPorFecha} anteriores ignorados por el corte).`
            : "No encontré movimientos (abonos ni cargos) en el archivo."
        );
        return;
      }
      setIngresos(out);
      setEgresos(outEg);

      // 💾 GUARDAR PRIMERO: el corte completo se persiste en bank_movs (idempotente
      // por hash) — aunque cierres la página, los pendientes se retoman después.
      let guardado = "";
      try {
        const filas = [
          ...out.map((o) => ({
            fecha: o.fecha,
            tipo: "abono",
            monto: o.monto,
            concepto: o.concepto,
            hash: o.hash,
          })),
          ...outEg.map((o) => ({
            fecha: o.fecha,
            tipo: "cargo",
            monto: o.monto,
            concepto: o.concepto,
            hash: o.hash,
          })),
        ];
        const { data: up, error: upErr } = await supabaseBrowser.rpc("subir_corte_banco", {
          p_archivo: file.name,
          p_filas: filas,
        });
        if (upErr) throw upErr;
        const u = up as {
          nuevas?: number;
          ya_estaban?: number;
          gastos_clasificados?: number;
          gastos_bandeja?: number;
          duplicados_exportacion?: number;
        } | null;
        // Migr. 101: la BD ya registró los cargos como gastos al guardar el corte
        // (conocidos clasificados; el resto a la bandeja de /gastos). Ya no hay que
        // apretar «Importar gastos».
        setEgresos(outEg.map((o) => (o.dup ? o : { ...o, estado: "ok", incluir: false })));
        const gCla = u?.gastos_clasificados ?? 0;
        const gBan = u?.gastos_bandeja ?? 0;
        const dExp = u?.duplicados_exportacion ?? 0;
        guardado =
          ` · 💾 corte guardado (${u?.nuevas ?? 0} filas nuevas)` +
          (gCla + gBan > 0
            ? ` · 🧾 ${gCla + gBan} gastos registrados (${gCla} clasificados · ${gBan} a la bandeja de Gastos)`
            : "") +
          (dExp > 0 ? ` · ${dExp} repetidos de otro archivo ignorados` : "");
        await cargarCobertura();
      } catch {
        guardado = " · ⚠️ no se pudo guardar el corte (la conciliación manual sigue funcionando)";
      }

      const nuevos = out.filter((o) => !o.dup).length;
      const conSug = out.filter((o) => o.sugerida && !o.dup).length;
      const egNuevos = outEg.filter((o) => !o.dup).length;
      const corte = saltadasPorFecha > 0 ? ` · ${saltadasPorFecha} anteriores a ${desde} ignorados` : "";
      setFileMsg(
        `${out.length} ingresos (${nuevos} nuevos · ${conSug} con casa sugerida) · ` +
          `${outEg.length} gastos (${egNuevos} nuevos)${corte}${guardado}.`
      );
    } catch (e) {
      setFileMsg("No pude leer el archivo. ¿Es el Excel del banco?");
      console.error(e);
    }
  }

  function setRow(key: string, patch: Partial<Ingreso>) {
    setIngresos((list) => list.map((r) => (r.key === key ? { ...r, ...patch } : r)));
  }

  function setEgRow(key: string, patch: Partial<Egreso>) {
    setEgresos((list) => list.map((r) => (r.key === key ? { ...r, ...patch } : r)));
  }

  // Descarta un movimiento del banco que nunca se va a conciliar (traspaso interno,
  // interés, etc.): sale de pendientes en bank_movs y de la lista.
  async function descartarMov(hash: string, lado: "ingreso" | "egreso") {
    await supabaseBrowser.rpc("descartar_mov_banco", { p_banco_hash: hash });
    if (lado === "ingreso") setIngresos((l) => l.filter((r) => r.hash !== hash));
    else setEgresos((l) => l.filter((r) => r.hash !== hash));
    await cargarCobertura();
  }

  // El pago de tarjetas de acceso corre APARTE del mantenimiento (card_requests,
  // migr. 088): un ingreso de $150/$300/$450/$600 (múltiplo de 150 ≤ $600; la
  // cuota es $750) es una tarjeta, no un abono. Marcarlo lo saca de "ingresos por
  // conciliar" y lo blinda contra ligarse por error a mantenimiento (doble conteo).
  async function marcarPagoTarjeta(hash: string) {
    const { error } = await supabaseBrowser.rpc("marcar_mov_tarjeta", {
      p_banco_hash: hash,
    });
    if (error) return setFileMsg(`No se pudo marcar como tarjeta: ${error.message}`);
    setIngresos((l) => l.filter((r) => r.hash !== hash));
    await cargarCobertura();
  }

  // Importa los CARGOS seleccionados como gastos de la colonia. Los recurrentes
  // conocidos (jardinería, alberca, basura…) se clasifican solos; el resto queda
  // en la bandeja "sin clasificar" de /dashboard/gastos para ponerles razón.
  async function importarGastos() {
    setEgresosBusy(true);
    setEgresosResumen(null);
    let auto = 0,
      bandeja = 0,
      dup = 0,
      err = 0;
    const updated = [...egresos];
    for (let i = 0; i < updated.length; i++) {
      const row = updated[i];
      if (!row.incluir || row.estado === "ok" || row.estado === "bandeja" || row.estado === "dup")
        continue;
      const { data, error } = await supabaseBrowser.rpc("importar_gasto_banco", {
        p_fecha: row.fecha || null,
        p_monto: row.monto,
        p_concepto: row.concepto,
        p_banco_hash: row.hash,
      });
      if (error) {
        err++;
        updated[i] = { ...row, estado: "error", errorMsg: error.message.replace(/^.*?:\s/, "") };
        continue;
      }
      const r = data as { ok?: boolean; dup?: boolean; categoria?: string; estado?: string } | null;
      if (r?.dup) {
        dup++;
        updated[i] = { ...row, estado: "dup", incluir: false };
      } else if (r?.estado === "clasificado") {
        auto++;
        updated[i] = { ...row, estado: "ok", incluir: false, categoria: r.categoria ?? row.categoria };
      } else {
        bandeja++;
        updated[i] = { ...row, estado: "bandeja", incluir: false, categoria: r?.categoria ?? row.categoria };
      }
    }
    setEgresos(updated);
    setEgresosBusy(false);
    setEgresosResumen(
      `Importados: ${auto + bandeja} (${auto} auto-clasificados · ${bandeja} a la bandeja) · ya importados: ${dup} · errores: ${err}.`
    );
    await cargarCobertura();
  }

  // Auto-conciliación: cruza cada fila del banco contra los comprobantes con OCR
  // (por clave de rastreo). Lo que cuadra se auto-aprueba y reconoce la casa solo;
  // lo demás queda para asignar a mano abajo.
  async function autoConciliar() {
    setAutoBusy(true);
    setAutoResumen(null);
    let auto = 0,
      porComprobante = 0,
      propuestos = 0,
      pendientes = 0,
      tarjetas = 0,
      dup = 0;
    const updated = [...ingresos];
    for (let i = 0; i < updated.length; i++) {
      const row = updated[i];
      if (!row.incluir || row.estado === "ok" || row.estado === "dup" || row.estado === "propuesta")
        continue;

      // 1) match por comprobante que subió el vecino (clave de rastreo). Aprueba SU abono.
      const { data, error } = await supabaseBrowser.rpc("conciliar_auto", {
        p_banco_hash: row.hash,
        p_banco_concepto: row.concepto,
        p_monto: row.monto,
        p_fecha: row.fecha || null,
      });
      const r = data as ({ dup?: boolean; matched?: boolean; casa?: string } & RespTarjeta) | null;
      if (!error && r?.dup) {
        dup++;
        updated[i] = { ...row, estado: "dup", incluir: false };
        continue;
      }
      const t1 = !error ? filaTarjeta(r) : null;
      if (t1) {
        tarjetas++;
        updated[i] = { ...row, ...t1 };
        continue;
      }
      if (!error && r?.matched) {
        porComprobante++;
        updated[i] = { ...row, estado: "ok", incluir: false, casa: r.casa ?? row.casa, sugerida: false };
        continue;
      }

      // 2) sin comprobante: si el concepto del banco identifica la casa con alta
      //    confianza (C###/CASA###), crea y aprueba el abono para esa casa.
      const casaId = casas[row.casa.trim()];
      if (row.conf === "alta" && casaId) {
        const { error: e2, data: d2 } = await supabaseBrowser.rpc("conciliar_abono", {
          p_house_id: casaId,
          p_monto: row.monto,
          p_concepto: `Pago banco ${row.fecha} · ${row.concepto}`.slice(0, 200),
          p_banco_hash: row.hash,
          p_ref_key: row.refKey,
          p_fecha: row.fecha || null,
        });
        const t2 = !e2 ? filaTarjeta(d2 as RespTarjeta) : null;
        if (t2) {
          // NO cae al paso 3: proponer un comprobante de mantenimiento es justo el error.
          tarjetas++;
          updated[i] = { ...row, ...t2 };
          continue;
        }
        if (!e2 && !(d2 as { dup?: boolean })?.dup) {
          auto++;
          updated[i] = { ...row, estado: "ok", incluir: false };
          continue;
        }
      }

      // 3) respaldo por MONTO + FECHA: busca comprobantes de vecinos que cuadren.
      //    NO se aplica solo — queda como propuesta para que el comité apruebe.
      const { data: dSug } = await supabaseBrowser.rpc("sugerir_abono", {
        p_monto: row.monto,
        p_fecha: row.fecha || null,
        p_banco_hash: row.hash,
      });
      const sug = dSug as {
        dup?: boolean;
        candidatos?: {
          abono_id: string;
          casa: string;
          comprobante_url: string | null;
          fecha_ocr: string | null;
        }[];
      } | null;
      if (sug?.dup) {
        dup++;
        updated[i] = { ...row, estado: "dup", incluir: false };
        continue;
      }
      const cands = sug?.candidatos ?? [];
      if (cands.length > 0) {
        propuestos++;
        const propuestas: Propuesta[] = cands.map((c) => ({
          abonoId: c.abono_id,
          casa: c.casa,
          comprobanteUrl: c.comprobante_url,
          fechaOcr: c.fecha_ocr,
        }));
        updated[i] = {
          ...row,
          estado: "propuesta",
          incluir: false,
          propuestas,
          propuestaSel: propuestas[0].abonoId,
          casa: propuestas[0].casa,
        };
        continue;
      }

      // 4) casa media/dudosa → queda pre-llenada para que el comité confirme
      pendientes++;
    }
    setIngresos(updated);
    setAutoBusy(false);
    setAutoResumen(
      `Auto-conciliados: ${auto + porComprobante} (${porComprobante} por comprobante, ${auto} por concepto) · ` +
        `propuestas por monto+fecha: ${propuestos} · por confirmar a mano: ${pendientes} · ` +
        `parecen tarjeta (decide 🎫 o mantenimiento): ${tarjetas} · ya importados: ${dup}.`
    );
    await cargarMapas();
    await cargarCobertura();
  }

  // Aprueba una propuesta monto+fecha: liga la fila del banco al abono del vecino.
  async function aprobarPropuesta(key: string) {
    const row = ingresos.find((r) => r.key === key);
    if (!row || row.estado !== "propuesta") return;
    const abonoId = row.propuestaSel ?? row.propuestas?.[0]?.abonoId;
    if (!abonoId) return;
    setRow(key, { errorMsg: undefined });
    const { data, error } = await supabaseBrowser.rpc("conciliar_confirmar", {
      p_abono_id: abonoId,
      p_banco_hash: row.hash,
      p_fecha: row.fecha || null,
    });
    if (error) {
      setRow(key, { estado: "error", errorMsg: error.message.replace(/^.*?:\s/, "") });
      return;
    }
    const r = data as { ok?: boolean; dup?: boolean; casa?: string } | null;
    if (r?.dup) {
      setRow(key, { estado: "dup", incluir: false, propuestas: undefined });
    } else {
      setRow(key, {
        estado: "ok",
        incluir: false,
        casa: r?.casa ?? row.casa,
        propuestas: undefined,
      });
    }
    await cargarMapas();
  }

  // Descarta las propuestas → la fila vuelve a "asignar a mano".
  function descartarPropuesta(key: string) {
    setRow(key, { estado: "", incluir: true, propuestas: undefined, propuestaSel: undefined });
  }

  async function conciliar() {
    setBusy(true);
    setResumen(null);
    let ok = 0,
      dup = 0,
      err = 0,
      sinCasa = 0;
    const updated = [...ingresos];
    for (let i = 0; i < updated.length; i++) {
      const row = updated[i];
      if (!row.incluir || row.estado === "ok") continue;
      const casaId = casas[row.casa.trim()];
      if (!row.casa.trim() || !casaId) {
        sinCasa++;
        updated[i] = { ...row, estado: "error", errorMsg: "Casa inválida" };
        continue;
      }
      const { data, error } = await supabaseBrowser.rpc("conciliar_abono", {
        p_house_id: casaId,
        p_monto: row.monto,
        p_concepto: `Pago banco ${row.fecha} · ${row.concepto}`.slice(0, 200),
        p_banco_hash: row.hash,
        p_ref_key: row.refKey,
        p_fecha: row.fecha || null,
        p_es_mantenimiento: !!row.forzarMtto,
      });
      const t = !error ? filaTarjeta(data as RespTarjeta) : null;
      if (error) {
        err++;
        updated[i] = { ...row, estado: "error", errorMsg: error.message.replace(/^.*?:\s/, "") };
      } else if (t) {
        err++;
        updated[i] = { ...row, ...t };
      } else if ((data as { dup?: boolean })?.dup) {
        dup++;
        updated[i] = { ...row, estado: "dup", incluir: false };
      } else {
        ok++;
        updated[i] = { ...row, estado: "ok", incluir: false };
      }
    }
    setIngresos(updated);
    setBusy(false);
    setResumen(
      `Conciliados: ${ok} · ya importados: ${dup} · sin casa válida: ${sinCasa} · errores: ${err}.`
    );
    await cargarMapas();
    await cargarCobertura();
  }

  if (!ready)
    return (
      <main className="flex-1 flex items-center justify-center text-slate-400">Cargando…</main>
    );

  const seleccion = ingresos.filter((r) => r.incluir && r.estado !== "ok");
  const totalSel = seleccion.reduce((s, r) => s + r.monto, 0);
  const egSeleccion = egresos.filter((r) => r.incluir && r.estado !== "ok" && r.estado !== "bandeja");
  const egTotalSel = egSeleccion.reduce((s, r) => s + r.monto, 0);

  return (
    <main className="flex-1 bg-gradient-to-b from-brand-50 via-white to-sky-50">
      <div className="w-full max-w-md mx-auto px-5 py-6 flex flex-col">
        <div className="flex items-center justify-between">
          <button
            onClick={() => router.push("/dashboard/comite")}
            className="text-sm text-slate-500 hover:text-slate-700"
          >
            ← Volver
          </button>
          <Image src="/brand/vecinity-logo.svg" alt="Vecinity" width={120} height={34} priority />
        </div>

        <h1 className="text-2xl font-bold text-slate-800 mt-4">Conciliación bancaria</h1>
        <p className="text-sm text-slate-500">
          Sube el estado de cuenta del banco (Excel): los abonos se concilian a su casa y los
          cargos entran como gastos de la colonia.
        </p>

        {/* Cobertura: hasta qué día está cargado el banco */}
        {cob && (() => {
          const alDia = cob.dias_atraso !== null && cob.dias_atraso <= 1;
          const pend = cob.pendientes_abonos + cob.pendientes_cargos;
          return (
            <section
              className={`mt-4 rounded-2xl p-4 ring-1 ${
                cob.ultima_fecha === null
                  ? "bg-slate-50 ring-slate-200"
                  : alDia
                  ? "bg-emerald-50 ring-emerald-200"
                  : "bg-amber-50 ring-amber-200"
              }`}
            >
              {cob.ultima_fecha === null ? (
                <p className="text-sm font-semibold text-slate-600">
                  🏦 Aún no hay movimientos del banco cargados. Sube tu primer corte abajo.
                </p>
              ) : (
                <>
                  <div className="flex items-center justify-between gap-2">
                    <p className="text-sm font-semibold text-slate-700">
                      🏦 Banco cargado hasta el{" "}
                      <span className="font-extrabold">{fmtDia(cob.ultima_fecha)}</span>
                    </p>
                    {alDia ? (
                      <span className="text-[11px] font-bold text-emerald-700 bg-emerald-100 rounded-full px-2.5 py-1">
                        ✓ al día
                      </span>
                    ) : (
                      <span className="text-[11px] font-bold text-amber-800 bg-amber-100 rounded-full px-2.5 py-1">
                        faltan {cob.dias_atraso} días
                      </span>
                    )}
                  </div>
                  {!alDia && (
                    <p className="text-xs text-amber-800 mt-1">
                      ⬆️ Sube un corte más reciente para ponerte al día.
                    </p>
                  )}
                  {pend > 0 && (
                    <p className="text-xs text-slate-600 mt-1">
                      {pend} movimientos guardados sin resolver ({cob.pendientes_abonos} ingresos ·{" "}
                      {cob.pendientes_cargos} gastos) — están en la lista de abajo.
                    </p>
                  )}
                </>
              )}
              {cortes.length > 0 && (
                <details className="mt-2">
                  <summary className="text-xs font-semibold text-slate-500 cursor-pointer select-none">
                    Cortes subidos ({cortes.length})
                  </summary>
                  <div className="mt-2 overflow-x-auto">
                    <table className="w-full text-[11px] text-slate-600">
                      <thead>
                        <tr className="text-left text-slate-400">
                          <th className="pr-2 pb-1 font-semibold">Subido</th>
                          <th className="pr-2 pb-1 font-semibold">Cubre</th>
                          <th className="pr-2 pb-1 font-semibold text-right">Filas</th>
                          <th className="pb-1 font-semibold text-right">Nuevas</th>
                        </tr>
                      </thead>
                      <tbody>
                        {cortes.map((c) => (
                          <tr key={c.id} className="border-t border-slate-200/60">
                            <td className="pr-2 py-1">
                              {fmtDia(c.created_at)}
                              {c.archivo && (
                                <span className="block text-slate-400 truncate max-w-[120px]" title={c.archivo}>
                                  {c.archivo}
                                </span>
                              )}
                            </td>
                            <td className="pr-2 py-1 whitespace-nowrap">
                              {fmtDia(c.fecha_min)} – {fmtDia(c.fecha_max)}
                            </td>
                            <td className="pr-2 py-1 text-right">{c.total_filas}</td>
                            <td className="py-1 text-right font-semibold">{c.nuevas}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                </details>
              )}
            </section>
          );
        })()}

        {/* Subir archivo */}
        <section className="mt-4 bg-white rounded-2xl ring-1 ring-slate-100 p-4">
          <label className="text-sm font-semibold text-slate-700">
            Estado de cuenta (.xlsx)
            <input
              type="file"
              accept=".xlsx,.xls"
              onChange={(e) => e.target.files?.[0] && onFile(e.target.files[0])}
              className="mt-2 w-full text-sm text-slate-600 file:mr-2 file:rounded-lg file:border-0 file:bg-brand-50 file:text-brand-700 file:px-3 file:py-2 file:font-semibold"
            />
          </label>
          <label className="mt-3 block text-xs text-slate-500">
            Procesar solo movimientos desde
            <input
              type="date"
              value={desde}
              onChange={(e) => setDesde(e.target.value)}
              className="mt-1 w-full rounded-lg ring-1 ring-slate-200 px-3 py-2 text-sm text-slate-800 outline-none focus:ring-2 focus:ring-brand-300"
            />
            <span className="block mt-1 text-[11px] text-slate-400">
              Ignora lo anterior (ya está en el sistema por la migración). Evita doble conteo.
            </span>
          </label>
          {fileMsg && <p className="text-xs text-slate-600 mt-2">{fileMsg}</p>}
        </section>

        {ingresos.length > 0 && (
          <>
            {/* Auto-conciliación por comprobante (OCR) */}
            <section className="mt-3 bg-purple-50 ring-1 ring-purple-100 rounded-2xl p-4">
              <p className="text-sm font-semibold text-slate-700">✨ Auto-conciliar</p>
              <p className="text-xs text-slate-500 mt-0.5">
                Identifica la casa por el concepto del banco (C152, casa 220…) y por los
                comprobantes que subieron los vecinos. Lo seguro se aprueba solo; las casas
                sugeridas quedan pre-llenadas abajo para que las confirmes.
              </p>
              <button
                onClick={autoConciliar}
                disabled={autoBusy}
                className="mt-2 rounded-xl bg-nexia text-white text-sm font-semibold px-4 py-2 hover:opacity-90 disabled:opacity-40"
              >
                {autoBusy ? "Conciliando…" : "Auto-conciliar"}
              </button>
              {autoResumen && <p className="text-xs text-slate-600 mt-2">{autoResumen}</p>}
            </section>

            {/* Acción */}
            <div className="mt-4 sticky top-2 z-10 bg-gradient-to-br from-brand-500 to-emerald-600 text-white rounded-2xl p-4 shadow-lg">
              <div className="flex items-center justify-between">
                <div>
                  <p className="text-white/80 text-xs">Seleccionados</p>
                  <p className="text-xl font-extrabold">
                    {seleccion.length} · {money(totalSel)}
                  </p>
                </div>
                <button
                  onClick={conciliar}
                  disabled={busy || seleccion.length === 0}
                  className="rounded-xl bg-white/20 hover:bg-white/30 px-4 py-2.5 text-sm font-bold disabled:opacity-40"
                >
                  {busy ? "Conciliando…" : "Conciliar seleccionados"}
                </button>
              </div>
              {resumen && <p className="text-xs text-white/90 mt-2">{resumen}</p>}
            </div>

            {/* Lista de ingresos */}
            <section className="mt-4 mb-6">
              <ul className="flex flex-col gap-2">
                {ingresos.map((r) => (
                  <li
                    key={r.key}
                    className={`rounded-2xl p-3 ring-1 ${
                      r.estado === "ok"
                        ? "bg-emerald-50 ring-emerald-200"
                        : r.estado === "dup"
                        ? "bg-slate-50 ring-slate-200 opacity-70"
                        : r.estado === "error"
                        ? "bg-red-50 ring-red-200"
                        : r.estado === "propuesta"
                        ? "bg-amber-50 ring-amber-200"
                        : "bg-white ring-slate-100"
                    }`}
                  >
                    <div className="flex items-start gap-2">
                      <input
                        type="checkbox"
                        checked={r.incluir}
                        disabled={r.estado === "ok" || r.estado === "dup"}
                        onChange={(e) => setRow(r.key, { incluir: e.target.checked })}
                        className="mt-1 w-4 h-4 accent-brand-500"
                      />
                      <div className="min-w-0 flex-1">
                        <div className="flex items-center justify-between gap-2">
                          <p className="text-xs text-slate-500">{r.fecha}</p>
                          <p className="font-bold text-slate-800">{money(r.monto)}</p>
                        </div>
                        <p className="text-sm text-slate-700 truncate" title={r.concepto}>
                          {r.concepto}
                        </p>
                        <div className="flex items-center gap-2 mt-2">
                          <span className="text-xs text-slate-500">Casa</span>
                          <input
                            value={r.casa}
                            onChange={(e) => setRow(r.key, { casa: e.target.value })}
                            disabled={r.estado === "ok" || r.estado === "dup" || r.estado === "propuesta"}
                            placeholder="N°"
                            className="w-20 rounded-lg ring-1 ring-slate-200 px-2 py-1 text-sm text-slate-800 outline-none focus:ring-2 focus:ring-brand-300"
                          />
                          {r.sugerida && r.estado === "" && (
                            <span className="text-[10px] font-semibold text-brand-600 bg-brand-50 rounded-full px-2 py-0.5">
                              sugerida
                            </span>
                          )}
                          {r.estado === "propuesta" && (
                            <span className="text-[10px] font-semibold text-amber-700 bg-amber-100 rounded-full px-2 py-0.5">
                              propuesta · monto+fecha
                            </span>
                          )}
                          {r.estado === "ok" && (
                            <span className="text-[10px] font-semibold text-emerald-700">✓ conciliado</span>
                          )}
                          {r.estado === "dup" && (
                            <span className="text-[10px] font-semibold text-slate-500">ya importado</span>
                          )}
                          {r.estado === "error" && (
                            <span className="text-[10px] font-semibold text-red-600">{r.errorMsg}</span>
                          )}
                          {r.forzarMtto && r.estado === "" && (
                            <span className="text-[10px] font-semibold text-emerald-700 bg-emerald-50 rounded-full px-2 py-0.5">
                              confirmado: mantenimiento
                            </span>
                          )}
                          {r.estado === "error" &&
                            (r.pareceTarjeta === "concepto" || r.pareceTarjeta === "monto") && (
                              <button
                                onClick={() =>
                                  setRow(r.key, { forzarMtto: true, estado: "", errorMsg: undefined, incluir: true })
                                }
                                className="text-[10px] font-semibold text-slate-600 bg-slate-100 rounded-full px-2 py-0.5 hover:bg-slate-200"
                                title="Sí es mantenimiento (p.ej. convenio semanal). Queda seleccionado: luego «Conciliar seleccionados»."
                              >
                                es mantenimiento
                              </button>
                            )}
                          {(r.estado === "" || r.estado === "error") &&
                            r.pareceTarjeta !== "marcada" &&
                            ((r.monto > 0 && r.monto <= 600 && r.monto % 150 === 0) || !!r.pareceTarjeta) && (
                              <button
                                onClick={() => marcarPagoTarjeta(r.hash)}
                                className="ml-auto text-[10px] font-semibold text-brand-600 bg-brand-50 rounded-full px-2 py-0.5 hover:bg-brand-100"
                                title="Es el pago de una tarjeta de acceso (no mantenimiento). Lo saca de aquí y evita contarlo doble."
                              >
                                🎫 pago de tarjeta
                              </button>
                            )}
                          {(r.estado === "" || r.estado === "error") && (
                            <button
                              onClick={() => descartarMov(r.hash, "ingreso")}
                              className={`text-[10px] text-slate-400 underline hover:text-slate-600 ${
                                r.monto > 0 && r.monto <= 600 && r.monto % 150 === 0 ? "" : "ml-auto"
                              }`}
                              title="No es un pago de vecino (traspaso, interés…) — sácalo de pendientes"
                            >
                              descartar
                            </button>
                          )}
                        </div>

                        {/* Propuesta por monto+fecha: comprobante del vecino que cuadra */}
                        {r.estado === "propuesta" && r.propuestas && (
                          <div className="mt-2 rounded-xl bg-white ring-1 ring-amber-200 p-2">
                            <p className="text-[11px] text-amber-800 font-semibold">
                              Coincide con {r.propuestas.length === 1 ? "un comprobante" : `${r.propuestas.length} comprobantes`} de vecino
                            </p>
                            {r.propuestas.length > 1 && (
                              <select
                                value={r.propuestaSel}
                                onChange={(e) => setRow(r.key, { propuestaSel: e.target.value, casa: r.propuestas!.find((p) => p.abonoId === e.target.value)?.casa ?? r.casa })}
                                className="mt-1 w-full rounded-lg ring-1 ring-amber-200 px-2 py-1 text-sm text-slate-800 outline-none focus:ring-2 focus:ring-amber-300"
                              >
                                {r.propuestas.map((p) => (
                                  <option key={p.abonoId} value={p.abonoId}>
                                    Casa {p.casa}{p.fechaOcr ? ` · ${p.fechaOcr}` : ""}
                                  </option>
                                ))}
                              </select>
                            )}
                            {(() => {
                              const sel = r.propuestas!.find((p) => p.abonoId === r.propuestaSel) ?? r.propuestas![0];
                              return (
                                <div className="mt-2 flex items-center gap-2">
                                  {sel.comprobanteUrl ? (
                                    <a href={sel.comprobanteUrl} target="_blank" rel="noopener noreferrer" className="shrink-0">
                                      {/* comprobante del vecino — Storage remoto, sin config next/image */}
                                      {/* eslint-disable-next-line @next/next/no-img-element */}
                                      <img
                                        src={sel.comprobanteUrl}
                                        alt="Comprobante"
                                        className="w-12 h-12 rounded-lg object-cover ring-1 ring-amber-200"
                                      />
                                    </a>
                                  ) : (
                                    <span className="w-12 h-12 rounded-lg bg-amber-100 grid place-items-center text-amber-500 text-lg shrink-0">🧾</span>
                                  )}
                                  <div className="min-w-0 flex-1">
                                    <p className="text-xs text-slate-600">
                                      Casa <span className="font-bold">{sel.casa}</span>
                                      {sel.fechaOcr ? ` · comprobante ${sel.fechaOcr}` : ""}
                                    </p>
                                  </div>
                                </div>
                              );
                            })()}
                            <div className="mt-2 flex items-center gap-2">
                              <button
                                onClick={() => aprobarPropuesta(r.key)}
                                className="press rounded-lg bg-emerald-600 text-white text-xs font-semibold px-3 py-1.5 hover:opacity-90"
                              >
                                Aprobar
                              </button>
                              <button
                                onClick={() => descartarPropuesta(r.key)}
                                className="rounded-lg bg-slate-100 text-slate-600 text-xs font-semibold px-3 py-1.5 hover:bg-slate-200"
                              >
                                Descartar
                              </button>
                            </div>
                          </div>
                        )}
                      </div>
                    </div>
                  </li>
                ))}
              </ul>
            </section>
          </>
        )}

        {/* ============ EGRESOS (gastos de la colonia) ============ */}
        {egresos.length > 0 && (
          <>
            <h2 className="mt-6 text-lg font-bold text-slate-800">Gastos (cargos del banco)</h2>
            <p className="text-xs text-slate-500">
              Los recurrentes conocidos (jardinería, alberca, basura…) se clasifican solos.
              El resto queda en la bandeja de{" "}
              <button
                onClick={() => router.push("/dashboard/gastos")}
                className="underline font-semibold text-brand-600"
              >
                Gastos
              </button>{" "}
              para ponerles razón y proyecto.
            </p>

            <div className="mt-3 bg-gradient-to-br from-slate-700 to-slate-900 text-white rounded-2xl p-4 shadow-lg">
              <div className="flex items-center justify-between">
                <div>
                  <p className="text-white/70 text-xs">Seleccionados</p>
                  <p className="text-xl font-extrabold">
                    {egSeleccion.length} · {money(egTotalSel)}
                  </p>
                </div>
                <button
                  onClick={importarGastos}
                  disabled={egresosBusy || egSeleccion.length === 0}
                  className="rounded-xl bg-white/20 hover:bg-white/30 px-4 py-2.5 text-sm font-bold disabled:opacity-40"
                >
                  {egresosBusy ? "Importando…" : "Importar gastos"}
                </button>
              </div>
              {egresosResumen && <p className="text-xs text-white/90 mt-2">{egresosResumen}</p>}
            </div>

            <section className="mt-3 mb-6">
              <ul className="flex flex-col gap-2">
                {egresos.map((r) => (
                  <li
                    key={r.key}
                    className={`rounded-2xl p-3 ring-1 ${
                      r.estado === "ok"
                        ? "bg-emerald-50 ring-emerald-200"
                        : r.estado === "bandeja"
                        ? "bg-amber-50 ring-amber-200"
                        : r.estado === "dup"
                        ? "bg-slate-50 ring-slate-200 opacity-70"
                        : r.estado === "error"
                        ? "bg-red-50 ring-red-200"
                        : "bg-white ring-slate-100"
                    }`}
                  >
                    <div className="flex items-start gap-2">
                      <input
                        type="checkbox"
                        checked={r.incluir}
                        disabled={r.estado === "ok" || r.estado === "dup" || r.estado === "bandeja"}
                        onChange={(e) => setEgRow(r.key, { incluir: e.target.checked })}
                        className="mt-1 w-4 h-4 accent-brand-500"
                      />
                      <div className="min-w-0 flex-1">
                        <div className="flex items-center justify-between gap-2">
                          <p className="text-xs text-slate-500">{r.fecha}</p>
                          <p className="font-bold text-slate-800">−{money(r.monto)}</p>
                        </div>
                        <p className="text-sm text-slate-700 truncate" title={r.concepto}>
                          {r.concepto}
                        </p>
                        <div className="flex items-center gap-2 mt-1.5 flex-wrap">
                          {r.categoria ? (
                            <span className="text-[10px] font-semibold text-emerald-700 bg-emerald-50 rounded-full px-2 py-0.5">
                              → {r.categoria} (auto)
                            </span>
                          ) : (
                            <span className="text-[10px] font-semibold text-amber-700 bg-amber-100 rounded-full px-2 py-0.5">
                              → a bandeja (sin clasificar)
                            </span>
                          )}
                          {r.estado === "ok" && (
                            <span className="text-[10px] font-semibold text-emerald-700">✓ importado</span>
                          )}
                          {r.estado === "bandeja" && (
                            <span className="text-[10px] font-semibold text-amber-700">✓ en bandeja</span>
                          )}
                          {r.estado === "dup" && (
                            <span className="text-[10px] font-semibold text-slate-500">ya importado</span>
                          )}
                          {r.estado === "error" && (
                            <span className="text-[10px] font-semibold text-red-600">{r.errorMsg}</span>
                          )}
                          {(r.estado === "" || r.estado === "error") && (
                            <button
                              onClick={() => descartarMov(r.hash, "egreso")}
                              className="ml-auto text-[10px] text-slate-400 underline hover:text-slate-600"
                              title="No es un gasto real de la colonia — sácalo de pendientes"
                            >
                              descartar
                            </button>
                          )}
                        </div>
                      </div>
                    </div>
                  </li>
                ))}
              </ul>
            </section>
          </>
        )}
      </div>
    </main>
  );
}
