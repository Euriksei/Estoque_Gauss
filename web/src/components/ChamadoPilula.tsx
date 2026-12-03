"use client";

// Número do chamado (HW-xxxx tirado do link) em destaque no cabeçalho do card: abre o link (sem botão de copiar).
// Fica dentro do <summary>: os cliques não abrem nem fecham o card.
export function ChamadoPilula({ url, grande }: { url: string | null; grande?: boolean }) {
  const hw = url?.match(/HW-?\d+/i)?.[0].toUpperCase().replace(/^HW-?/, "HW-");
  if (!url) return <span className="rounded-full bg-slate-100 px-3 py-1 font-mono text-sm font-semibold text-slate-500">Sem chamado</span>;
  const parar = (e: React.MouseEvent) => e.stopPropagation();
  return (
    <span className={`inline-flex items-center overflow-hidden rounded-full border bg-white font-mono font-bold text-marinho-900 ${grande ? "border-2 border-marinho-700 text-xl shadow-md ring-4 ring-marinho-700/10" : "border-marinho-700 text-sm"}`}>
      <a href={url} target="_blank" rel="noreferrer" onClick={parar} title="Abrir o chamado em nova aba"
        className={`inline-flex items-center gap-1.5 hover:bg-slate-50 ${grande ? "px-5 py-2" : "px-3 py-1"}`}>
        <svg viewBox="0 0 24 24" className={grande ? "h-6 w-6" : "h-4 w-4"} fill="none" stroke="currentColor" strokeWidth="2" aria-hidden>
          <path d="M3 8a2 2 0 0 0 2-2h14a2 2 0 0 0 2 2v2a2 2 0 0 0 0 4v2a2 2 0 0 0-2 2H5a2 2 0 0 0-2-2v-2a2 2 0 0 0 0-4z" /><path d="M14 6v12" strokeDasharray="2 2" />
        </svg>
        # {hw ?? "Abrir chamado"}
      </a>
    </span>
  );
}
