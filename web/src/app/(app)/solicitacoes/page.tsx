import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase/server";
import { getCatalogo, getLocais, getTecnicos, getUsuario } from "@/lib/dados";
import { Colapsavel } from "@/components/Colapsavel";
import { Acao } from "@/components/Acao";
import { AtenderSolicitacao } from "@/components/AtenderSolicitacao";
import { Ajuda } from "@/components/Ajuda";
import { AJUDA } from "@/components/AjudaTextos";
import { PedidoCard } from "@/components/PedidoCard";
import { PainelEtapas, type Etapa } from "@/components/PainelEtapas";
import { Recarregar } from "@/components/Recarregar";
import { AceitarEmCompra, ResponsavelMenu } from "@/components/ResponsavelSelect";
import { AbrirNf, ConcluirEnvio } from "@/components/ConcluirEnvio";
import { ConcluirTransporte } from "@/components/ConcluirTransporte";
import { LinkDeclaracao } from "@/components/LinkDeclaracao";
import { ConfirmarRetirada, DefinirDestino, EncerrarParcial, VoltarEtapa } from "@/components/EtapaAcoes";
import { AvisoEtapa } from "@/components/AvisoEtapa";
import { CaixaNfSolicitada, SeloNfSolicitada } from "@/components/NfSolicitada";
import { FiltroResponsavel } from "@/components/FiltroResponsavel";
import { NovaSolicitacao, type SaldoLivre } from "@/components/SolicitacaoForm";
import type { DedicadoNoLocal } from "@/components/TransferenciaForm";
import { ehAgendamento, hojeSP, linkCorreios, SELECT_PEDIDO, nomeItem, nomeUnidade, type AcoesPedido, type Pedido } from "@/lib/types";

