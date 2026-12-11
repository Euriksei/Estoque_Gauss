"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { avisarEAtualizar } from "@/lib/etapa";

// Em transporte (envio já despachado, estoque já debitado): o líder de estoque ou o admin confirma que chegou
// (concluir_transporte). Vai para Concluídas, ou para Encerradas parcialmente se o envio foi parcial.
export function ConcluirTransporte({ id, parcial }: { id: number; parcial: boolean }) {
  const router = useRouter();
  const [aberto, setAberto] = useState(false);
  const [obs, setObs] = useState("");
  const [enviando, setEnviando] = useState(false);
  const [erro, setErro] = useState("");
  const destino = parcial ? "Encerradas parcialmente" : "Concluídas";

  async function concluir() {
    if (enviando) return;
    setErro(""); setEnviando(true);
    const { data, error } = await rpcSeguro("concluir_transporte", { p_solicitacao: id, p_observacao: obs.trim() || null });
    setEnviando(false);
    if (error) return setErro(error.message);
    setAberto(false);
    avisarEAtualizar(`Solicitação #${id} foi para ${data === "encerrada_parcial" ? "Encerradas parcialmente" : data === "atendida" ? "Concluídas" : destino} (transporte concluído)`, () => router.refresh());
  }

  if (!aberto) return <button type="button" className="btn" onClick={() => setAberto(true)}>Concluir transporte</button>;
  return (
    <div className="w-full space-y-3 rounded-lg border border-slate-200 bg-white p-4 text-left text-sm">
      <div className="flex items-center justify-between">
        <strong className="text-marinho-900">Concluir transporte</strong>
        <button type="button" className="text-slate-500 hover:text-slate-800" aria-label="Fechar" onClick={() => setAberto(false)}>✕</button>
      </div>
      <p className="text-slate-700">Confirma que o envio chegou ao destino? A solicitação vai para <strong>{destino}</strong>. O estoque não muda (já saiu no Enviar para transporte).</p>
      <label className="block">Observação (opcional)
        <input className="campo mt-1" maxLength={500} value={obs} placeholder="Ex.: entregue" onChange={(e) => setObs(e.target.value)} />
      </label>
      {erro && <p className="text-marca-700">{erro}</p>}
      <div className="flex flex-wrap items-center justify-end gap-2">
        <button type="button" className="btn-sec" disabled={enviando} onClick={() => setAberto(false)}>Voltar</button>
        <button type="button" className="btn" disabled={enviando} onClick={concluir}>{enviando ? "Concluindo..." : "Confirmar entrega"}</button>
      </div>
    </div>
  );
}
