"use client";
import { Retratil } from "@/components/CardVisualizacao";
import { useEffect, useState } from "react";

// Seção com título clicável (seta + contagem). Lembra aberto/fechado no localStorage.
// forcar: abre a seção sem mexer na escolha guardada (ex.: busca com resultado nela).
export function SecaoRetratil({ id, titulo, total, inicial, forcar, children }: { id: string; titulo: string; total: number; inicial: boolean; forcar?: boolean; children: React.ReactNode }) {
  const chave = `secao:${id}`;
  const [aberta, setAberta] = useState(inicial);
  useEffect(() => {
    try { const v = localStorage.getItem(chave); if (v !== null) setAberta(v === "1"); } catch { /* sem localStorage */ }
  }, [chave]);
  const alternar = () => {
    const nova = !aberta;
    setAberta(nova);
    try { localStorage.setItem(chave, nova ? "1" : "0"); } catch { /* sem localStorage */ }
  };
  return (
    <section className="space-y-3">
      <button type="button" className="flex items-center gap-2 text-left font-medium" aria-expanded={forcar || aberta} onClick={alternar}>
        <span className={`w-3 text-xs text-slate-500 transition-transform duration-200 ease-out motion-reduce:transition-none ${forcar || aberta ? "rotate-90" : ""}`}>▸</span>
        {titulo} <span className="rounded-full bg-slate-100 px-2 py-0.5 text-xs text-slate-600">{total}</span>
      </button>
      <Retratil aberto={!!(forcar || aberta)}><div className="space-y-3 pt-1">{children}</div></Retratil>
    </section>
  );
}
