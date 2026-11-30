"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import { TrajetoConteudo } from "@/components/Trajeto";
import { EVENTO_ETAPA } from "@/lib/etapa";

// Card sempre recolhido na lista; clicar em qualquer parte abre o modo visualização (modal grande no desktop,
// tela cheia no celular) com o conteúdo completo, a linha do tempo (recolhível) e as ações num rodapé fixo.
// Fecha ao clicar fora, no X ou com Esc. Elementos que não devem abrir o modal (chamado, responsável) usam stopPropagation.
// O modal fica fora do card (irmão), para o clique no fundo não reabrir o card.
export function CardVisualizacao({ cabecalho, cabecalhoModal, corpo, rodape, className, titulo, solicitacaoId, movimentacaoId, cliente, dados }: {
  cabecalho: React.ReactNode; // card da lista
  cabecalhoModal?: React.ReactNode; // topo do modal (sem ele, repete o cabeçalho do card)
  corpo: React.ReactNode; rodape?: React.ReactNode; className?: string; titulo: string;
  solicitacaoId: number | null; movimentacaoId?: number | null; cliente: string | null;
  dados?: Record<string, string>; // data-* do card (ex.: data-minha para o filtro "Só as minhas")
}) {
  const [aberto, setAberto] = useState(false);
  const [saindo, setSaindo] = useState(false); // animação de saída antes de desmontar
  const [linhaAberta, setLinhaAberta] = useState(false);
  const [linhaMontada, setLinhaMontada] = useState(false); // o trajeto só busca os dados na 1ª abertura
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const fechar = useCallback(() => {
    if (timer.current) return;
    setSaindo(true);
    timer.current = setTimeout(() => { timer.current = null; setSaindo(false); setAberto(false); }, 180);
  }, []);
  useEffect(() => () => { if (timer.current) clearTimeout(timer.current); }, []);
  useEffect(() => {
    if (!aberto) return;
    const esc = (e: KeyboardEvent) => { if (e.key === "Escape") fechar(); };
    document.addEventListener("keydown", esc);
    window.addEventListener(EVENTO_ETAPA, fechar); // a etapa mudou: fecha e volta para a lista
    const overflow = document.body.style.overflow;
    document.body.style.overflow = "hidden"; // a rolagem fica dentro do modal
    return () => { document.removeEventListener("keydown", esc); window.removeEventListener(EVENTO_ETAPA, fechar); document.body.style.overflow = overflow; };
  }, [aberto, fechar]);
  const attrs = Object.fromEntries(Object.entries(dados ?? {}).map(([k, v]) => [`data-${k}`, v]));
  const temRodape = Array.isArray(rodape) ? rodape.some(Boolean) : !!rodape;
  return (
    <>
      <div role="button" tabIndex={0} {...attrs} aria-label={`Abrir ${titulo}`} className={`animate-fade-in cursor-pointer transition duration-200 ease-out hover:-translate-y-px hover:shadow-md motion-reduce:transform-none motion-reduce:transition-none ${className ?? ""}`}
        onClick={() => setAberto(true)} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); setAberto(true); } }}>
        {cabecalho}
      </div>
      {aberto && (
        <div className={`fixed inset-0 z-50 flex items-stretch justify-center bg-black/50 sm:items-center sm:p-6 ${saindo ? "animate-fade-out" : "animate-fade-in"} motion-reduce:animate-none`} onClick={fechar}>
          <div role="dialog" aria-modal="true" aria-label={titulo} onClick={(e) => e.stopPropagation()}
            className={`flex h-full w-full flex-col bg-white text-base shadow-2xl sm:h-auto sm:max-h-[90vh] sm:max-w-5xl sm:rounded-xl ${saindo ? "animate-slide-down-out sm:animate-scale-out" : "animate-slide-up sm:animate-scale-in"} motion-reduce:animate-none`}>
            <div className="flex-1 overflow-y-auto p-5 sm:p-7">
              <div className="mb-1 flex justify-end">
                <button type="button" className="btn-sec px-2 py-1" onClick={fechar} aria-label="Fechar">✕</button>
              </div>
              {cabecalhoModal ?? cabecalho}
              {corpo}
              <div className="mt-6 border-t border-slate-100 pt-3">
                <button type="button" aria-expanded={linhaAberta} className="font-semibold text-marinho-900"
                  onClick={() => { setLinhaMontada(true); setLinhaAberta(!linhaAberta); }}>
                  <span className={`mr-1 inline-block text-xs text-slate-500 transition-transform duration-200 ease-out motion-reduce:transition-none ${linhaAberta ? "rotate-90" : ""}`}>▸</span>Linha do tempo
                </button>
                <Retratil aberto={linhaAberta}>
                  {linhaMontada && <TrajetoConteudo solicitacaoId={solicitacaoId} movimentacaoId={movimentacaoId} cliente={cliente} semCabecalho />}
                </Retratil>
              </div>
            </div>
            {temRodape && (
              <div className="flex flex-wrap items-center justify-end gap-2 border-t border-slate-200 bg-slate-50 px-5 py-3 sm:rounded-b-xl">{rodape}</div>
            )}
          </div>
        </div>
      )}
    </>
  );
}

// Altura animada (grid-template-rows 0fr -> 1fr) + opacidade. Fechado, o conteúdo sai da ordem de foco (inert).
// Aberto e parado, o overflow fica visível (menus dentro dos cards não são cortados).
export function Retratil({ aberto, children }: { aberto: boolean; children: React.ReactNode }) {
  const [parado, setParado] = useState(aberto);
  useEffect(() => { if (!aberto) setParado(false); }, [aberto]);
  return (
    <div onTransitionEnd={(e) => { if (e.target === e.currentTarget && aberto) setParado(true); }}
      className={`grid transition-[grid-template-rows,opacity] duration-200 ease-out motion-reduce:transition-none ${aberto ? "grid-rows-[1fr] opacity-100" : "grid-rows-[0fr] opacity-0"}`}>
      <div className={`min-h-0 ${aberto && parado ? "overflow-visible" : "overflow-hidden"}`} {...(aberto ? {} : { inert: "" as unknown as boolean, "aria-hidden": true })}>{children}</div>
    </div>
  );
}
