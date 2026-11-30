"use client";
import { useEffect, useState } from "react";
import { TrajetoConteudo } from "@/components/Trajeto";

// Card sempre recolhido na lista; clicar em qualquer parte abre o modo visualização (modal grande no desktop,
// tela cheia no celular) com o conteúdo completo, as ações e a linha do tempo do trajeto.
// Fecha ao clicar fora, no X ou com Esc. Elementos que não devem abrir o modal (chamado, responsável) usam stopPropagation.
// O modal fica fora do card (irmão), para o clique no fundo não reabrir o card.
export function CardVisualizacao({ cabecalho, corpo, className, titulo, solicitacaoId, movimentacaoId, cliente, dados }: {
  cabecalho: React.ReactNode; corpo: React.ReactNode; className?: string; titulo: string;
  solicitacaoId: number | null; movimentacaoId?: number | null; cliente: string | null;
  dados?: Record<string, string>; // data-* do card (ex.: data-minha para o filtro "Só as minhas")
}) {
  const [aberto, setAberto] = useState(false);
  useEffect(() => {
    if (!aberto) return;
    const esc = (e: KeyboardEvent) => { if (e.key === "Escape") setAberto(false); };
    document.addEventListener("keydown", esc);
    const overflow = document.body.style.overflow;
    document.body.style.overflow = "hidden"; // a rolagem fica dentro do modal
    return () => { document.removeEventListener("keydown", esc); document.body.style.overflow = overflow; };
  }, [aberto]);
  const attrs = Object.fromEntries(Object.entries(dados ?? {}).map(([k, v]) => [`data-${k}`, v]));
  return (
    <>
      <div role="button" tabIndex={0} {...attrs} aria-label={`Abrir ${titulo}`} className={`cursor-pointer transition hover:shadow-md ${className ?? ""}`}
        onClick={() => setAberto(true)} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); setAberto(true); } }}>
        {cabecalho}
      </div>
      {aberto && (
        <div className="fixed inset-0 z-50 flex items-stretch justify-center bg-black/50 sm:items-center sm:p-4" onClick={() => setAberto(false)}>
          <div role="dialog" aria-modal="true" aria-label={titulo} onClick={(e) => e.stopPropagation()}
            className="h-full w-full overflow-y-auto bg-white p-4 text-sm shadow-2xl sm:h-auto sm:max-h-[90vh] sm:max-w-3xl sm:rounded-xl sm:p-5">
            <div className="mb-3 flex items-start justify-between gap-2">
              <h2 className="text-lg font-semibold text-marinho-900">{titulo}</h2>
              <button type="button" className="btn-sec px-2 py-1" onClick={() => setAberto(false)} aria-label="Fechar">✕</button>
            </div>
            {cabecalho}
            {corpo}
            <section className="mt-5 border-t border-slate-100 pt-3">
              <h3 className="font-medium text-marinho-900">Trajeto</h3>
              <TrajetoConteudo solicitacaoId={solicitacaoId} movimentacaoId={movimentacaoId} cliente={cliente} semCabecalho />
            </section>
          </div>
        </div>
      )}
    </>
  );
}
