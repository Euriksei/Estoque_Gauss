"use client";
import { useEffect, useRef, useState } from "react";

// Botão "?" ao lado do título: abre um painel com as instruções da tela (fecha no X, no Esc ou ao clicar fora).
export function Ajuda({ titulo, children }: { titulo: string; children: React.ReactNode }) {
  const [aberto, setAberto] = useState(false);
  const ref = useRef<HTMLSpanElement>(null);
  useEffect(() => {
    if (!aberto) return;
    const esc = (e: KeyboardEvent) => { if (e.key === "Escape") setAberto(false); };
    const fora = (e: MouseEvent) => { if (ref.current && !ref.current.contains(e.target as Node)) setAberto(false); };
    document.addEventListener("keydown", esc);
    document.addEventListener("mousedown", fora);
    return () => { document.removeEventListener("keydown", esc); document.removeEventListener("mousedown", fora); };
  }, [aberto]);
  return (
    <span ref={ref} className="relative inline-flex">
      <button type="button" aria-label={`Ajuda: ${titulo}`} aria-expanded={aberto} onClick={() => setAberto(!aberto)}
        className="flex h-6 w-6 items-center justify-center rounded-full border border-slate-300 bg-white text-sm font-bold text-marinho-700 hover:bg-slate-50">?</button>
      {aberto && (
        <div role="dialog" aria-label={`Ajuda: ${titulo}`}
          className="animate-pop motion-reduce:animate-none absolute left-0 top-8 z-40 w-[min(26rem,calc(100vw-2rem))] rounded-lg border border-slate-200 bg-white p-4 text-left text-sm font-normal text-slate-700 shadow-xl">
          <div className="mb-2 flex items-start justify-between gap-2">
            <strong className="text-marinho-900">{titulo}</strong>
            <button type="button" className="text-slate-500 hover:text-slate-800" aria-label="Fechar" onClick={() => setAberto(false)}>✕</button>
          </div>
          <div className="space-y-2">{children}</div>
        </div>
      )}
    </span>
  );
}
