"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { avisarEAtualizar } from "@/lib/etapa";

// Botão que chama uma função do banco e atualiza a página.
// bloqueado: botão desabilitado com a dica ao lado (ex.: "Marque todos os itens").
// etapa: a ação muda a etapa da solicitação: fecha o modal, mostra o aviso na lista e atualiza.
export function Acao({ fn, args, texto, confirmar, pedirMotivo, secundario, bloqueado, etapa }: {
  fn: string; args: Record<string, unknown>; texto: string; confirmar?: string; pedirMotivo?: boolean; secundario?: boolean; bloqueado?: string; etapa?: string;
}) {
  const router = useRouter();
  const [erro, setErro] = useState("");
  const [ocupado, setOcupado] = useState(false);
  return (
    <span>
      {bloqueado && <span className="mr-2 text-xs text-slate-500">{bloqueado}</span>}
      <button className={secundario ? "btn-sec" : "btn"} disabled={ocupado || !!bloqueado} title={bloqueado} onClick={async () => {
        if (ocupado) return;
        if (confirmar && !window.confirm(confirmar)) return;
        const extra = pedirMotivo ? { p_motivo: window.prompt("Motivo:") ?? "" } : {};
        if (pedirMotivo && !extra.p_motivo) return;
        setOcupado(true);
        const { error } = await rpcSeguro(fn, { ...args, ...extra });
        setOcupado(false);
        if (error) setErro(error.message); else { setErro(""); if (etapa) avisarEAtualizar(etapa, () => router.refresh()); else router.refresh(); }
      }}>{ocupado ? "Salvando..." : texto}</button>
      {erro && <span className="ml-2 text-xs text-marca-700">{erro}</span>}
    </span>
  );
}
