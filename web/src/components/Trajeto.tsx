"use client";
import { useEffect, useState } from "react";
import { supabaseBrowser } from "@/lib/supabase/client";
import { CHIPS, SITUACOES, TIPOS, TIPOS_PEDIDO } from "@/lib/types";

type Evento = {
  solicitacao_id: number | null; movimentacao_id: number | null; evento: string; quando: string; ordem: number;
  usuario_nome: string | null; detalhe: string | null; tipo_movimento: string | null; origem_nome: string | null; destino_nome: string | null;
  itens: { produto_id: number; nome: string; condicao: string | null; quantidade: number }[] | null; codigo_rastreio?: string | null;
};
type Cab = {
  id: number; tipo: string; status: string; situacao: string; chamado_url: string | null; sla_dias: number | null; sla_data: string | null;
  finalizado_em: string | null; unidade_id: number | null; criado_em: string | null; codigo_rastreio?: string | null;
};

const dataHora = (d: string) => new Date(d).toLocaleString("pt-BR", { day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit", timeZone: "America/Sao_Paulo" }).replace(",", "");
const hw = (url: string) => url.match(/HW-\d+/i)?.[0].toUpperCase() ?? "abrir chamado";
const iniciais = (n: string | null) => (n ?? "?").split(/\s+/).filter(Boolean).slice(0, 2).map((p) => p[0]!.toUpperCase()).join("");
// Cor, ícone e título de cada evento.
const EV: Record<string, { cor: string; icone: string; titulo: string }> = {
  aberta: { cor: "bg-slate-400", icone: "●", titulo: "Aberta" },
  em_compra: { cor: "bg-yellow-400", icone: "$", titulo: "Em compra" },
  aceita: { cor: "bg-sky-500", icone: "✓", titulo: "Aceita" },
  responsavel_trocado: { cor: "bg-violet-500", icone: "⇄", titulo: "Responsável trocado" },
  movimento: { cor: "bg-indigo-400", icone: "↦", titulo: "Movimento" },
  finalizada: { cor: "bg-emerald-500", icone: "✔", titulo: "Finalizada" },
  cancelada: { cor: "bg-red-500", icone: "✕", titulo: "Cancelada" },
  separacao_concluida: { cor: "bg-teal-500", icone: "☑", titulo: "Separação concluída" },
  envio_concluido: { cor: "bg-emerald-600", icone: "✉", titulo: "Enviado para transporte" },
  transporte_concluido: { cor: "bg-emerald-700", icone: "⛟", titulo: "Transporte concluído" },
  retirada_confirmada: { cor: "bg-emerald-600", icone: "✔", titulo: "Retirada confirmada" },
  voltou_etapa: { cor: "bg-amber-500", icone: "↩", titulo: "Voltou etapa" },
  separacao_parcial: { cor: "bg-orange-400", icone: "◐", titulo: "Separação parcial" },
  entrega_parcial: { cor: "bg-orange-500", icone: "✉", titulo: "Entrega parcial" },
  restante_retomado: { cor: "bg-sky-500", icone: "↻", titulo: "Restante retomado" },
  nf_solicitada: { cor: "bg-violet-400", icone: "✎", titulo: "NF solicitada" },
  destino_definido: { cor: "bg-teal-600", icone: "➜", titulo: "Destino definido" },
  obs_estoque: { cor: "bg-slate-500", icone: "✎", titulo: "Obs. do estoque" },
  editada: { cor: "bg-sky-400", icone: "✎", titulo: "Editada" },
  item_trocado: { cor: "bg-sky-600", icone: "⇄", titulo: "Item trocado" },
};
const SENTIDO = (tipo: string) => ["envio_dispositivo", "enviar_cliente", "enviar_dedicado"].includes(tipo) ? "Envio" : ["separacao_retirada", "retirar_dedicado"].includes(tipo) ? "Retirada" : tipo === "separacao" ? "Separação" : "Transferência";

// Botão "Ver trajeto": abre o painel lateral (tela cheia no celular) com a linha do tempo da operação.
export function TrajetoBotao({ solicitacaoId, movimentacaoId, cliente, rotulo = "Ver trajeto" }: { solicitacaoId?: number | null; movimentacaoId: number; cliente?: string | null; rotulo?: string }) {
  const [aberto, setAberto] = useState(false);
  return (
    <>
      <button type="button" className="text-xs text-marinho-700 underline" onClick={() => setAberto(true)}>{rotulo}</button>
      {aberto && <Painel solicitacaoId={solicitacaoId ?? null} movimentacaoId={movimentacaoId} cliente={cliente ?? null} fechar={() => setAberto(false)} />}
    </>
  );
}

function Painel({ solicitacaoId, movimentacaoId, cliente, fechar }: { solicitacaoId: number | null; movimentacaoId: number; cliente: string | null; fechar: () => void }) {
  useEffect(() => {
    const esc = (e: KeyboardEvent) => { if (e.key === "Escape") fechar(); };
    document.addEventListener("keydown", esc);
    return () => document.removeEventListener("keydown", esc);
  }, [fechar]);
  return (
    <div className="fixed inset-0 z-50 flex justify-end bg-black/30" onClick={fechar}>
      <aside className="h-full w-full overflow-y-auto bg-white p-4 shadow-xl sm:max-w-md" onClick={(e) => e.stopPropagation()} aria-label="Trajeto da operação">
        <div className="flex items-start justify-between gap-2">
          <h2 className="text-lg font-semibold text-marinho-900">Trajeto da operação</h2>
          <button type="button" className="btn-sec px-2 py-1" onClick={fechar} aria-label="Fechar">✕</button>
        </div>
        <TrajetoConteudo solicitacaoId={solicitacaoId} movimentacaoId={movimentacaoId} cliente={cliente} />
      </aside>
    </div>
  );
}

// Conteúdo do trajeto (cabeçalho da operação, resumo e linha do tempo): usado no painel e no modo visualização do card.
// Sem movimentacaoId, busca só pela solicitação.
export function TrajetoConteudo({ solicitacaoId, movimentacaoId, cliente, semCabecalho }: { solicitacaoId: number | null; movimentacaoId?: number | null; cliente: string | null; semCabecalho?: boolean }) {
  const [eventos, setEventos] = useState<Evento[] | null>(null);
  const [cab, setCab] = useState<Cab | null>(null);
  const [erro, setErro] = useState("");
  useEffect(() => {
    const sb = supabaseBrowser();
    const q = sb.from("operacao_linha_tempo").select("*");
    (solicitacaoId ? q.eq("solicitacao_id", solicitacaoId) : q.eq("movimentacao_id", movimentacaoId ?? 0)).order("quando").order("ordem")
      .then(({ data, error }) => { if (error) setErro(error.message); else setEventos((data ?? []) as Evento[]); });
    if (solicitacaoId) sb.from("solicitacao_acoes").select("id,tipo,status,situacao,chamado_url,sla_dias,sla_data,finalizado_em,unidade_id,criado_em,codigo_rastreio").eq("id", solicitacaoId).maybeSingle()
      .then(({ data }) => setCab(data as Cab | null));
  }, [solicitacaoId, movimentacaoId]);

  const aberta = eventos?.find((e) => e.evento === "aberta");
  const fim = eventos?.find((e) => ["finalizada", "cancelada", "envio_concluido", "retirada_confirmada"].includes(e.evento));
  const primeiro = eventos?.[0];
  const slaOk = cab?.sla_data && cab.finalizado_em ? cab.finalizado_em.slice(0, 10) <= cab.sla_data : null;

  return (
    <div>
        {semCabecalho ? null : cab ? (
          <div className="mt-3 space-y-1 rounded-lg border border-slate-200 p-3 text-sm">
            <div className="flex flex-wrap items-center gap-2">
              <span className={`rounded-md px-2 py-0.5 text-xs font-bold text-white ${SENTIDO(cab.tipo) === "Envio" ? "bg-sky-600" : SENTIDO(cab.tipo) === "Retirada" ? "bg-orange-500" : "bg-slate-600"}`}>{SENTIDO(cab.tipo)}</span>
              <strong>{cliente ?? "-"}</strong>
              <span className="text-xs text-slate-500">{TIPOS_PEDIDO[cab.tipo] ?? cab.tipo} #{cab.id}</span>
            </div>
            <div className="flex flex-wrap gap-x-3 gap-y-1 text-xs">
              <span className="rounded-full bg-slate-100 px-2 py-0.5">{SITUACOES[cab.situacao] ?? cab.situacao}</span>
              {cab.chamado_url && <a className="text-marinho-700 underline" href={cab.chamado_url} target="_blank" rel="noreferrer">{hw(cab.chamado_url)}</a>}
              {cab.codigo_rastreio && <span>Rastreio <strong>{cab.codigo_rastreio}</strong></span>}
              {cab.sla_dias != null && (
                <span className={slaOk === false ? "font-medium text-marca-700" : slaOk ? "text-emerald-700" : "text-slate-600"}>
                  SLA {cab.sla_dias} {cab.sla_dias === 1 ? "dia útil" : "dias úteis"}{cab.sla_data && ` · até ${cab.sla_data.split("-").reverse().join("/")}`}{slaOk === true && " · cumprido"}{slaOk === false && " · atrasado"}
                </span>
              )}
            </div>
          </div>
        ) : !solicitacaoId && <p className="mt-3 text-sm text-slate-600">Movimento avulso (sem solicitação).</p>}

        {eventos && eventos.length > 0 && (
          <p className="mt-3 text-xs text-slate-600">
            {aberta ? `Aberta por ${aberta.usuario_nome ?? "-"} em ${dataHora(aberta.quando)}` : primeiro && `Registrado por ${primeiro.usuario_nome ?? "-"} em ${dataHora(primeiro.quando)}`}
            {fim && ` · ${fim.evento === "cancelada" ? "Cancelada" : "Finalizada"} por ${fim.usuario_nome ?? "-"} em ${dataHora(fim.quando)}`}
          </p>
        )}
        {erro && <p className="mt-3 text-sm text-marca-700">{erro}</p>}
        {!eventos && !erro && <p className="mt-3 text-sm text-slate-500">Carregando…</p>}

        <ol className="mt-4">
          {(eventos ?? []).map((e, k) => {
            const ev = EV[e.evento] ?? EV.movimento;
            return (
              <li key={k}>
                <div className="flex gap-3">
                  <div className="flex flex-col items-center">
                    <span className={`flex h-7 w-7 items-center justify-center rounded-full text-xs font-bold text-white ${ev.cor}`} aria-hidden>{ev.icone}</span>
                    {k < eventos!.length - 1 && <span className="w-0.5 grow bg-slate-200" />}
                  </div>
                  <div className="min-w-0 pb-3 text-sm">
                    <p className="font-medium">{e.evento === "movimento" ? (e.tipo_movimento ? TIPOS[e.tipo_movimento] ?? e.tipo_movimento : ev.titulo) : ev.titulo}</p>
                    <p className="flex items-center gap-1.5 text-xs text-slate-500">
                      <span className="flex h-5 w-5 items-center justify-center rounded-full bg-slate-200 text-[10px] font-semibold text-slate-700">{iniciais(e.usuario_nome)}</span>
                      {e.usuario_nome ?? "-"} · {dataHora(e.quando)}
                    </p>
                    {e.detalhe && <p className="text-xs text-slate-700">{e.detalhe}</p>}
                    {e.codigo_rastreio && <p className="text-xs text-slate-700">Rastreio <strong>{e.codigo_rastreio}</strong></p>}
                    {(e.origem_nome || e.destino_nome) && <p className="text-xs text-slate-700">{[e.origem_nome, e.destino_nome].filter(Boolean).join(" → ")}</p>}
                    {e.itens && e.itens.length > 0 && (
                      <ul className="mt-1 text-xs text-slate-600">
                        {e.itens.map((i, j) => <li key={j}>{i.quantidade}× {i.nome}{i.condicao && i.condicao !== "novo" ? ` (${CHIPS[i.condicao] ?? i.condicao})` : ""}</li>)}
                      </ul>
                    )}
                  </div>
                </div>
              </li>
            );
          })}
        </ol>
    </div>
  );
}
