import { ChamadoPilula } from "@/components/ChamadoPilula";
import { CardVisualizacao } from "@/components/CardVisualizacao";
import { ChecklistItens } from "@/components/ChecklistItens";
import { ObsEstoque } from "@/components/ObsEstoque";
import { hojeSP, nomeTecnicoSemCadastro, CHIPS, SITUACOES, TIPOS_PEDIDO, type Associado, type ItemFaltando, type Pedido } from "@/lib/types";

const dataBR = (d: string) => d.slice(0, 10).split("-").reverse().join("/");
const dataHora = (d: string) => new Date(d).toLocaleString("pt-BR", { day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit", timeZone: "America/Sao_Paulo" }).replace(",", "");

// Faixa à esquerda e badge por situação.
const FAIXA: Record<string, string> = {
  em_compra: "border-l-yellow-400", separado: "border-l-teal-500", aguardando_nf: "border-l-violet-500", aguardando_retirada: "border-l-orange-400", encerrada_parcial: "border-l-orange-600", aberta: "border-l-slate-400", em_producao: "border-l-sky-500", em_transito: "border-l-sky-500",
  recebido: "border-l-emerald-500", atendida: "border-l-emerald-500", cancelada: "border-l-red-300",
};
const BADGE: Record<string, string> = {
  em_compra: "bg-yellow-100 text-yellow-900", separado: "bg-teal-100 text-teal-900", aguardando_nf: "bg-violet-100 text-violet-900", aguardando_retirada: "bg-orange-100 text-orange-900", encerrada_parcial: "bg-orange-200 text-orange-950", aberta: "bg-slate-100 text-slate-700", em_producao: "bg-sky-100 text-sky-900", em_transito: "bg-sky-100 text-sky-900",
  recebido: "bg-emerald-100 text-emerald-900", atendida: "bg-emerald-100 text-emerald-900", cancelada: "bg-red-100 text-red-800",
};

// Envio ou retirada, para reconhecer o card à primeira vista.
const SENTIDO: Record<string, "envio" | "retirada" | "separacao" | "transferencia"> = {
  envio_dispositivo: "envio", enviar_cliente: "envio", enviar_dedicado: "envio",
  separacao_retirada: "retirada", separacao: "separacao", retirar_dedicado: "retirada", transferencia: "transferencia", legado: "transferencia",
};
function BadgeSentido({ tipo }: { tipo: string }) {
  const k = SENTIDO[tipo] ?? "transferencia";
  const estilo = k === "envio" ? "bg-sky-600 text-white" : k === "retirada" ? "bg-orange-500 text-white" : k === "separacao" ? "bg-teal-600 text-white" : "bg-slate-600 text-white";
  return (
    <span className={`inline-flex items-center gap-1.5 rounded-md px-2.5 py-1 text-sm font-bold ${estilo}`}>
      <svg viewBox="0 0 24 24" className="h-4 w-4" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden>
        {k === "envio" ? <><path d="M3 7h11v9H3z" /><path d="M14 10h4l3 3v3h-7z" /><circle cx="7" cy="18" r="1.6" /><circle cx="17" cy="18" r="1.6" /></>
          : k === "retirada" ? <><circle cx="9" cy="6" r="2.5" /><path d="M5 21v-6a4 4 0 0 1 8 0v6" /><path d="M15 12h6v7h-6z" /></>
          : k === "separacao" ? <><path d="M3 8l9-4 9 4-9 4z" /><path d="M3 8v8l9 4 9-4V8" /><path d="M12 12v8" /></>
          : <><path d="M4 8h13l-3-3" /><path d="M20 16H7l3 3" /></>}
      </svg>
      {k === "envio" ? "Envio" : k === "retirada" ? "Retirada" : k === "separacao" ? "Separação" : "Transferência"}
    </span>
  );
}


// Cartão de um pedido (Transferências e Solicitações): cabeçalho com origem → destino e situação, grade de
// informações, itens (kit indentado, faltas em pílula amarela), observação e as ações (children) no rodapé.
export function PedidoCard({ s, situacao, de, para, nomeUn, dedicadoJunto, envio, nomeTecnico, faltando, associados = [], responsavel, souResponsavel, finalizadoPor, canceladoPor, rastreio, responsavelNode, nf, separadoPor, separadoEm, acaoCard, checklist, parcial, obsEstoque, children }: {
  s: Pedido; situacao: string; de: string; para: string; nomeUn: Map<number, string>;
  // O que cada dedicado do pedido leva hoje (saldo dedicado da unidade na origem), para mostrar antes do envio.
  dedicadoJunto?: (unidadeId: number) => string[];
  envio?: string; // resumo do envio (data, meio, rastreio, prazo), quando já foi enviado
  faltando?: ItemFaltando[]; // em compra: o que falta no estoque livre da origem
  nomeTecnico?: Map<number, string>; // separação para retirada: técnico cadastrado
  responsavel?: string | null; // nome do responsável (undefined = não mostra o campo)
  finalizadoPor?: string | null; // quem atendeu (finalizou)
  canceladoPor?: string | null;
  rastreio?: string | null; // código de rastreio do envio
  souResponsavel?: boolean; // o usuário logado é o responsável: card destacado
  responsavelNode?: React.ReactNode; // nome do responsável clicável (troca de responsável); sem ele, só o texto
  nf?: React.ReactNode; // NF anexada (número e link para abrir)
  separadoPor?: string | null; // quem concluiu a separação (envio)
  separadoEm?: string | null;
  checklist?: { podeMarcar: boolean }; // em produção: checklist de separação (marcar só o responsável/admin)
  // Encerrar parcialmente: "entrega" = em Aguardando NF/retirada levando só os marcados; "encerrada" = restante pendente.
  // texto = selo ("Parcial · X de Y itens" ou "X de Y itens entregues").
  parcial?: { modo: "entrega" | "encerrada"; texto: string };
  // Obs. do estoque (solicitacao_acoes.obs_estoque*): editável por operador/líder/admin; os outros só leem.
  obsEstoque?: { texto: string | null; por?: string | null; em?: string | null; podeEditar: boolean };
  acaoCard?: React.ReactNode; // atalho no card recolhido (ex.: ícone da declaração de conteúdo)
  associados?: Associado[]; // para indentar os periféricos do kit abaixo do item principal
  children?: React.ReactNode;
}) {
  const agora = new Date();
  const atrasada = situacao === "em_producao" && s.prazo_producao && new Date(s.prazo_producao) < agora;
  const nomeItem = (i: Pedido["solicitacao_item"][number]) =>
    `${i.produto?.nome ?? ""}${i.produto?.usa_chip ? ` (${i.condicao ? CHIPS[i.condicao] ?? i.condicao : "chip escolhido no envio"})` : ""}`;
  // Em compra: o que falta; Pendente/Em produção: os itens sem saldo livre (aviso "sem estoque" no checklist).
  const faltas = ["em_compra", "aberta", "em_producao"].includes(situacao) ? faltando ?? [] : [];
  const faltaDe = (i: Pedido["solicitacao_item"][number]) =>
    faltas.find((f) => f.produto_id === i.produto_id && (f.condicao ?? null) === (i.condicao ?? null))
    ?? faltas.find((f) => f.produto_id === i.produto_id && !i.produto?.usa_chip);
  // Periférico do kit: item que é associado de outro item do mesmo pedido.
  const principais = new Set(s.solicitacao_item.map((i) => i.produto_id));
  const ehPeriferico = (pid: number) => associados.some((a) => a.associado_id === pid && principais.has(a.produto_id) && a.produto_id !== pid);
  const ordenados = [...s.solicitacao_item.filter((i) => !ehPeriferico(i.produto_id))].flatMap((i) => [
    { i, nivel: 0 },
    ...s.solicitacao_item.filter((x) => ehPeriferico(x.produto_id) && associados.some((a) => a.produto_id === i.produto_id && a.associado_id === x.produto_id)).map((x) => ({ i: x, nivel: 1 })),
  ]);
  const vistos = new Set(ordenados.map((o) => o.i.id));
  for (const i of s.solicitacao_item) if (!vistos.has(i.id)) ordenados.push({ i, nivel: 1 });
  const unico = new Map(ordenados.map((o) => [o.i.id, o])); // um periférico de dois itens aparece uma vez só
  const linhas = [...unico.values()];

  const temEndereco = s.tipo === "envio_dispositivo";
  const nomeResp = responsavelNode ?? (responsavel ? <strong>{responsavel}{souResponsavel && " (você)"}</strong> : <span className="text-slate-500">Sem responsável</span>);
  const totalUn = s.solicitacao_item.reduce((t, i) => t + i.quantidade, 0);
  const totalTxt = `${s.solicitacao_item.length} ${s.solicitacao_item.length === 1 ? "item" : "itens"} · ${totalUn} un.`;
  const cliente = s.unidade_id ? nomeUn.get(s.unidade_id) ?? para : s.cliente_avulso ?? para;
  const seloSituacao = (
    <span className="flex items-center gap-2">
      {souResponsavel && (
        <span className="inline-flex items-center gap-1 rounded-full bg-marca-500 px-2.5 py-0.5 text-xs font-semibold text-white">
          <svg viewBox="0 0 24 24" className="h-3.5 w-3.5" fill="none" stroke="currentColor" strokeWidth="2.5" aria-hidden><circle cx="12" cy="8" r="4" /><path d="M4 21a8 8 0 0 1 16 0" /></svg>
          Você é o responsável
        </span>
      )}
      <span className={`rounded-full px-2.5 py-0.5 text-xs font-medium ${BADGE[situacao] ?? "bg-slate-100"}`}>{SITUACOES[situacao] ?? situacao}</span>
    </span>
  );
  const naoCadastrado = !s.unidade_id && s.cliente_avulso && <span className="ml-1.5 rounded-full bg-slate-200 px-2 py-0.5 text-[11px] font-medium text-slate-600">não cadastrado</span>;

  // Card da lista (sempre recolhido): cabeçalho e uma linha de resumo.
  const cabecalho = (
    <>
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="flex flex-wrap items-center gap-2">
          <BadgeSentido tipo={s.tipo} />
          <ChamadoPilula url={s.chamado_url} />
          <div>
            <strong className="text-base">{para}</strong>{naoCadastrado}
            <p className="text-xs text-slate-500">{TIPOS_PEDIDO[s.tipo] ?? s.tipo} #{s.id} · pedido por {s.criador?.nome ?? "-"} em {dataHora(s.criado_em)}</p>
          </div>
        </div>
        <span className="flex items-center gap-2">
          {parcial && <span className="rounded-full bg-orange-200 px-2.5 py-0.5 text-xs font-semibold text-orange-950">{parcial.texto}</span>}
          {situacao === "em_producao" && s.solicitacao_item.some((i) => !i.atendido) && (() => {
            const pend = s.solicitacao_item.filter((i) => !i.atendido);
            const feitos = pend.filter((i) => i.separado).length;
            const tot = pend.length;
            return <span title="Itens separados" className={`rounded-full px-2.5 py-0.5 text-xs font-semibold ${feitos === tot ? "bg-emerald-100 text-emerald-800" : "bg-slate-100 text-slate-700"}`}>{feitos}/{tot}</span>;
          })()}
          {obsEstoque?.texto && (
            <span title="Tem observação do estoque" className="text-slate-500">
              <svg viewBox="0 0 24 24" className="h-4 w-4" fill="none" stroke="currentColor" strokeWidth="2" strokeLinejoin="round" aria-label="Tem observação do estoque"><path d="M4 5h16v11H9l-5 4z" /></svg>
            </span>
          )}
          {acaoCard}{seloSituacao}</span>
      </div>
      <p className="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-xs text-slate-600">
        {s.prazo && <span>Prazo <strong>{dataBR(s.prazo)}</strong></span>}
        {s.sla_dias != null && <span>SLA <strong>{s.sla_dias} {s.sla_dias === 1 ? "dia útil" : "dias úteis"}</strong></span>}
        {responsavel !== undefined && <span className="inline-flex items-center gap-1">Responsável {nomeResp}</span>}
        <span>{totalTxt}</span>
      </p>
    </>
  );

  // Modal: cabeçalho próprio, sem a linha de resumo (cada informação aparece uma vez, no painel à direita).
  const cabecalhoModal = (
    <div className="space-y-2">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex flex-wrap items-center gap-3">
          <BadgeSentido tipo={s.tipo} />
          <h2 className="text-2xl font-bold text-marinho-900">{cliente}{naoCadastrado}</h2>
        </div>
        <span className="flex items-center gap-2">
          {parcial && <span className="rounded-full bg-orange-200 px-2.5 py-0.5 text-xs font-semibold text-orange-950">{parcial.texto}</span>}
          {seloSituacao}
        </span>
      </div>
      <div className="flex flex-wrap items-center gap-3 text-sm text-slate-600">
        <span>{TIPOS_PEDIDO[s.tipo] ?? s.tipo} #{s.id} · aberto por {s.criador?.nome ?? "-"} em {dataHora(s.criado_em)}</span>
        {s.chamado_url && <ChamadoPilula url={s.chamado_url} />}
      </div>
    </div>
  );

  const encerrada = ["atendida", "cancelada", "encerrada_parcial"].includes(situacao);
  // O SLA mede a separação: com separado_em, compara a data da separação; sem ela, compara hoje.
  const slaAtrasado = !!s.sla_data && (separadoEm ? separadoEm.slice(0, 10) > s.sla_data : !encerrada && hojeSP() > s.sla_data);
  const prazoAtrasado = !!s.prazo && !encerrada && hojeSP() > s.prazo;
  const retira = s.retirada_tecnico_id ? nomeTecnico?.get(s.retirada_tecnico_id) ?? "técnico" : nomeTecnicoSemCadastro(s.retirada_tecnico_nome);

  const corpo = (
    <div className="mt-5 grid gap-6 md:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
      <section>
        <div className="mb-2 flex items-baseline justify-between gap-2">
          <h3 className="font-semibold text-marinho-900">Itens</h3>
          <span className="text-sm text-slate-600">{totalTxt}</span>
        </div>
        {faltas.length > 0 && <p className="mb-1 text-xs font-medium text-yellow-800">{situacao === "em_compra" ? "Aguardando compra de" : "Sem estoque:"} {faltas.length} {faltas.length === 1 ? "item" : "itens"}{situacao === "em_producao" && " (podem ficar desmarcados e seguir em Encerrar parcialmente)"}</p>}
        <ChecklistItens podeMarcar={!!checklist?.podeMarcar} mostrarProgresso={!!checklist}
          linhas={linhas.map(({ i, nivel }) => {
            const f = faltaDe(i);
            const extra = [i.reservar_para_unidade_id && `dedicado para: ${nomeUn.get(i.reservar_para_unidade_id)}`, i.reservado_unidade_id && `sai do dedicado de: ${nomeUn.get(i.reservado_unidade_id)}`].filter(Boolean).join(" · ");
            return { id: i.id, nivel: nivel as 0 | 1, quantidade: i.quantidade, nome: nomeItem(i), extra: extra || undefined, separado: !!i.separado, falta: f ? { falta: f.falta, livre: f.livre } : null,
              estado: i.atendido ? "entregue" as const : parcial?.modo === "entrega" && !i.separado ? "depois" as const : parcial?.modo === "encerrada" ? "pendente" as const : undefined };
          })}
          rodapeExtra={<>
          {s.solicitacao_dedicado.map((d) => {
            const junto = dedicadoJunto?.(d.unidade_id) ?? [];
            return (
              <li key={`d${d.unidade_id}`} className="px-3 py-2">Dedicado inteiro de <strong>{nomeUn.get(d.unidade_id)}</strong>
                {junto.length > 0 && <span className="text-slate-600">: {junto.join(", ")}</span>}</li>
            );
          })}
          {s.tipo === "enviar_dedicado" && (
            <li className="px-3 py-2">Vai o dedicado inteiro de <strong>{s.unidade_id ? nomeUn.get(s.unidade_id) : "-"}</strong>
              {s.unidade_id && (dedicadoJunto?.(s.unidade_id) ?? []).length > 0 && <span className="text-slate-600">: {dedicadoJunto!(s.unidade_id).join(", ")}</span>}</li>
          )}
          {linhas.length === 0 && s.solicitacao_dedicado.length === 0 && s.tipo !== "enviar_dedicado" && <li className="px-3 py-2 text-slate-500">Sem itens.</li>}
          </>} />
      </section>

      <aside className="space-y-3">
        {(s.prazo || s.sla_dias != null) && (
          <Bloco icone="relogio" titulo="Prazos">
            {s.prazo && <p>Prazo <strong className={prazoAtrasado ? "text-marca-700" : ""}>{dataBR(s.prazo)}{prazoAtrasado && " (atrasado)"}</strong></p>}
            {s.sla_dias != null && <p>SLA {s.sla_dias} {s.sla_dias === 1 ? "dia útil" : "dias úteis"}{s.sla_data && <> · até <strong className={slaAtrasado ? "text-marca-700" : ""}>{dataBR(s.sla_data).slice(0, 5)}{slaAtrasado && " (atrasado)"}</strong></>}</p>}
            {situacao === "em_producao" && atrasada && <p className="text-marca-700">Prazo de produção vencido</p>}
          </Bloco>
        )}
        {responsavel !== undefined && (
          <Bloco icone="pessoa" titulo="Responsável">
            <p>{nomeResp}</p>
            {separadoPor && <p className="text-xs text-slate-600">Separação concluída por {separadoPor}{separadoEm && ` em ${dataHora(separadoEm)}`}</p>}
            {finalizadoPor && <p className={`text-xs ${responsavel && finalizadoPor !== responsavel ? "text-amber-700" : "text-slate-600"}`}>{responsavel && finalizadoPor !== responsavel ? "⚠ " : ""}Finalizado por {finalizadoPor}</p>}
            {canceladoPor && <p className="text-xs text-slate-600">Cancelado por {canceladoPor}</p>}
          </Bloco>
        )}
        {s.finalidade && <Bloco icone="alvo" titulo="Finalidade"><p>{s.finalidade === "mobilizacao" ? "Mobilização" : s.finalidade === "manutencao" ? "Manutenção" : s.finalidade}</p></Bloco>}
        {temEndereco && (
          <Bloco icone="caminhao" titulo="Entrega">
            {s.endereco_indefinido ? <p className="text-amber-700">Endereço ainda não definido</p> : (
              <address className="not-italic leading-relaxed">
                {s.envio_remetente && <span className="block font-medium">{s.envio_remetente}</span>}
                <span className="block">{[s.envio_rua, s.envio_numero].filter(Boolean).join(", ")}{s.envio_complemento && ` - ${s.envio_complemento}`}</span>
                {s.envio_bairro && <span className="block">{s.envio_bairro}</span>}
                <span className="block">{[s.envio_cidade, s.envio_uf].filter(Boolean).join("/")}{s.envio_cep && ` · CEP ${s.envio_cep}`}</span>
              </address>
            )}
            {s.destinatario_documento && <p className="mt-1">CPF/CNPJ {s.destinatario_documento}</p>}
            {rastreio && <p className="mt-1">Rastreio <strong>{rastreio}</strong></p>}
            {envio && <p className="mt-1 text-xs text-slate-600">{envio}</p>}
          </Bloco>
        )}
        {s.tipo === "separacao_retirada" && <Bloco icone="pessoa" titulo="Retirada"><p>{retira}</p></Bloco>}
        {s.observacao && <Bloco icone="nota" titulo="Observação"><p className="whitespace-pre-line">{s.observacao}</p></Bloco>}
        {obsEstoque && (obsEstoque.podeEditar || obsEstoque.texto) && (
          <Bloco icone="caixa" titulo="Obs. do estoque">
            <ObsEstoque id={s.id} texto={obsEstoque.texto} por={obsEstoque.por} em={obsEstoque.em} podeEditar={obsEstoque.podeEditar} />
          </Bloco>
        )}
        {nf && <Bloco icone="doc" titulo="NF">{nf}</Bloco>}
      </aside>
    </div>
  );

  return (
    <CardVisualizacao className={`card border-l-4 text-sm ${FAIXA[situacao] ?? "border-l-slate-300"} ${souResponsavel ? "ring-2 ring-marca-500" : ""}`}
      dados={{ pedido: String(s.id), minha: souResponsavel ? "1" : "0" }} titulo={`${TIPOS_PEDIDO[s.tipo] ?? s.tipo} #${s.id}`}
      solicitacaoId={s.id} cliente={para} cabecalho={cabecalho} cabecalhoModal={cabecalhoModal} corpo={corpo} rodape={children} />
  );
}

// Bloco do painel de informações do modal: título pequeno com ícone.
const ICONES: Record<string, React.ReactNode> = {
  relogio: <><circle cx="12" cy="12" r="9" /><path d="M12 7v5l3 2" /></>,
  pessoa: <><circle cx="12" cy="8" r="4" /><path d="M4 21a8 8 0 0 1 16 0" /></>,
  alvo: <><circle cx="12" cy="12" r="9" /><circle cx="12" cy="12" r="4" /></>,
  caminhao: <><path d="M3 7h11v9H3z" /><path d="M14 10h4l3 3v3h-7z" /><circle cx="7" cy="18" r="1.6" /><circle cx="17" cy="18" r="1.6" /></>,
  nota: <><path d="M5 4h14v16H5z" /><path d="M8 9h8M8 13h8M8 17h5" /></>,
  doc: <><path d="M6 3h9l4 4v14H6z" /><path d="M14 3v5h5" /></>,
  caixa: <><path d="M3 8l9-4 9 4-9 4z" /><path d="M3 8v8l9 4 9-4V8" /><path d="M12 12v8" /></>,
};
function Bloco({ icone, titulo, children }: { icone: string; titulo: string; children: React.ReactNode }) {
  return (
    <div className="rounded-lg border border-slate-200 p-3">
      <p className="mb-1 flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide text-slate-500">
        <svg viewBox="0 0 24 24" className="h-4 w-4" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden>{ICONES[icone]}</svg>{titulo}
      </p>
      <div className="space-y-0.5 text-sm text-slate-800">{children}</div>
    </div>
  );
}
