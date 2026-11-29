"use client";
import { useState } from "react";

// Número do chamado (HW-xxxx tirado do link) em destaque no cabeçalho do card: abre o link e copia o número.
// Fica dentro do <summary>: os cliques não abrem nem fecham o card.
export function ChamadoPilula({ url }: { url: string | null }) {
  const [copiado, setCopiado] = useState(false);
  const hw = url?.match(/HW-?\d+/i)?.[0].toUpperCase().replace(/^HW-?/, "HW-");
  if (!url) return <span className="rounded-full bg-slate-100 px-3 py-1 font-mono text-sm font-semibold text-slate-500">Sem chamado</span>;
  const parar = (e: React.MouseEvent) => e.stopPropagation();
  return (
    <span className="inline-flex items-center overflow-hidden rounded-full border border-marinho-700 bg-white font-mono text-sm font-bold text-marinho-900">
      <a href={url} target="_blank" rel="noreferrer" onClick={parar} title="Abrir o chamado em nova aba"
        className="inline-flex items-center gap-1.5 px-3 py-1 hover:bg-slate-50">
        <svg viewBox="0 0 24 24" className="h-4 w-4" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden>
          <path d="M3 8a2 2 0 0 0 2-2h14a2 2 0 0 0 2 2v2a2 2 0 0 0 0 4v2a2 2 0 0 0-2 2H5a2 2 0 0 0-2-2v-2a2 2 0 0 0 0-4z" /><path d="M14 6v12" strokeDasharray="2 2" />
        </svg>
        # {hw ?? "Abrir chamado"}
      </a>
      {hw && (
        <button type="button" title="Copiar o número" aria-label={`Copiar ${hw}`}
          className="border-l border-marinho-700 px-2 py-1 text-xs font-sans font-medium hover:bg-slate-50"
          onClick={(e) => {
            e.preventDefault(); e.stopPropagation();
            try { void navigator.clipboard?.writeText(hw).then(() => { setCopiado(true); setTimeout(() => setCopiado(false), 1500); }); } catch { /* sem área de transferência */ }
          }}>{copiado ? "Copiado" : "Copiar"}</button>
      )}
    </span>
  );
}
