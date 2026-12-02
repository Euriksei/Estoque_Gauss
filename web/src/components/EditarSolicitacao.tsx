"use client";
import { useRouter } from "next/navigation";
import { SolicitacaoForm, type InicialSolicitacao } from "@/components/SolicitacaoForm";
import { avisarDepois } from "@/lib/etapa";
import { itensDeLinhas } from "@/components/ItensEditor";

// Tela de edição: o mesmo formulário da Nova solicitação, preenchido. Ao salvar, volta para a lista com o aviso.
type Linha = { produto_id: number; quantidade: number; condicao: string | null };

// As linhas viram cards aqui (no cliente): itensDeLinhas vem de um módulo "use client" e não pode rodar no servidor.
export function EditarSolicitacao({ id, inicial: base, linhas, ...props }: Omit<Parameters<typeof SolicitacaoForm>[0], "aoConcluir" | "edicao"> & { id: number; inicial: Omit<InicialSolicitacao, "itens">; linhas: Linha[] }) {
  const inicial: InicialSolicitacao = { ...base, itens: itensDeLinhas(linhas, props.produtos, props.associados) };
  const router = useRouter();
  const voltar = () => { router.push("/solicitacoes"); router.refresh(); };
  return (
    <SolicitacaoForm {...props} edicao={{ id, inicial, cancelar: voltar }}
      aoConcluir={() => { avisarDepois(`Solicitação #${id} atualizada`); voltar(); }} />
  );
}
