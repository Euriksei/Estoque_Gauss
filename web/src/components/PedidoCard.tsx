import { ChamadoPilula } from "@/components/ChamadoPilula";
import { ClienteAvulso } from "@/components/SeloNaoCadastrado";
import { nomeTecnicoSemCadastro, CHIPS, SITUACOES, TIPOS_PEDIDO, type Associado, type ItemFaltando, type Pedido } from "@/lib/types";

const dataBR = (d: string) => d.slice(0, 10).split("-").reverse().join("/");
const dataHora = (d: string) => new Date(d).toLocaleString("pt-BR", { day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit", timeZone: "America/Sao_Paulo" }).replace(",", "");

// Faixa à esquerda e badge por situação.
const FAIXA: Record<string, string> = {
  em_compra: "border-l-yellow-400", aberta: "border-l-slate-400", em_producao: "border-l-sky-500", em_transito: "border-l-sky-500",
  recebido: "border-l-emerald-500", atendida: "border-l-emerald-500", cancelada: "border-l-red-300",
};
const BADGE: Record<string, string> = {
  em_compra: "bg-yellow-100 text-yellow-900", aberta: "bg-slate-100 text-slate-700", em_producao: "bg-sky-100 text-sky-900", em_transito: "bg-sky-100 text-sky-900",
  recebido: "bg-emerald-100 text-emerald-900", atendida: "bg-emerald-100 text-emerald-900", cancelada: "bg-red-100 text-red-800",
};

// Número do chamado (HW-123) tirado do link; sem HW, "abrir chamado".
const numeroChamado = (url: string) => url.match(/HW-\d+/i)?.[0].toUpperCase() ?? "abrir chamado";
// Envio ou retirada, para reconhecer o card à primeira vista.
const SENTIDO: Record<string, "envio" | "retirada" | "transferencia"> = {
  envio_dispositivo: "envio", enviar_cliente: "envio", enviar_dedicado: "envio",
  separacao_retirada: "retirada", retirar_dedicado: "retirada", transferencia: "transferencia", legado: "transferencia",
};
function BadgeSentido({ tipo }: { tipo: string }) {
  const k = SENTIDO[tipo] ?? "transferencia";
  const estilo = k === "envio" ? "bg-sky-600 text-white" : k === "retirada" ? "bg-orange-500 text-white" : "bg-slate-600 text-white";
  return (
    <span className={`inline-flex items-center gap-1.5 rounded-md px-2.5 py-1 text-sm font-bold ${estilo}`}>
      <svg viewBox="0 0 24 24" className="h-4 w-4" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden>
        {k === "envio" ? <><path d="M3 7h11v9H3z" /><path d="M14 10h4l3 3v3h-7z" /><circle cx="7" cy="18" r="1.6" /><circle cx="17" cy="18" r="1.6" /></>
          : k === "retirada" ? <><circle cx="9" cy="6" r="2.5" /><path d="M5 21v-6a4 4 0 0 1 8 0v6" /><path d="M15 12h6v7h-6z" /></>
          : <><path d="M4 8h13l-3-3" /><path d="M20 16H7l3 3" /></>}
      </svg>
      {k === "envio" ? "Envio" : k === "retirada" ? "Retirada" : "Transferência"}
    </span>
  );
}

const Info = ({ rotulo, children }: { rotulo: string; children: React.ReactNode }) => (
  <div><p className="text-xs text-slate-500">{rotulo}</p><p className="font-medium text-slate-800">{children}</p></div>
);

// Cartão de um pedido (Transferências e Solicitações): cabeçalho com origem → destino e situação, grade de
// informações, itens (kit indentado, faltas em pílula amarela), observação e as ações (children) no rodapé.
export function PedidoCard({ s, situacao, de, para, nomeUn, dedicadoJunto, envio, nomeTecnico, faltando, associados = [], responsavel, souResponsavel, finalizadoPor, canceladoPor, rastreio, controleResponsavel, children }: {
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
  controleResponsavel?: React.ReactNode; // admin: trocar o responsável
  associados?: Associado[]; // para indentar os periféricos do kit abaixo do item principal
  children?: React.ReactNode;
}) {
  const agora = new Date();
  const atrasada = situacao === "em_producao" && s.prazo_producao && new Date(s.prazo_producao) < agora;
  const nomeItem = (i: Pedido["solicitacao_item"][number]) =>
    `${i.produto?.nome ?? ""}${i.produto?.usa_chip ? ` (${i.condicao ? CHIPS[i.condicao] ?? i.condicao : "chip escolhido no envio"})` : ""}`;
  const faltas = situacao === "em_compra" ? faltando ?? [] : [];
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
  const endereco = s.endereco_indefinido ? "Endereço a definir"
    : [[s.envio_rua, s.envio_numero].filter(Boolean).join(", "), s.envio_cidade && `${s.envio_cidade}/${s.envio_uf ?? ""}`].filter(Boolean).join(" · ") || "-";

  return (
    <details className={`card group border-l-4 text-sm ${FAIXA[situacao] ?? "border-l-slate-300"} ${souResponsavel ? "ring-2 ring-marca-500" : ""}`} data-pedido={s.id} data-minha={souResponsavel ? "1" : "0"}>
      <summary className="cursor-pointer list-none [&::-webkit-details-marker]:hidden">
        <div className="flex flex-wrap items-start justify-between gap-2">
          <div className="flex flex-wrap items-center gap-2">
            <BadgeSentido tipo={s.tipo} />
            <ChamadoPilula url={s.chamado_url} />
            <div>
              <strong className="text-base">{para}</strong>{!s.unidade_id && s.cliente_avulso && <span className="ml-1.5 rounded-full bg-slate-200 px-2 py-0.5 text-[11px] font-medium text-slate-600">não cadastrado</span>}
              <p className="text-xs text-slate-500">{TIPOS_PEDIDO[s.tipo] ?? s.tipo} #{s.id} · pedido por {s.criador?.nome ?? "-"} em {dataHora(s.criado_em)}</p>
            </div>
          </div>
          <div className="flex items-center gap-2">
            {souResponsavel && (
              <span className="inline-flex items-center gap-1 rounded-full bg-marca-500 px-2.5 py-0.5 text-xs font-semibold text-white">
                <svg viewBox="0 0 24 24" className="h-3.5 w-3.5" fill="none" stroke="currentColor" strokeWidth="2.5" aria-hidden><circle cx="12" cy="8" r="4" /><path d="M4 21a8 8 0 0 1 16 0" /></svg>
                Você é o responsável
              </span>
            )}
            {situacao === "em_compra" && <span className="rounded-full bg-yellow-100 px-2.5 py-0.5 text-xs font-medium text-yellow-900">Em compra</span>}
            {situacao !== "em_compra" && <span className={`rounded-full px-2.5 py-0.5 text-xs font-medium ${BADGE[situacao] ?? "bg-slate-100"}`}>{SITUACOES[situacao] ?? situacao}</span>}
            <span className="text-xs text-marinho-700 underline"><span className="group-open:hidden">Ver detalhes ▾</span><span className="hidden group-open:inline">Recolher ▴</span></span>
          </div>
        </div>
        <p className="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-xs text-slate-600 group-open:hidden">
          {s.prazo && <span>Prazo <strong>{dataBR(s.prazo)}</strong></span>}
          {!s.prazo && s.prazo_producao && situacao === "em_producao" && <span>Prazo <strong>{dataBR(new Date(s.prazo_producao).toLocaleDateString("sv-SE", { timeZone: "America/Sao_Paulo" }))}</strong></span>}
          {s.sla_dias != null && <span>SLA <strong>{s.sla_dias} {s.sla_dias === 1 ? "dia útil" : "dias úteis"}</strong></span>}
          {responsavel !== undefined && <span>Responsável <strong>{responsavel || "sem responsável"}{souResponsavel && " (você)"}</strong></span>}
          <span>{s.solicitacao_item.length} {s.solicitacao_item.length === 1 ? "item" : "itens"} · {s.solicitacao_item.reduce((t, i) => t + i.quantidade, 0)} un.</span>
        </p>
      </summary>

      <div className="mt-3 grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-4">
        {s.finalidade && <Info rotulo="Finalidade">{s.finalidade === "mobilizacao" ? "Mobilização" : s.finalidade === "manutencao" ? "Manutenção" : s.finalidade}</Info>}
        {s.unidade_id ? <Info rotulo="Cliente">{nomeUn.get(s.unidade_id)}</Info> : s.cliente_avulso && <Info rotulo="Cliente"><ClienteAvulso nome={s.cliente_avulso} /></Info>}
        {s.prazo && <Info rotulo="Prazo">{dataBR(s.prazo)}</Info>}
        {s.sla_dias != null && <Info rotulo="SLA">{s.sla_dias} {s.sla_dias === 1 ? "dia útil" : "dias úteis"}{s.sla_data && ` · até ${dataBR(s.sla_data).slice(0, 5)}`}</Info>}
        {situacao === "em_producao" && s.prazo_producao && (
          <Info rotulo="Prazo de produção"><span className={atrasada ? "text-marca-700" : ""}>{dataBR(new Date(s.prazo_producao).toLocaleDateString("sv-SE", { timeZone: "America/Sao_Paulo" }))}{atrasada && " (atrasado)"}</span></Info>
        )}
        {s.tipo === "separacao_retirada" && (
          <Info rotulo="Retira">{s.retirada_tecnico_id ? nomeTecnico?.get(s.retirada_tecnico_id) ?? "técnico" : nomeTecnicoSemCadastro(s.retirada_tecnico_nome)}</Info>
        )}
        {temEndereco && <Info rotulo="Envio">{endereco}</Info>}
        {s.chamado_url && <Info rotulo="Chamado"><a className="text-marinho-700 underline" href={s.chamado_url} target="_blank" rel="noreferrer">{numeroChamado(s.chamado_url)}</a></Info>}
        {responsavel !== undefined && <Info rotulo="Responsável">{responsavel ? <strong>{responsavel}{souResponsavel && " (você)"}</strong> : <span className="font-normal text-slate-500">Sem responsável</span>}</Info>}
        {finalizadoPor && (
          <Info rotulo="Finalizado por">{responsavel && finalizadoPor !== responsavel
            ? <span className="text-amber-700" title="Quem finalizou não é o responsável">⚠ {finalizadoPor} <span className="font-normal">(responsável: {responsavel})</span></span>
            : finalizadoPor}</Info>
        )}
        {canceladoPor && <Info rotulo="Cancelado por">{canceladoPor}</Info>}
        {rastreio && <Info rotulo="Rastreio">{rastreio}</Info>}
      </div>
      {temEndereco && !s.endereco_indefinido && s.envio_remetente && (
        <p className="mt-1 text-xs text-slate-500">Remetente {s.envio_remetente}{s.envio_complemento && ` · ${s.envio_complemento}`}{s.envio_bairro && ` · ${s.envio_bairro}`}{s.envio_cep && ` · CEP ${s.envio_cep}`}</p>
      )}
      {envio && <p className="mt-2 text-xs text-slate-500">{envio}</p>}

      {(linhas.length > 0 || s.solicitacao_dedicado.length > 0 || s.tipo === "enviar_dedicado") && (
        <div className="mt-3">
          {faltas.length > 0 && <p className="mb-1 text-xs font-medium text-yellow-800">Aguardando compra de {faltas.length} {faltas.length === 1 ? "item" : "itens"}</p>}
          <ul className="divide-y divide-slate-100 rounded-lg border border-slate-100">
            {linhas.map(({ i, nivel }) => {
              const f = faltaDe(i);
              return (
                <li key={i.id} className={`flex items-center gap-2 px-2 py-1.5 ${nivel ? "pl-8" : ""}`}>
                  <span className={`min-w-12 rounded-full px-2 py-0.5 text-center text-xs font-semibold ${nivel ? "bg-slate-50 text-slate-600" : "bg-slate-100 text-slate-800"}`}>{i.quantidade}×</span>
                  <span className={nivel ? "text-slate-600" : ""}>{nomeItem(i)}
                    {i.reservar_para_unidade_id && <span className="text-slate-500"> · dedicado para: {nomeUn.get(i.reservar_para_unidade_id)}</span>}
                    {i.reservado_unidade_id && <span className="text-slate-500"> · sai do dedicado de: {nomeUn.get(i.reservado_unidade_id)}</span>}</span>
                  {f && <span className="ml-auto rounded-full bg-yellow-100 px-2 py-0.5 text-xs font-medium text-yellow-900">faltam {f.falta} · livre {f.livre}</span>}
                </li>
              );
            })}
            {s.solicitacao_dedicado.map((d) => {
              const junto = dedicadoJunto?.(d.unidade_id) ?? [];
              return (
                <li key={`d${d.unidade_id}`} className="px-2 py-1.5">Dedicado inteiro de <strong>{nomeUn.get(d.unidade_id)}</strong>
                  {junto.length > 0 && <span className="text-slate-600">: {junto.join(", ")}</span>}</li>
              );
            })}
            {s.tipo === "enviar_dedicado" && (
              <li className="px-2 py-1.5">Vai o dedicado inteiro de <strong>{s.unidade_id ? nomeUn.get(s.unidade_id) : "-"}</strong>
                {s.unidade_id && (dedicadoJunto?.(s.unidade_id) ?? []).length > 0 && <span className="text-slate-600">: {dedicadoJunto!(s.unidade_id).join(", ")}</span>}</li>
            )}
          </ul>
        </div>
      )}

      {s.observacao && (
        <p className="mt-3 rounded-lg bg-slate-50 px-3 py-2 text-slate-700"><span className="mr-1 text-xs font-semibold text-slate-500">Obs.</span>{s.observacao}</p>
      )}
      {controleResponsavel && <div className="mt-2">{controleResponsavel}</div>}
      {children && <div className="mt-3 flex flex-wrap items-center justify-end gap-2 border-t border-slate-100 pt-3">{children}</div>}
    </details>
  );
}
