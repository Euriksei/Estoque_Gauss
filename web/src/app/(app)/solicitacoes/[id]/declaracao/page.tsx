import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase/server";
import { getUsuario } from "@/lib/dados";
import { DeclaracaoConteudo, type Empresa, type LinhaDC } from "@/components/DeclaracaoConteudo";
import { SELECT_PEDIDO, nomeItem, type Pedido } from "@/lib/types";

export const dynamic = "force-dynamic";

// Declaração de conteúdo da solicitação de envio (aguardando NF ou concluída), já preenchida para imprimir/baixar PDF.
export default async function Declaracao({ params }: { params: { id: string } }) {
  const usuario = (await getUsuario())!;
  if ((usuario.perfil as string) === "tecnico") redirect("/");
  const id = Number(params.id);
  const sb = supabaseServer();
  const [ped, acao, emp] = await Promise.all([
    sb.from("solicitacao").select(SELECT_PEDIDO).eq("id", id).maybeSingle(),
    sb.from("solicitacao_acoes").select("situacao,pode_editar_envio,parcial").eq("id", id).maybeSingle(),
    sb.from("empresa_config").select("nome,endereco,cidade,uf,cep,cnpj").eq("id", 1).maybeSingle(),
  ]);
  const s = ped.data as unknown as Pedido | null;
  if (!s) return <p className="text-sm">Solicitação #{id} não encontrada.{ped.error && ` (${ped.error.message})`}</p>;
  if (s.tipo !== "envio_dispositivo") return <p className="text-sm">A declaração de conteúdo só existe para envio de dispositivo.</p>;

  const ids = [...new Set(s.solicitacao_item.map((i) => i.produto_id))];
  const [prods, un] = await Promise.all([
    ids.length ? sb.from("produto").select("id,valor_unitario,peso_kg").in("id", ids) : Promise.resolve({ data: [] as { id: number; valor_unitario: number | null; peso_kg: number | null }[] }),
    s.unidade_id ? sb.from("unidade_cliente").select("nome, cliente(nome)").eq("id", s.unidade_id).maybeSingle() : Promise.resolve({ data: null }),
  ]);
  const p = new Map(((prods.data ?? []) as { id: number; valor_unitario: number | null; peso_kg: number | null }[]).map((x) => [x.id, x]));
  // Entrega parcial em Aguardando NF: a declaração leva só os itens desta entrega (separados e ainda não entregues).
  const ac0 = acao.data as { situacao: string; parcial?: boolean } | null;
  const itensDC = ac0?.parcial && ac0.situacao === "aguardando_nf" ? s.solicitacao_item.filter((i) => i.separado && !i.atendido) : s.solicitacao_item;
  const linhas: LinhaDC[] = itensDC.map((i) => ({
    nome: nomeItem(i.produto?.nome, i.produto?.usa_chip, i.condicao),
    quantidade: i.quantidade,
    valorUnit: p.get(i.produto_id)?.valor_unitario != null ? Number(p.get(i.produto_id)!.valor_unitario) : null,
    pesoKg: p.get(i.produto_id)?.peso_kg != null ? Number(p.get(i.produto_id)!.peso_kg) : null,
  }));
  const u = un.data as { nome: string; cliente: { nome: string } | null } | null;
  const nome = u ? `${u.cliente?.nome ?? ""} - ${u.nome}` : s.cliente_avulso ?? "-";
  const empresa: Empresa = { nome: "", endereco: "", cidade: "", uf: "", cep: "", cnpj: "", ...((emp.data ?? {}) as Partial<Empresa>) };
  const a = acao.data as { situacao: string; pode_editar_envio?: boolean } | null;
  const hw = s.chamado_url?.match(/HW-?\d+/i)?.[0].toUpperCase().replace(/^HW-?/, "HW-") ?? null;

  return (
    <DeclaracaoConteudo id={s.id} hw={hw} empresa={empresa} linhas={linhas} podeEditarEnvio={!!a?.pode_editar_envio} voltar="/solicitacoes"
      destino={{ nome, ac: s.envio_remetente ?? null, rua: s.envio_rua ?? null, numero: s.envio_numero ?? null, complemento: s.envio_complemento ?? null,
        bairro: s.envio_bairro ?? null, cidade: s.envio_cidade ?? null, uf: s.envio_uf ?? null, cep: s.envio_cep ?? null,
        documento: s.destinatario_documento ?? null, indefinido: !!s.endereco_indefinido }} />
  );
}
