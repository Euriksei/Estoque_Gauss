"use client";
import { useEffect, useRef, useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { useAtualizacaoAutomatica } from "@/lib/atualizacao";

// Botão ↻ do cabeçalho + atualização automática da tela (Realtime, foco da aba e a cada 60 s).
// Usa router.refresh(): só os dados do servidor são recarregados; modal aberto e formulário em edição continuam.
// Pill discreto: o ícone gira enquanto atualiza e vira um check verde rápido ao terminar; "Atualizado há X s"
// ao lado no desktop (no celular, só no tooltip).
export function Recarregar({ tabelas }: { tabelas: string[] }) {
  const router = useRouter();
  const [pendente, iniciar] = useTransition();
  const [ultima, setUltima] = useState(() => Date.now());
  const [agora, setAgora] = useState(() => Date.now());
  const [ok, setOk] = useState(false);
  const antes = useRef(false);
  const atualizar = () => iniciar(() => { router.refresh(); });
  // Automático: se já tem um refresh em andamento, não empilha outro; faz um só quando ele terminar.
  const emCurso = useRef(false);
  const deNovo = useRef(false);
  emCurso.current = pendente;
  useAtualizacaoAutomatica(tabelas, () => { if (emCurso.current) deNovo.current = true; else atualizar(); });
  useEffect(() => { if (!pendente && deNovo.current) { deNovo.current = false; atualizar(); } }, [pendente]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => { const t = setInterval(() => setAgora(Date.now()), 5000); return () => clearInterval(t); }, []);
  // Terminou de atualizar: marca a hora e mostra o check por um instante.
  useEffect(() => {
    if (antes.current && !pendente) {
      const t0 = Date.now();
      setUltima(t0); setAgora(t0); setOk(true);
      const t = setTimeout(() => setOk(false), 1200);
      antes.current = pendente;
      return () => clearTimeout(t);
    }
    antes.current = pendente;
  }, [pendente]);
  const s = Math.max(0, Math.round((agora - ultima) / 1000));
  const ha = pendente ? "Atualizando..." : `Atualizado há ${s < 60 ? `${s} s` : `${Math.floor(s / 60)} min`}`;
  return (
    <button type="button" onClick={atualizar} onMouseEnter={() => setAgora(Date.now())} disabled={pendente}
      title={ha} aria-label={`Atualizar (${ha.toLowerCase()})`}
      className="inline-flex items-center gap-1.5 rounded-full border border-slate-200 bg-white px-2.5 py-1 text-xs font-normal text-slate-500 shadow-sm transition-colors duration-150
        hover:border-slate-300 hover:bg-slate-50 hover:text-marinho-900 focus:outline-none focus-visible:ring-2 focus-visible:ring-marinho-700/40 disabled:cursor-wait motion-reduce:transition-none">
      <span className="relative inline-flex h-4 w-4 items-center justify-center">
        {ok ? (
          <svg viewBox="0 0 24 24" className="animate-pop h-4 w-4 text-emerald-600 motion-reduce:animate-none" fill="none" stroke="currentColor" strokeWidth="2.5" strokeLinecap="round" strokeLinejoin="round" aria-hidden><path d="M5 12l5 5 9-10" /></svg>
        ) : (
          <svg viewBox="0 0 24 24" className={`h-4 w-4 ${pendente ? "animate-spin [animation-duration:900ms] motion-reduce:animate-none" : ""}`} fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden>
            <path d="M21 12a9 9 0 1 1-2.6-6.4" /><path d="M21 4v5h-5" />
          </svg>
        )}
      </span>
      <span className="hidden tabular-nums sm:inline">{ha}</span>
    </button>
  );
}