const dataHora = (d: string) => new Date(d).toLocaleString("pt-BR", { day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit", timeZone: "America/Sao_Paulo" }).replace(",", "");

export const dynamic = "force-dynamic";

// Solicitações = o agendamento pede envio para cliente (itens livres ou dedicado inteiro) ou a retirada de
// um dedicado no cliente. O estoque aceita (em produção, prazo de 1 dia) e atende.
// Busca da tela: HW do chamado ("123", "hw123", "HW-0123": compara os dígitos), nº da solicitação, nome do responsável
// ou do cliente/unidade (sem acento e sem diferenciar maiúscula).
const semAcento = (t: string) => t.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
function casa(termo: string, s: Pedido, cliente: string, responsavel: string) {
  const t = termo.trim();
  if (!t) return true;
  if (/^(hw)?[\s#-]*\d+$/i.test(t)) {
    const n = Number(t.replace(/\D/g, ""));
    const hw = s.chamado_url?.match(/HW-?(\d+)/i)?.[1];
    if ((hw && Number(hw) === n) || s.id === n) return true;
  }
  const n = semAcento(t);
  return semAcento(responsavel).includes(n) || semAcento(cliente).includes(n);
}

export default async function Solicitacoes({ searchParams }: { searchParams: { q?: string; resp?: string } }) {
  const q = (searchParams.q ?? "").trim();
  const resp = (searchParams.resp ?? "").trim(); // filtro Responsável: id do usuário ou "sem"
  const usuario = (await getUsuario())!;
  // O técnico não tem telas (o layout mostra o aviso).
  if ((usuario.perfil as string) === "tecnico") redirect("/");
  const sb = supabaseServer();
  // Pendentes, em compra e em produção vêm todas; concluídas e canceladas, só as últimas 30 de cada (o resto está no Histórico).
  // As ações (solicitacao_acoes) usam os mesmos filtros, para vir junto, sem esperar a lista de ids.
  const TIPOS_TELA = ["envio_dispositivo", "separacao_retirada", "separacao", "enviar_cliente", "enviar_dedicado", "retirar_dedicado"];
  const ULTIMAS = 30;
  const COLS_ACOES = "id,situacao,pode_aceitar,pode_atender,pode_cancelar,em_compra,itens_faltando,responsavel_id,responsavel_nome,finalizado_por_nome,cancelado_por_nome,codigo_rastreio,sou_responsavel,pode_trocar_responsavel,pode_concluir_separacao,pode_concluir_envio,nf_numero,nf_arquivo,nf_anexada_por_nome,nf_anexada_em,separado_por_nome,separado_em,itens_separados,itens_total,pode_confirmar_retirada,pode_voltar,nf_solicitada,nf_solicitada_por_nome,nf_solicitada_em,pode_marcar_nf_solicitada,pode_concluir_parcial,pode_retomar_restante,parcial,itens_atendidos,pode_definir_destino,origem_separacao,itens_sem_estoque,obs_estoque,obs_estoque_por_nome,obs_estoque_em,pode_editar_obs_estoque,pode_editar,pode_trocar_equivalente,itens_trocados,pode_concluir_transporte,enviado_transporte_por_nome,transporte_concluido_por_nome";
  const solic = () => sb.from("solicitacao").select(SELECT_PEDIDO).in("tipo", TIPOS_TELA).order("id", { ascending: false });
  const acoesQ = () => sb.from("solicitacao_acoes").select(COLS_ACOES).in("tipo", TIPOS_TELA).order("id", { ascending: false });
  const [{ todos }, cat, pAtivas, pConcl, pCanc, aAtivas, aConcl, aCanc, ded, tecnicos, elegiveis, saldoLivre] = await Promise.all([
    getLocais(usuario), getCatalogo(),
    solic().in("status", ["aberta", "em_producao", "separado", "aguardando_nf", "em_transporte", "aguardando_retirada", "encerrada_parcial"]),
    solic().not("status", "in", "(aberta,em_producao,separado,aguardando_nf,em_transporte,aguardando_retirada,encerrada_parcial,cancelada)").limit(ULTIMAS),
    solic().eq("status", "cancelada").limit(ULTIMAS),
    acoesQ().in("status", ["aberta", "em_producao", "separado", "aguardando_nf", "em_transporte", "aguardando_retirada", "encerrada_parcial"]),
    acoesQ().not("status", "in", "(aberta,em_producao,separado,aguardando_nf,em_transporte,aguardando_retirada,encerrada_parcial,cancelada)").limit(ULTIMAS),
    acoesQ().eq("status", "cancelada").limit(ULTIMAS),
    sb.from("dedicados_posicao").select("unidade_id,local_id,produto_id,condicao,quantidade").eq("situacao", "em_local"),
    getTecnicos(),
    sb.from("usuario").select("id,nome,perfil").eq("ativo", true).in("perfil", ["admin", "operador", "lider_estoque"]).order("nome"),
    sb.from("saldo").select("local_id,produto_id,condicao,quantidade").is("reservado_unidade_id", null).gt("quantidade", 0),
  ]);
  const erroCarga = [pAtivas, pConcl, pCanc, aAtivas].find((r) => r.error)?.error?.message;
  const pedidos = [pAtivas, pConcl, pCanc].flatMap((r) => (r.data ?? []) as unknown as Pedido[]);
  const acao = new Map([aAtivas, aConcl, aCanc].flatMap((r) => (r.data ?? []) as unknown as AcoesPedido[]).map((a) => [a.id, a]));
  const minhas = pedidos.filter((s) => acao.get(s.id)?.responsavel_id === usuario.id && ["aberta", "em_compra", "em_producao", "separado", "aguardando_nf", "em_transporte", "aguardando_retirada"].includes(acao.get(s.id)?.situacao ?? s.status)).length;
  const dedicados = (ded.data ?? []) as DedicadoNoLocal[];
  const prod = new Map(cat.produtos.map((p) => [p.id, p]));
  const nomeUn = new Map(cat.todasUnidades.map((u) => [u.id, nomeUnidade(u)]));
  const nomeLocal = new Map(todos.map((l) => [l.id, l.nome]));
  const estoques = todos.filter((l) => l.tipo === "estoque");
  const nomeTec = new Map(tecnicos.map((t) => [t.id, t.nome]));
  const situacao = (s: Pedido) => acao.get(s.id)?.situacao ?? s.status;
  const junto = (origem: number | null) => (u: number) => dedicados.filter((d) => d.local_id === origem && d.unidade_id === u && d.quantidade > 0)
    .map((d) => `${d.quantidade}× ${nomeItem(prod.get(d.produto_id)?.nome, prod.get(d.produto_id)?.usa_chip, d.condicao)}`);
  const clienteDe = (s: Pedido) => (s.unidade_id ? nomeUn.get(s.unidade_id) ?? "" : s.cliente_avulso ?? "");
  const casaResp = (s: Pedido) => !resp || (resp === "sem" ? !acao.get(s.id)?.responsavel_id : acao.get(s.id)?.responsavel_id === resp);
  const achados = q || resp ? pedidos.filter((s) => (!q || casa(q, s, clienteDe(s), acao.get(s.id)?.responsavel_nome ?? "")) && casaResp(s)) : pedidos;
  // Opções do filtro: os responsáveis que aparecem nas solicitações carregadas.
  const responsaveis = [...new Map([...acao.values()].filter((a) => a.responsavel_id && a.responsavel_nome).map((a) => [a.responsavel_id!, a.responsavel_nome!])).entries()]
    .map(([id, nome]) => ({ id, nome })).sort((a, b) => a.nome.localeCompare(b.nome, "pt-BR"));
  const grupos = [
    // Em compra é etapa própria: a aberta com item sem saldo fica só lá e volta para Pendentes quando tudo tiver estoque.
    { id: "pendentes", titulo: "Pendentes", sit: ["aberta"] },
    { id: "em_compra", titulo: "Em compra", sit: ["em_compra"] },
    { id: "em_producao", titulo: "Em produção", sit: ["em_producao"] },
    { id: "separados", titulo: "Separados", sit: ["separado"] },
    { id: "aguardando_nf", titulo: "Aguardando NF", sit: ["aguardando_nf"] },
    { id: "em_transporte", titulo: "Em transporte", sit: ["em_transporte"] },
    { id: "aguardando_retirada", titulo: "Aguardando retirada", sit: ["aguardando_retirada"] },
    { id: "encerradas_parcialmente", titulo: "Encerradas parcialmente", sit: ["encerrada_parcial"] },
    { id: "concluidas", titulo: "Concluídas", sit: ["atendida", "em_transito", "recebido"], final: true },
    { id: "canceladas", titulo: "Canceladas", sit: ["cancelada"], final: true },
  ];

  const elegiveisTodos = (elegiveis.data ?? []) as { id: string; nome: string; perfil: string }[];
  // Em Aguardando NF e Em transporte o responsável é o líder de estoque: a troca só lista os líderes.
  const lideres = elegiveisTodos.filter((u) => u.perfil === "lider_estoque");
  const card = (s: Pedido) => {
          const a = acao.get(s.id);
          const sit = situacao(s);
          const retirar = s.tipo === "retirar_dedicado";
          const cliente = s.unidade_id ? nomeUn.get(s.unidade_id) ?? "cliente" : s.cliente_avulso ?? "cliente";
          const modulos = s.solicitacao_item.filter((i) => i.produto?.usa_chip && !i.condicao).map((i) => ({ id: i.id, nome: i.produto?.nome ?? "" }));
          const sou = !!a?.responsavel_id && a.responsavel_id === usuario.id;
          // Só o responsável encerra (sem responsável, quem encerra assume). Os outros veem o aviso e o Assumir.
          const envioDisp = s.tipo === "envio_dispositivo";
          const outroResponsavel = sit === "em_producao" && !a?.pode_atender && !a?.pode_concluir_separacao && !!a?.responsavel_id && !sou && !!a?.pode_trocar_responsavel;
          // Declaração de conteúdo: envio em aguardando NF, em transporte ou concluído.
          const dc = envioDisp && (sit === "aguardando_nf" || sit === "em_transporte" || sit === "atendida");
          // Transporte: depois do Enviar para transporte (data, rastreio com link dos Correios e a conclusão).
          const rastreioT = s.transporte_rastreio || a?.codigo_rastreio;
          const transporte = envioDisp && s.enviado_transporte_em ? <>
            <p>Enviado em <strong>{dataHora(s.enviado_transporte_em)}</strong>{a?.enviado_transporte_por_nome && ` por ${a.enviado_transporte_por_nome}`}</p>
            {rastreioT && rastreioT !== a?.codigo_rastreio && <p>Rastreio <a href={linkCorreios(rastreioT)} target="_blank" rel="noopener noreferrer" className="font-semibold text-marinho-700 underline">{rastreioT}</a> <span className="text-xs text-slate-500">(Correios)</span></p>}
            {sit === "em_transporte" && s.transporte_parcial && <p className="text-xs text-orange-800">Envio parcial: ao concluir vai para Encerradas parcialmente</p>}
            {s.transporte_concluido_em && <p className="text-xs text-emerald-800">Transporte concluído em {dataHora(s.transporte_concluido_em)}{a?.transporte_concluido_por_nome && ` por ${a.transporte_concluido_por_nome}`}{s.transporte_observacao && ` · ${s.transporte_observacao}`}</p>}
          </> : undefined;
          // Checklist de separação: em produção; marca o responsável (ou o admin).
          // As linhas já entregues (atendido, de uma entrega parcial anterior) ficam fora da conta.
          const totGeral = a?.itens_total ?? s.solicitacao_item.length;
          const atend = a?.itens_atendidos ?? s.solicitacao_item.filter((i) => i.atendido).length;
          const tot = totGeral - atend;
          const sep = a?.itens_separados ?? s.solicitacao_item.filter((i) => i.separado && !i.atendido).length;
          const faltaMarcar = sit === "em_producao" && sep < tot ? "Marque todos os itens" : undefined;
          const etapaFinal = s.tipo === "separacao" ? "Separados" : envioDisp ? "Aguardando NF" : "Aguardando retirada";
          // Encerrar parcialmente: a entrega atual leva só os marcados, ou o restante ficou pendente.
          const parcial = sit === "encerrada_parcial" ? { modo: "encerrada" as const, texto: `${atend} de ${totGeral} itens entregues` }
            : a?.parcial && (sit === "aguardando_nf" || sit === "aguardando_retirada") ? { modo: "entrega" as const, texto: `Parcial · ${sep} de ${tot} itens` } : undefined;
          return (
            <PedidoCard key={s.id} s={s} situacao={sit} nomeUn={nomeUn} dedicadoJunto={sit === "aberta" || sit === "em_producao" ? junto(s.origem_id) : undefined}
              nomeTecnico={nomeTec} faltando={sit === "em_compra" ? a?.itens_faltando : a?.itens_sem_estoque ?? undefined} associados={cat.associados} responsavel={a?.responsavel_nome ?? null} souResponsavel={sou} finalizadoPor={a?.finalizado_por_nome} canceladoPor={a?.cancelado_por_nome} rastreio={a?.codigo_rastreio}
              separadoPor={a?.separado_por_nome} separadoEm={a?.separado_em} parcial={parcial}
              trocaEquivalente={!!a?.pode_trocar_equivalente} itensTrocados={a?.itens_trocados}
              obsEstoque={{ texto: a?.obs_estoque ?? null, por: a?.obs_estoque_por_nome, em: a?.obs_estoque_em, podeEditar: !!a?.pode_editar_obs_estoque }}
              nf={a?.nf_arquivo || a?.nf_numero || sit === "aguardando_nf" ? <>
                {a?.nf_arquivo ? <><AbrirNf caminho={a.nf_arquivo} numero={a.nf_numero} />{a.nf_anexada_por_nome && <p className="text-xs text-slate-600">anexada por {a.nf_anexada_por_nome}</p>}</> : a?.nf_numero ? <strong>NF {a.nf_numero}</strong> : null}
                {sit === "aguardando_nf" && <CaixaNfSolicitada id={s.id} valor={!!a?.nf_solicitada} por={a?.nf_solicitada_por_nome} em={a?.nf_solicitada_em} podeMarcar={!!a?.pode_marcar_nf_solicitada} />}
              </> : undefined}
              transporte={transporte}
              checklist={sit === "em_producao" ? { podeMarcar: sou || usuario.perfil === "admin" } : undefined}
              acaoCard={sit === "aguardando_nf" ? <>{<SeloNfSolicitada id={s.id} valor={!!a?.nf_solicitada} em={a?.nf_solicitada_em} podeMarcar={!!a?.pode_marcar_nf_solicitada} />}{dc && <LinkDeclaracao id={s.id} icone />}</> : undefined}
              responsavelNode={<ResponsavelMenu id={s.id} nome={a?.responsavel_nome ?? null} atual={a?.responsavel_id ?? null} eu={usuario.id} souEu={sou}
                podeTrocar={!!a?.pode_trocar_responsavel && ["aberta", "em_compra", "em_producao", "separado", "aguardando_nf", "em_transporte", "aguardando_retirada"].includes(sit)} usuarios={sit === "aguardando_nf" || sit === "em_transporte" ? lideres : elegiveisTodos} />}
              de={retirar ? cliente : s.origem_id ? nomeLocal.get(s.origem_id) ?? "?" : "?"}
              para={retirar ? (s.destino_id ? nomeLocal.get(s.destino_id) ?? "?" : "?") : s.tipo === "separacao_retirada" ? `retirada para ${cliente}` : cliente}>
              {a?.pode_editar && <a href={`/solicitacoes/${s.id}/editar`} className="btn-sec">Editar</a>}
              {a?.pode_aceitar && sit !== "em_compra" && <Acao fn="aceitar_solicitacao" args={{ p_id: s.id }} texto="Aceitar" etapa={`Solicitação #${s.id} foi para Em produção`} />}
              {a?.pode_aceitar && sit === "em_compra" && <AceitarEmCompra id={s.id} />}
              {a?.em_compra && !a.pode_aceitar && <span className="inline-flex items-center gap-2"><span className="text-xs text-slate-500">Aguardando chegada do item no estoque</span><button type="button" className="inline-flex cursor-not-allowed items-center rounded-lg bg-slate-200 px-4 py-2 text-sm font-semibold text-slate-500" disabled>Aceitar</button></span>}
              {dc && <LinkDeclaracao id={s.id} />}
              {a?.pode_concluir_separacao && <Acao fn="concluir_separacao" args={{ p_solicitacao: s.id }} texto="Separação concluída" bloqueado={faltaMarcar} etapa={`Solicitação #${s.id} foi para ${etapaFinal}`} />}
              {a?.pode_concluir_parcial && <EncerrarParcial id={s.id} marcados={sep} restante={tot - sep} para={etapaFinal} />}
              {a?.pode_retomar_restante && <Acao fn="retomar_restante" args={{ p_solicitacao: s.id }} texto="Retomar restante" etapa={`Solicitação #${s.id} voltou para Em produção (restante)`} />}
              {a?.pode_definir_destino && sit === "separado" && <DefinirDestino id={s.id} tecnicos={tecnicos.filter((t) => t.ativo)} />}
              {sit === "separado" && !a?.pode_definir_destino && <span className="text-xs text-slate-600">Aguardando o agendamento definir o destino</span>}
              {a?.pode_concluir_envio && <ConcluirEnvio id={s.id} enderecoIndefinido={!!s.endereco_indefinido} />}
              {sit === "aguardando_nf" && !a?.pode_concluir_envio && <span className="text-xs text-slate-600">Aguardando NF: só o líder de estoque ou o administrador conclui</span>}
              {a?.pode_concluir_transporte && <ConcluirTransporte id={s.id} parcial={!!s.transporte_parcial || s.status_apos_transporte === "encerrada_parcial"} />}
              {sit === "em_transporte" && !a?.pode_concluir_transporte && <span className="text-xs text-slate-600">Em transporte: só o líder de estoque ou o administrador conclui</span>}
              {a?.pode_confirmar_retirada && <ConfirmarRetirada id={s.id} tecnicos={tecnicos.filter((t) => t.ativo)} tecnicoId={s.retirada_tecnico_id ?? null} tecnicoNome={s.retirada_tecnico_nome ?? null} />}
              {sit === "aguardando_retirada" && !a?.pode_confirmar_retirada && <span className="text-xs text-slate-600">Aguardando retirada: só o líder de estoque ou o administrador confirma</span>}
              {a?.pode_atender && !envioDisp && s.tipo !== "separacao_retirada" && s.tipo !== "separacao" && <AtenderSolicitacao id={s.id} tipo={retirar ? "chegada" : s.tipo === "separacao_retirada" ? "retirada" : "cliente"} modulos={modulos} tecnicos={tecnicos.filter((t) => t.ativo)} envioDispositivo={s.tipo === "envio_dispositivo"} enderecoIndefinido={!!s.endereco_indefinido} bloqueado={s.tipo === "separacao_retirada" ? faltaMarcar : undefined} />}
              {outroResponsavel && (
                <span className="inline-flex flex-wrap items-center gap-2">
                  <span className="text-xs text-slate-600">Só o responsável ({a?.responsavel_nome ?? "-"}) pode {envioDisp ? "concluir a separação" : "encerrar"}</span>
                  <Acao fn="definir_responsavel" args={{ p_solicitacao: s.id, p_usuario: usuario.id }} texto="Assumir" secundario etapa={`Você assumiu a solicitação #${s.id}`} />
                </span>
              )}
              {a?.pode_cancelar && <Acao fn="cancelar_solicitacao" args={{ p_id: s.id }} texto="Cancelar solicitação" secundario confirmar="Cancelar esta solicitação?" etapa={sit === "encerrada_parcial" ? `Restante da solicitação #${s.id} cancelado` : `Solicitação #${s.id} foi para Canceladas`} />}
              {a?.pode_voltar && <VoltarEtapa id={s.id} para={sit === "em_producao" ? "Pendentes" : sit !== "separado" && a.origem_separacao ? "Separados" : "Em produção"} />}
            </PedidoCard>
          );
  };
  // Aguardando NF em dois grupos: primeiro o que falta pedir a NF, depois o que já foi pedido.
  const gruposNf = (lista: Pedido[]) => {
    const partes: [string, Pedido[]][] = [["NF a solicitar", lista.filter((s) => !acao.get(s.id)?.nf_solicitada)], ["NF solicitada", lista.filter((s) => !!acao.get(s.id)?.nf_solicitada)]];
    if (lista.length === 0) return null;
    return partes.map(([t, l]) => (
      <div key={t} className="space-y-2">
        <h3 className="flex items-center gap-2 pt-1 text-sm font-semibold text-slate-700">{t}<span className="rounded-full bg-slate-100 px-2 py-0.5 text-xs font-semibold text-slate-600">{l.length}</span></h3>
        {l.map(card)}
      </div>
    ));
  };

  // Painel de etapas: uma aberta por vez (contagens seguem o "Só as minhas" no próprio painel).
  const souResp = (s: Pedido) => acao.get(s.id)?.responsavel_id === usuario.id;
  const etapas: Etapa[] = grupos.map((g) => {
    const lista = achados.filter((s) => g.sit.includes(situacao(s)));
    return {
      id: g.id, titulo: g.titulo, total: lista.length, minhas: lista.filter(souResp).length, final: g.final,
      conteudo: <>
        {g.id === "aguardando_nf" ? gruposNf(lista) : lista.map(card)}
        {lista.length === 0 && <p className="text-sm text-slate-500">Nenhuma.</p>}
        {g.final && lista.length >= ULTIMAS && (
          <p className="text-xs text-slate-600">Mostrando as últimas {ULTIMAS}. <a className="text-marinho-700 underline" href="/historico?periodo=30d">Ver mais no Histórico</a></p>
        )}
      </>,
    };
  });
  // Etapa padrão: o líder começa em Aguardando NF; os outros, na primeira etapa com itens (a última escolha fica no navegador).
  const padrao = usuario.perfil === "lider_estoque" ? "aguardando_nf" : etapas.find((e) => !e.final && e.total > 0)?.id ?? "pendentes";

  return (
    <div className="space-y-5">
      <h1 className="flex items-center gap-2 text-xl font-bold text-marinho-900">Solicitações <Ajuda titulo="Solicitações" paginas={AJUDA.solicitacoes} />
        <span className="ml-auto"><Recarregar tabelas={["solicitacao", "solicitacao_item", "movimentacao"]} /></span></h1>
      {(ehAgendamento(usuario.perfil) || usuario.perfil === "admin") && (
        <NovaSolicitacao autor={usuario.nome} produtos={cat.produtos} associados={cat.associados} unidades={cat.unidades} estoques={estoques} tecnicos={tecnicos.filter((t) => t.ativo)} saldo={(saldoLivre.data ?? []) as SaldoLivre[]} />
      )}
      {erroCarga && <p className="rounded border border-marca-100 bg-marca-50 p-2 text-sm text-marca-700">Não foi possível carregar tudo: {erroCarga}. Recarregue a página.</p>}
      <AvisoEtapa />
      <PainelEtapas etapas={etapas} padrao={padrao} totalMinhas={minhas} forcar={q || resp ? etapas.find((e) => e.total > 0)?.id ?? null : null}
        busca={<>
      <form className="flex flex-wrap items-center gap-2" role="search">
        <input name="q" defaultValue={q} placeholder="Buscar chamado, nº, responsável ou cliente" className="campo w-80" aria-label="Buscar chamado, nº, responsável ou cliente" />
        <FiltroResponsavel valor={resp} opcoes={responsaveis} />
        <button className="btn-sec">Buscar</button>
        {(q || resp) && <a className="text-sm text-marinho-700 underline" href="/solicitacoes">Limpar</a>}
        {(q || resp) && <span className="text-sm text-slate-600">{achados.length} {achados.length === 1 ? "encontrada" : "encontradas"}</span>}
        {q && (
          <a className="text-sm text-marinho-700 underline" href={`/historico?periodo=custom&de=2020-01-01&ate=${hojeSP()}&q=${encodeURIComponent(q)}`}>
            {achados.length === 0 ? "Nada aqui. Buscar no Histórico" : "Buscar no Histórico"}
          </a>
        )}
      </form>
        </>} />
    </div>
  );
}
