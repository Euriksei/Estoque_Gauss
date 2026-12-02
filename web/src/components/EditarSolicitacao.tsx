"use client";
import { useRouter } from "next/navigation";
import { SolicitacaoForm, type InicialSolicitacao } from "@/components/SolicitacaoForm";
import { avisarDepois } from "@/lib/etapa";

// Tela de edição: o mesmo formulário da Nova solicitação, preenchido. Ao salvar, volta para a lista com o aviso.
export function EditarSolicitacao({ id, inicial, ...props }: Omit<Parameters<typeof SolicitacaoForm>[0], "aoConcluir" | "edicao"> & { id: number; inicial: InicialSolicitacao }) {
  const router = useRouter();
  const voltar = () => { router.push("/solicitacoes"); router.refresh(); };
  return (
    <SolicitacaoForm {...props} edicao={{ id, inicial, cancelar: voltar }}
      aoConcluir={() => { avisarDepois(`Solicitação #${id} atualizada`); voltar(); }} />
  );
}
