"use client";
import Link from "next/link";

// Atalho para a Declaração de conteúdo (página de impressão). No card recolhido vira só o ícone; o clique não abre o modal.
export function LinkDeclaracao({ id, icone }: { id: number; icone?: boolean }) {
  const svg = (
    <svg viewBox="0 0 24 24" className="h-4 w-4" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden>
      <path d="M6 3h9l4 4v14H6z" /><path d="M14 3v5h5" /><path d="M9 13h6M9 17h6" />
    </svg>
  );
  return (
    <Link href={`/solicitacoes/${id}/declaracao`} onClick={(e) => e.stopPropagation()} title="Declaração de conteúdo"
      className={icone ? "inline-flex h-7 w-7 items-center justify-center rounded-full border border-slate-300 bg-white text-marinho-700 hover:bg-slate-50" : "btn-sec inline-flex items-center gap-1.5"}>
      {svg}{!icone && "Declaração de conteúdo"}
    </Link>
  );
}
