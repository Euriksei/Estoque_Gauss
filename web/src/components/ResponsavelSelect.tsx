"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";

// Admin: troca o responsável da solicitação (definir_responsavel). Controle discreto: um select + Salvar.
export function ResponsavelSelect({ id, atual, usuarios }: { id: number; atual: string | null; usuarios: { id: string; nome: string }[] }) {
  const router = useRouter();
  const [v, setV] = useState(atual ?? "");
  const [erro, setErro] = useState("");
  const [ocupado, setOcupado] = useState(false);
  async function salvar() {
    setOcupado(true); setErro("");
    const { error } = await rpcSeguro("definir_responsavel", { p_solicitacao: id, p_usuario: v });
    setOcupado(false);
    if (error) return setErro(error.message);
    router.refresh();
  }
  return (
    <div className="flex flex-wrap items-center gap-2 text-xs text-slate-600">
      <span>Trocar responsável:</span>
      <select className="campo w-auto py-1 text-xs" value={v} onChange={(e) => setV(e.target.value)}>
        <option value="">Selecione</option>
        {usuarios.map((u) => <option key={u.id} value={u.id}>{u.nome}</option>)}
      </select>
      {v && v !== (atual ?? "") && <button type="button" className="btn-sec px-2 py-1 text-xs" disabled={ocupado} onClick={salvar}>{ocupado ? "Salvando..." : "Salvar"}</button>}
      {erro && <span className="text-marca-700">{erro}</span>}
    </div>
  );
}
