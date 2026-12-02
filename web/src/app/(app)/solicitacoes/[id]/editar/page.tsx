import Link from "next/link";
import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase/server";
import { getCatalogo, getLocais, getTecnicos, getUsuario } from "@/lib/dados";
import { EditarSolicitacao } from "@/components/EditarSolicitacao";
import { itensDeLinhas } from "@/components/ItensEditor";
import type { SaldoLivre } from "@/components/SolicitacaoForm";
import { SELECT_PEDIDO, type Pedido } from "@/lib/types";

export const dynamic = "force-dynamic";

// Editar a solicitação antes do aceite (editar_solicitacao): quem criou, agendamento, ServiceDesk ou admin (pode_editar).
export default async function Editar({ params }: { params: { id: string } }) {
  const usuario = (await getUsuario())!;
  if ((usuario.perfil as string) === "tecnico") redirect("/");
  const id = Number(params.id);
  const sb = supabaseServer();
  const [ped, acao, cat, { todos }, tecnicos, saldo] = await Promise.all([
    sb.from("solicitacao").select(SELECT_PEDIDO).eq("id", id).maybeSingle(),
    sb.from("solicitacao_acoes").select("pode_editar").eq("id", id).maybeSingle(),
    getCatalogo(), getLocais(usuario), getTecnicos(),
    sb.from("saldo").select("local_id,produto_id,condicao,quantidade").is("reservado_unidade_id", null).gt("quantidade", 0),
  ]);
  const s = ped.data as unknown as Pedido | null;
  const voltar = <Link className="text-sm text-marinho-700 underline" href="/solicitacoes">Voltar para Solicitações</Link>;
  if (!s) return <div className="space-y-2"><p className="text-sm">Solicitação #{id} não encontrada.</p>{voltar}</div>;
  if (!(acao.data as { pode_editar?: boolean } | null)?.pode_editar)
    return <div className="space-y-2"><p className="text-sm">Só dá para editar a solicitação antes de ser aceita, e só quem criou, o agendamento, o ServiceDesk ou o administrador.</p>{voltar}</div>;

  const inicial = {
    tipo: s.tipo, origem_id: s.origem_id, unidade_id: s.unidade_id, cliente_avulso: s.cliente_avulso ?? null, finalidade: s.finalidade ?? null,
    chamado_url: s.chamado_url, prazo: s.prazo ?? null, observacao: s.observacao, endereco_indefinido: !!s.endereco_indefinido,
    documento: s.destinatario_documento ?? null,
    end: { remetente: s.envio_remetente ?? "", cep: s.envio_cep ?? "", rua: s.envio_rua ?? "", numero: s.envio_numero ?? "", complemento: s.envio_complemento ?? "",
      bairro: s.envio_bairro ?? "", cidade: s.envio_cidade ?? "", uf: s.envio_uf ?? "" },
    tecnico_id: s.retirada_tecnico_id ?? null, tecnico_nao_cadastrado: !!s.tecnico_nao_cadastrado, tecnico_nome: s.retirada_tecnico_nome ?? null,
    itens: itensDeLinhas(s.solicitacao_item.map((i) => ({ produto_id: i.produto_id, quantidade: i.quantidade, condicao: i.condicao })), cat.produtos, cat.associados),
  };
  return (
    <div className="space-y-4">
      <div className="flex items-center justify-between gap-2">
        <h1 className="text-xl font-bold text-marinho-900">Editar solicitação #{id}</h1>
        {voltar}
      </div>
      <EditarSolicitacao id={id} inicial={inicial} produtos={cat.produtos} associados={cat.associados} unidades={cat.unidades}
        estoques={todos.filter((l) => l.tipo === "estoque")} tecnicos={tecnicos.filter((t) => t.ativo)} saldo={(saldo.data ?? []) as SaldoLivre[]} />
    </div>
  );
}
