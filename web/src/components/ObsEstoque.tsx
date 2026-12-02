"use client";
import { useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";

const MAX = 1000;
const dataHora = (d: string) => new Date(d).toLocaleString("pt-BR", { day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit", timeZone: "America/Sao_Paulo" }).replace(",", "");

// Obs. do estoque (salvar_obs_estoque): operador, líder ou admin escrevem de Em produção até antes de encerrar.
// Salvar não muda a etapa (o modal continua aberto). Os outros só leem.
export function ObsEstoque({ id, texto, por, em, podeEditar }: { id: number; texto: string | null; por?: string | null; em?: string | null; podeEditar: boolean }) {
  const router = useRouter();
  const [valor, setValor] = useState(texto ?? "");
  const [estado, setEstado] = useState<"" | "salvando" | "salvo">("");
  const [erro, setErro] = useState("");
  const timer = useRef<ReturnType<typeof setTimeout>>();
  const editado = useRef(false);
  // Atualização vinda do servidor: só troca o texto se a pessoa não estiver editando.
  useEffect(() => { if (!editado.current) setValor(texto ?? ""); }, [texto]);
  useEffect(() => () => clearTimeout(timer.current), []);

  const rodape = (por || em) && texto ? <p className="text-xs text-slate-500">{[por && `por ${por}`, em && `em ${dataHora(em)}`].filter(Boolean).join(" ")}</p> : null;
  if (!podeEditar) return <><p className="whitespace-pre-line">{texto}</p>{rodape}</>;

  async function salvar() {
    if (estado === "salvando") return;
    setEstado("salvando"); setErro("");
    const { error } = await rpcSeguro("salvar_obs_estoque", { p_solicitacao: id, p_texto: valor });
    if (error) { setEstado(""); return setErro(error.message); }
    editado.current = false;
    setEstado("salvo");
    clearTimeout(timer.current);
    timer.current = setTimeout(() => setEstado(""), 2000);
    router.refresh();
  }
  const mudou = valor.trim() !== (texto ?? "").trim();
  return (
    <div className="space-y-1.5">
      <textarea className="campo min-h-20 text-sm" rows={3} maxLength={MAX} value={valor}
        placeholder="Algo que o estoque queira registrar sobre a separação..."
        onChange={(e) => { editado.current = true; setValor(e.target.value); setEstado(""); }} />
      <div className="flex items-center justify-between gap-2">
        <span className={`text-xs tabular-nums ${valor.length >= MAX ? "text-marca-700" : "text-slate-400"}`}>{valor.length}/{MAX}</span>
        <button type="button" className="btn px-3 py-1 text-sm" disabled={estado === "salvando" || (!mudou && estado !== "salvo")} onClick={salvar}>
          {estado === "salvando" ? "Salvando..." : estado === "salvo" ? "Salvo" : "Salvar"}
        </button>
      </div>
      {erro && <p className="text-xs text-marca-700" role="alert">{erro}</p>}
      {rodape}
    </div>
  );
}
