"use client";
import { useEffect, useRef, useState } from "react";

// Painel de etapas da tela Solicitações: faixa de chips (ícone, nome, contagem) na ordem do fluxo; uma etapa
// aberta por vez (ou "Todas"). Também tem o "Só as minhas": as contagens seguem o filtro.
// A escolha da etapa e do "Só as minhas" ficam no localStorage (com try/catch).
export type Etapa = { id: string; titulo: string; total: number; minhas: number; conteudo: React.ReactNode; final?: boolean };

// Cores por etapa (classes literais para o Tailwind): fundo clarinho, ativo um pouco mais forte com borda
// e sombra da cor, badge da contagem e o traço animado da etapa ativa.
const COR: Record<string, { txt: string; fundo: string; ativo: string; num: string; traco: string }> = {
  pendentes: { txt: "text-blue-800", fundo: "bg-blue-50/60 border-blue-100", ativo: "bg-blue-100 border-blue-400 shadow-blue-200/70", num: "bg-blue-600", traco: "bg-blue-500" },
  em_compra: { txt: "text-amber-800", fundo: "bg-amber-50/60 border-amber-100", ativo: "bg-amber-100 border-amber-400 shadow-amber-200/70", num: "bg-amber-500", traco: "bg-amber-500" },
  em_producao: { txt: "text-indigo-800", fundo: "bg-indigo-50/60 border-indigo-100", ativo: "bg-indigo-100 border-indigo-400 shadow-indigo-200/70", num: "bg-indigo-600", traco: "bg-indigo-500" },
  separados: { txt: "text-violet-800", fundo: "bg-violet-50/60 border-violet-100", ativo: "bg-violet-100 border-violet-400 shadow-violet-200/70", num: "bg-violet-600", traco: "bg-violet-500" },
  aguardando_nf: { txt: "text-orange-800", fundo: "bg-orange-50/60 border-orange-100", ativo: "bg-orange-100 border-orange-400 shadow-orange-200/70", num: "bg-orange-500", traco: "bg-orange-500" },
  em_transporte: { txt: "text-sky-800", fundo: "bg-sky-50/60 border-sky-100", ativo: "bg-sky-100 border-sky-400 shadow-sky-200/70", num: "bg-sky-600", traco: "bg-sky-500" },
  aguardando_retirada: { txt: "text-cyan-800", fundo: "bg-cyan-50/60 border-cyan-100", ativo: "bg-cyan-100 border-cyan-400 shadow-cyan-200/70", num: "bg-cyan-600", traco: "bg-cyan-500" },
  encerradas_parcialmente: { txt: "text-orange-900", fundo: "bg-orange-100/50 border-orange-200", ativo: "bg-orange-200 border-orange-600 shadow-orange-300/70", num: "bg-orange-700", traco: "bg-orange-700" },
  concluidas: { txt: "text-emerald-800", fundo: "bg-emerald-50/60 border-emerald-100", ativo: "bg-emerald-100 border-emerald-400 shadow-emerald-200/70", num: "bg-emerald-600", traco: "bg-emerald-500" },
  canceladas: { txt: "text-slate-600", fundo: "bg-slate-50 border-slate-200", ativo: "bg-slate-200 border-slate-400 shadow-slate-300/70", num: "bg-slate-500", traco: "bg-slate-500" },
  todas: { txt: "text-marinho-900", fundo: "bg-white border-slate-200", ativo: "bg-slate-100 border-marinho-700 shadow-slate-300/70", num: "bg-marinho-700", traco: "bg-marinho-700" },
};
const ICONE: Record<string, React.ReactNode> = {
  pendentes: <><circle cx="12" cy="12" r="8" /><path d="M12 8v4l3 2" /></>,
  em_compra: <><path d="M4 5h2l2 10h10l2-7H7" /><circle cx="10" cy="19" r="1.4" /><circle cx="17" cy="19" r="1.4" /></>,
  em_producao: <><path d="M9 4h6v3H9z" /><path d="M6 6h12v14H6z" /><path d="M9 12l2 2 4-4" /></>,
  separados: <><path d="M3 8l9-4 9 4-9 4z" /><path d="M3 8v8l9 4 9-4V8" /></>,
  aguardando_nf: <><path d="M7 3h7l4 4v14H7z" /><path d="M14 3v4h4" /><path d="M10 13h5M10 17h5" /></>,
  em_transporte: <><path d="M3 7h11v9H3z" /><path d="M14 10h4l3 3v3h-7z" /><circle cx="7" cy="18" r="1.6" /><circle cx="17" cy="18" r="1.6" /></>,
  aguardando_retirada: <><circle cx="9" cy="6" r="2.5" /><path d="M5 21v-6a4 4 0 0 1 8 0v6" /><path d="M15 12h6v7h-6z" /></>,
  encerradas_parcialmente: <><circle cx="12" cy="12" r="8" /><path d="M12 4a8 8 0 0 1 0 16z" fill="currentColor" /></>,
  concluidas: <><circle cx="12" cy="12" r="8" /><path d="M8 12l3 3 5-6" /></>,
  canceladas: <><circle cx="12" cy="12" r="8" /><path d="M9 9l6 6M15 9l-6 6" /></>,
  todas: <><path d="M4 6h16M4 12h16M4 18h16" /></>,
};
const CHAVE_ETAPA = "solicitacoes:etapa";
const CHAVE_MINHAS = "solicitacoes:so-minhas";

