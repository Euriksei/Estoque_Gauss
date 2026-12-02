"use client";
import { useEffect, useRef, useState } from "react";

// Botão "?" ao lado do título: abre um painel com as instruções da tela (fecha no X, no Esc ou ao clicar fora).
// Texto longo vai em páginas (paginas): uma por vez, "Página X de N", Anterior/Continuar, bolinhas clicáveis e ←/→.
export function Ajuda({ titulo, children, paginas }: { titulo: string; children?: React.ReactNode; paginas?: React.ReactNode[] }) {
  const [aberto, setAberto] = useState(false);
  const [pag, setPag] = useState(0);
  const ref = useRef<HTMLSpanElement>(null);
  const lista = paginas && paginas.length > 0 ? paginas : [children];
  const n = lista.length;
  useEffect(() => {
    if (!aberto) return;
    const tecla = (e: KeyboardEvent) => {
      if (e.key === "Escape") setAberto(false);
      else if (n > 1 && e.key === "ArrowRight") setPag((p) => Math.min(n - 1, p + 1));
      else if (n > 1 && e.key === "ArrowLeft") setPag((p) => Math.max(0, p - 1));
    };
    const fora = (e: MouseEvent) => { if (ref.current && !ref.current.contains(e.target as Node)) setAberto(false); };
    document.addEventListener("keydown", tecla);
    document.addEventListener("mousedown", fora);
    return () => { document.removeEventListener("keydown", tecla); document.removeEventListener("mousedown", fora); };
  }, [aberto, n]);
  const abrir = () => { if (!aberto) setPag(0); setAberto(!aberto); };
  return (
    <span ref={ref} className="relative inline-flex">
      <button type="button" aria-label={`Ajuda: ${titulo}`} aria-expanded={aberto} onClick={abrir}
        className="flex h-6 w-6 items-center justify-center rounded-full border border-slate-300 bg-white text-sm font-bold text-marinho-700 hover:bg-slate-50">?</button>
      {aberto && (
        <div role="dialog" aria-label={`Ajuda: ${titulo}`}
          className="animate-pop motion-reduce:animate-none absolute left-0 top-8 z-40 flex max-h-[70vh] w-[min(28rem,calc(100vw-2rem))] flex-col rounded-lg border border-slate-200 bg-white text-left text-sm font-normal text-slate-700 shadow-xl">
          <div className="flex items-start justify-between gap-2 px-4 pt-4">
            <strong className="text-marinho-900">{titulo}</strong>
            <span className="flex items-center gap-3">
              {n > 1 && <span className="text-xs text-slate-500">Página {pag + 1} de {n}</span>}
              <button type="button" className="text-slate-500 hover:text-slate-800" aria-label="Fechar" onClick={() => setAberto(false)}>✕</button>
            </span>
          </div>
          <div key={pag} className="animate-fade-in min-h-0 flex-1 space-y-2 overflow-y-auto px-4 py-2 motion-reduce:animate-none">{lista[pag]}</div>
          {n > 1 && (
            <div className="flex items-center justify-between gap-2 border-t border-slate-100 px-4 py-2">
              <button type="button" className="text-sm text-marinho-700 disabled:invisible" disabled={pag === 0} onClick={() => setPag(pag - 1)}>← Anterior</button>
              <span className="flex items-center gap-1.5" role="tablist" aria-label="Páginas">
                {lista.map((_, k) => (
                  <button key={k} type="button" role="tab" aria-selected={k === pag} aria-label={`Página ${k + 1}`} onClick={() => setPag(k)}
                    className={`h-2 rounded-full transition-all duration-200 motion-reduce:transition-none ${k === pag ? "w-5 bg-marinho-700" : "w-2 bg-slate-300 hover:bg-slate-400"}`} />
                ))}
              </span>
              {pag < n - 1
                ? <button type="button" className="btn px-3 py-1 text-sm" onClick={() => setPag(pag + 1)}>Continuar →</button>
                : <button type="button" className="btn-sec px-3 py-1 text-sm" onClick={() => setAberto(false)}>Fechar</button>}
            </div>
          )}
          {n === 1 && <div className="pb-2" />}
        </div>
      )}
    </span>
  );
}
