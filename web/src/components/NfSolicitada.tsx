"use client";
import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";

const fuso = { timeZone: "America/Sao_Paulo" } as const;
const dia = (iso: string) => new Date(iso).toLocaleDateString("pt-BR", { ...fuso, day: "2-digit", month: "2-digit" });
const diaHora = (iso: string) => `${dia(iso)} ${new Date(iso).toLocaleTimeString("pt-BR", { ...fuso, hour: "2-digit", minute: "2-digit" })}`;

type Props = { id: number; valor: boolean; por?: string | null; em?: string | null; podeMarcar: boolean };

// Marca/desmarca "NF solicitada" (marcar_nf_solicitada) na hora (otimista, volta se der erro). Não muda a etapa.
function useNfSolicitada({ id, valor }: Props) {
  const router = useRouter();
  const [atual, setAtual] = useState(valor);
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");
  useEffect(() => { if (!ocupado) setAtual(valor); }, [valor]); // eslint-disable-line react-hooks/exhaustive-deps
  async function alternar(novo = !atual) {
    if (ocupado || novo === atual) return;
    setOcupado(true); setErro(""); setAtual(novo);
    const { error } = await rpcSeguro("marcar_nf_solicitada", { p_solicitacao: id, p_valor: novo });
    setOcupado(false);
    if (error) { setAtual(!novo); return setErro(error.message); }
    router.refresh();
  }
  return { atual, ocupado, erro, alternar };
}

// Selo no card recolhido: âmbar "NF a solicitar" ou verde "NF solicitada dd/mm". Clicável para quem pode marcar.
export function SeloNfSolicitada(p: Props) {
  const { atual, ocupado, erro, alternar } = useNfSolicitada(p);
  const texto = atual ? `NF solicitada${p.em && p.valor ? ` ${dia(p.em)}` : ""}` : "NF a solicitar";
  const cor = atual ? "bg-emerald-100 text-emerald-800" : "bg-amber-100 text-amber-900";
  const base = `rounded-full px-2.5 py-0.5 text-xs font-semibold transition-colors duration-200 motion-reduce:transition-none ${cor}`;
  if (!p.podeMarcar) return <span className={base}>{texto}</span>;
  return (
    <span className="inline-flex items-center gap-1" onClick={(e) => e.stopPropagation()} onKeyDown={(e) => e.stopPropagation()}>
      <button type="button" className={`${base} hover:brightness-95 disabled:opacity-60`} disabled={ocupado} onClick={() => alternar()}
        title={atual ? "Clique para desmarcar NF solicitada" : "Clique para marcar NF solicitada"} aria-pressed={atual}>{texto}</button>
      {erro && <span className="text-xs text-marca-700" role="alert">{erro}</span>}
    </span>
  );
}

// Caixinha no bloco "NF" do modal, com "por X em dd/mm hh:mm".
export function CaixaNfSolicitada(p: Props) {
  const { atual, ocupado, erro, alternar } = useNfSolicitada(p);
  return (
    <div className="space-y-0.5">
      <label className={`inline-flex items-center gap-2 ${p.podeMarcar ? "cursor-pointer" : ""}`}>
        <input type="checkbox" className="h-4 w-4 accent-emerald-600" checked={atual} disabled={!p.podeMarcar || ocupado} onChange={(e) => alternar(e.target.checked)} />
        <span className="font-medium">NF solicitada</span>
      </label>
      {atual && p.valor && (p.por || p.em) && <p className="text-xs text-slate-600">{[p.por && `por ${p.por}`, p.em && `em ${diaHora(p.em)}`].filter(Boolean).join(" ")}</p>}
      {erro && <p className="text-xs text-marca-700" role="alert">{erro}</p>}
    </div>
  );
}
