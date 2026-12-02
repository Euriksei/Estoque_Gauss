"use client";
import { useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { avisarEAtualizar } from "@/lib/etapa";

// Nome do responsável clicável (admin e operador): abre um menu com "Assumir (eu)" e os admins/operadores ativos.
// Escolher salva na hora (definir_responsavel). Os cliques não abrem o modal do card (stopPropagation).
export function ResponsavelMenu({ id, nome, atual, eu, souEu, podeTrocar, usuarios }: {
  id: number; nome: string | null; atual: string | null; eu: string; souEu: boolean; podeTrocar: boolean;
  usuarios: { id: string; nome: string }[];
}) {
  const router = useRouter();
  const [aberto, setAberto] = useState(false);
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");
  const raiz = useRef<HTMLSpanElement>(null);
  useEffect(() => {
    if (!aberto) return;
    const fora = (e: MouseEvent) => { if (!raiz.current?.contains(e.target as Node)) setAberto(false); };
    const esc = (e: KeyboardEvent) => { if (e.key === "Escape") { e.stopPropagation(); setAberto(false); } };
    document.addEventListener("mousedown", fora);
    document.addEventListener("keydown", esc, true);
    return () => { document.removeEventListener("mousedown", fora); document.removeEventListener("keydown", esc, true); };
  }, [aberto]);

  const texto = nome ? <strong>{nome}{souEu && " (você)"}</strong> : <span className="text-slate-500">Sem responsável</span>;
  if (!podeTrocar) return texto;

  async function escolher(u: string) {
    if (ocupado || u === atual) return setAberto(false);
    setOcupado(true); setErro("");
    const { error } = await rpcSeguro("definir_responsavel", { p_solicitacao: id, p_usuario: u });
    setOcupado(false);
    if (error) return setErro(error.message);
    setAberto(false);
    router.refresh();
  }

  return (
    <span ref={raiz} className="relative inline-flex flex-wrap items-center gap-1" onClick={(e) => e.stopPropagation()} onKeyDown={(e) => e.stopPropagation()}>
      <button type="button" disabled={ocupado} aria-haspopup="menu" aria-expanded={aberto} title="Trocar o responsável"
        className="inline-flex items-center gap-1 rounded hover:underline disabled:opacity-60" onClick={() => setAberto(!aberto)}>
        {ocupado ? <span className="text-slate-500">Salvando...</span> : texto}
        <svg viewBox="0 0 24 24" className="h-3.5 w-3.5 text-slate-500" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden><path d="M4 20h4L19 9l-4-4L4 16z" /></svg>
      </button>
      {aberto && (
        <span role="menu" className="animate-pop motion-reduce:animate-none absolute left-0 top-full z-40 mt-1 flex max-h-64 w-56 flex-col overflow-y-auto rounded-lg border border-slate-200 bg-white py-1 text-sm font-normal text-slate-800 shadow-xl">
          {!souEu && <button type="button" role="menuitem" className="px-3 py-1.5 text-left font-semibold text-marinho-700 hover:bg-slate-50" onClick={() => escolher(eu)}>Assumir (eu)</button>}
          {usuarios.filter((u) => u.id !== eu).map((u) => (
            <button key={u.id} type="button" role="menuitem" className={`px-3 py-1.5 text-left hover:bg-slate-50 ${u.id === atual ? "font-semibold" : ""}`} onClick={() => escolher(u.id)}>
              {u.nome}{u.id === atual && " ✓"}
            </button>
          ))}
        </span>
      )}
      {erro && <span className="text-xs text-marca-700">{erro}</span>}
    </span>
  );
}

// Aceitar em compra (só admin): o aviso âmbar fica visível; o aceite pede uma confirmação na própria tela.
export function AceitarEmCompra({ id }: { id: number }) {
  const router = useRouter();
  const [confirmando, setConfirmando] = useState(false);
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");
  async function aceitar() {
    if (ocupado) return;
    setOcupado(true); setErro("");
    const { error } = await rpcSeguro("aceitar_solicitacao", { p_id: id });
    setOcupado(false);
    if (error) return setErro(error.message);
    setConfirmando(false);
    avisarEAtualizar(`Solicitação #${id} foi para Em produção`, () => router.refresh());
  }
  return (
    <span className="inline-flex flex-wrap items-center gap-2">
      <span className="rounded bg-amber-50 px-2 py-1 text-xs font-medium text-amber-800">Itens sem estoque: aceitar mesmo assim? Dá para separar o que tem e usar Encerrar parcialmente.</span>
      {confirmando ? (
        <>
          <button type="button" className="btn" disabled={ocupado} onClick={aceitar}>{ocupado ? "Salvando..." : "Confirmar aceite"}</button>
          <button type="button" className="btn-sec" disabled={ocupado} onClick={() => setConfirmando(false)}>Voltar</button>
        </>
      ) : <button type="button" className="btn" onClick={() => setConfirmando(true)}>Aceitar</button>}
      {erro && <span className="text-xs text-marca-700">{erro}</span>}
    </span>
  );
}