export function PainelEtapas({ etapas, padrao, totalMinhas, busca, forcar, children }: {
  etapas: Etapa[]; padrao: string; totalMinhas: number;
  busca?: React.ReactNode; // formulário de busca (fica junto do "Só as minhas")
  forcar?: string | null; // etapa a abrir sem mexer na escolha guardada (ex.: busca com resultado)
  children?: React.ReactNode; // avisos acima da faixa
}) {
  const [ativa, setAtiva] = useState(forcar ?? padrao);
  const [so, setSo] = useState(false);
  const faixa = useRef<HTMLDivElement>(null);
  useEffect(() => {
    try {
      setSo(localStorage.getItem(CHAVE_MINHAS) === "1");
      const v = localStorage.getItem(CHAVE_ETAPA);
      if (!forcar && v && (v === "todas" || etapas.some((e) => e.id === v))) setAtiva(v);
    } catch { /* sem localStorage */ }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  useEffect(() => { if (forcar) setAtiva(forcar); }, [forcar]);
  // O chip ativo fica visível na faixa (celular).
  useEffect(() => {
    faixa.current?.querySelector<HTMLElement>(`[data-etapa="${ativa}"]`)?.scrollIntoView({ block: "nearest", inline: "nearest" });
  }, [ativa]);

  const escolher = (id: string) => {
    setAtiva(id);
    try { localStorage.setItem(CHAVE_ETAPA, id); } catch { /* sem localStorage */ }
  };
  const alternarMinhas = () => {
    const v = !so;
    setSo(v);
    try { localStorage.setItem(CHAVE_MINHAS, v ? "1" : "0"); } catch { /* sem localStorage */ }
  };
  const conta = (e: Etapa) => (so ? e.minhas : e.total);
  const fluxo = etapas.filter((e) => !e.final);
  const finais = etapas.filter((e) => e.final);

  const chip = (id: string, titulo: string, n: number | null, apagado = false) => {
    const c = COR[id] ?? COR.todas;
    const sel = ativa === id;
    return (
      <button key={id} type="button" data-etapa={id} onClick={() => escolher(id)} aria-pressed={sel}
        className={`group relative flex shrink-0 snap-start items-center gap-2 overflow-hidden rounded-xl border px-3 py-2 text-sm font-medium leading-none
          transition-all duration-200 ease-out focus:outline-none focus-visible:ring-2 focus-visible:ring-marinho-700/40 motion-reduce:transition-none motion-reduce:transform-none
          ${c.txt} ${sel ? `${c.ativo} -translate-y-0.5 shadow-md` : `${c.fundo} shadow-sm hover:-translate-y-px hover:shadow`}
          ${!sel && (n === 0 || apagado) ? "opacity-60 hover:opacity-100" : ""}`}>
        <svg viewBox="0 0 24 24" className="h-4 w-4 shrink-0" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden>{ICONE[id]}</svg>
        <span className="whitespace-nowrap">{titulo}</span>
        {n !== null && (
          <span className={`inline-flex h-5 min-w-5 items-center justify-center rounded-full px-1.5 text-xs font-bold tabular-nums text-white ${n === 0 ? "bg-slate-300" : c.num}`}>{n}</span>
        )}
        {/* traço da etapa ativa: cresce do centro */}
        <span aria-hidden className={`absolute inset-x-3 bottom-0 h-0.5 origin-center rounded-full ${c.traco} transition-transform duration-300 ease-out motion-reduce:transition-none ${sel ? "scale-x-100" : "scale-x-0"}`} />
      </button>
    );
  };

  const titulo = (e: Etapa) => (
    <h2 className={`flex items-center gap-2 font-semibold ${(COR[e.id] ?? COR.todas).txt}`}>{e.titulo}
      <span className="rounded-full bg-slate-100 px-2 py-0.5 text-xs tabular-nums text-slate-600">{conta(e)}</span></h2>
  );

  return (
    <div className={`space-y-4 ${so ? "[&_[data-minha='0']]:hidden" : ""}`}>
      <div className="flex flex-wrap items-center gap-3">
        <button type="button" role="switch" aria-checked={so} onClick={alternarMinhas}
          className={`inline-flex items-center gap-2 rounded-full border px-3 py-1.5 text-sm font-medium ${so ? "border-marca-500 bg-marca-500 text-white" : "border-slate-300 bg-white text-slate-700"}`}>
          <span className={`h-3 w-3 rounded-full ${so ? "bg-white" : "bg-slate-300"}`} aria-hidden />
          Só as minhas
        </button>
        <span className="text-sm text-slate-600">Você é responsável por <strong>{totalMinhas}</strong> {totalMinhas === 1 ? "solicitação em aberto" : "solicitações em aberto"}</span>
      </div>
      {busca}
      {children}
      <div ref={faixa} role="toolbar" aria-label="Etapas"
        className="-mx-4 flex snap-x snap-mandatory items-center gap-1.5 overflow-x-auto px-4 pb-2 pt-1 [scrollbar-width:thin] sm:mx-0 sm:px-0">
        {fluxo.map((e, k) => (
          <span key={e.id} className="flex shrink-0 snap-start items-center gap-1.5">
            {k > 0 && (
              <svg viewBox="0 0 24 24" className="h-3.5 w-3.5 shrink-0 text-slate-300" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" aria-hidden><path d="M9 6l6 6-6 6" /></svg>
            )}
            {chip(e.id, e.titulo, conta(e))}
          </span>
        ))}
        <span className="ml-auto flex shrink-0 items-center gap-2 pl-3">
          <span className="mr-1 h-8 w-px shrink-0 bg-slate-200" aria-hidden />
          {finais.map((e) => chip(e.id, e.titulo, conta(e), true))}
          {chip("todas", "Todas", null, true)}
        </span>
      </div>
      <div key={ativa} className="animate-fade-in space-y-3 motion-reduce:animate-none">
        {ativa === "todas"
          ? etapas.map((e) => (
            <section key={e.id} className="space-y-3">
              {titulo(e)}
              {e.conteudo}
            </section>
          ))
          : etapas.filter((e) => e.id === ativa).map((e) => <section key={e.id} className="space-y-3">{titulo(e)}{e.conteudo}</section>)}
      </div>
    </div>
  );
}
