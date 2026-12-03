"use client";
import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { Busca } from "@/components/Busca";

export type GrupoEquivalencia = { id: number; nome: string; ativo: boolean; produto: { id: number; nome: string }[] | null };
type ProdutoGrupo = { id: number; nome: string; grupo_equivalencia_id: number | null };

// Configurações > Itens equivalentes (só admin): grupos de itens que podem substituir uns aos outros na produção.
// salvar_grupo_equivalencia cria/renomeia/ativa; definir_grupo_produto põe ou tira um item (um item fica em um grupo só).
export function ItensEquivalentes({ grupos, produtos }: { grupos: GrupoEquivalencia[]; produtos: ProdutoGrupo[] }) {
  const router = useRouter();
  const [, iniciar] = useTransition();
  const [novo, setNovo] = useState("");
  const [ocupado, setOcupado] = useState<string | null>(null);
  const [erro, setErro] = useState("");
  const nomeGrupo = new Map(grupos.map((g) => [g.id, g.nome]));

  async function chamar(chave: string, fn: string, args: Record<string, unknown>) {
    setOcupado(chave); setErro("");
    const { error } = await rpcSeguro(fn, args);
    setOcupado(null);
    if (error) { setErro(error.message); return false; }
    iniciar(() => router.refresh());
    return true;
  }

  return (
    <div className="space-y-4">
      <form className="flex flex-wrap items-end gap-2" onSubmit={async (e) => {
        e.preventDefault();
        if (await chamar("novo", "salvar_grupo_equivalencia", { p_id: null, p_nome: novo.trim(), p_ativo: true })) setNovo("");
      }}>
        <label className="text-sm">Novo grupo
          <input className="campo mt-1 w-64" value={novo} onChange={(e) => setNovo(e.target.value)} placeholder="Ex.: Cases de tablet" />
        </label>
        <button className="btn" disabled={ocupado === "novo" || !novo.trim()}>{ocupado === "novo" ? "Criando..." : "Criar grupo"}</button>
      </form>
      {erro && <p role="alert" className="text-sm text-marca-700">{erro}</p>}
      {grupos.length === 0 && <p className="text-sm text-slate-500">Nenhum grupo cadastrado.</p>}
      <ul className="space-y-3">
        {grupos.map((g) => (
          <Grupo key={g.id} g={g} ocupado={ocupado} chamar={chamar}
            opcoes={produtos.filter((p) => p.grupo_equivalencia_id !== g.id)
              .map((p) => ({ value: p.id, label: p.grupo_equivalencia_id ? `${p.nome} (hoje em ${nomeGrupo.get(p.grupo_equivalencia_id) ?? "outro grupo"})` : p.nome }))} />
        ))}
      </ul>
    </div>
  );
}

function Grupo({ g, opcoes, ocupado, chamar }: {
  g: GrupoEquivalencia; opcoes: { value: number; label: string }[]; ocupado: string | null;
  chamar: (chave: string, fn: string, args: Record<string, unknown>) => Promise<boolean>;
}) {
  const [editando, setEditando] = useState(false);
  const [nome, setNome] = useState(g.nome);
  const [item, setItem] = useState<number | "">("");
  const itens = [...(g.produto ?? [])].sort((a, b) => a.nome.localeCompare(b.nome, "pt-BR"));
  const k = (s: string) => `${g.id}:${s}`;
  return (
    <li className={`space-y-3 rounded-lg border p-3 ${g.ativo ? "border-slate-200" : "border-dashed border-slate-300 bg-slate-50"}`}>
      <div className="flex flex-wrap items-center gap-2">
        {editando ? (
          <form className="flex flex-wrap items-center gap-2" onSubmit={async (e) => {
            e.preventDefault();
            if (await chamar(k("nome"), "salvar_grupo_equivalencia", { p_id: g.id, p_nome: nome.trim(), p_ativo: g.ativo })) setEditando(false);
          }}>
            <input className="campo w-64" value={nome} onChange={(e) => setNome(e.target.value)} autoFocus aria-label="Nome do grupo" />
            <button className="btn px-3 py-1 text-sm" disabled={ocupado === k("nome") || !nome.trim()}>{ocupado === k("nome") ? "Salvando..." : "Salvar"}</button>
            <button type="button" className="btn-sec px-3 py-1 text-sm" onClick={() => { setNome(g.nome); setEditando(false); }}>Cancelar</button>
          </form>
        ) : (
          <>
            <strong className="text-marinho-900">{g.nome}</strong>
            <span className="rounded-full bg-slate-100 px-2 py-0.5 text-xs text-slate-600">{itens.length} {itens.length === 1 ? "item" : "itens"}</span>
            {!g.ativo && <span className="rounded-full bg-slate-200 px-2 py-0.5 text-xs font-medium text-slate-600">desativado</span>}
            <span className="ml-auto flex gap-2">
              <button type="button" className="text-xs text-marinho-700 underline" onClick={() => setEditando(true)}>Renomear</button>
              <button type="button" className="text-xs text-marinho-700 underline disabled:opacity-50" disabled={ocupado === k("ativo")}
                onClick={() => void chamar(k("ativo"), "salvar_grupo_equivalencia", { p_id: g.id, p_nome: g.nome, p_ativo: !g.ativo })}>{g.ativo ? "Desativar" : "Ativar"}</button>
            </span>
          </>
        )}
      </div>
      <div className="flex flex-wrap gap-1.5">
        {itens.length === 0 && <span className="text-xs text-slate-500">Sem itens.</span>}
        {itens.map((p) => (
          <span key={p.id} className="inline-flex items-center gap-1 rounded-full border border-slate-200 bg-white py-0.5 pl-3 pr-1 text-xs">
            {p.nome}
            <button type="button" className="rounded-full px-1.5 text-slate-500 hover:bg-slate-100 hover:text-marca-700 disabled:opacity-50" aria-label={`Tirar ${p.nome} do grupo`}
              disabled={ocupado === k(`p${p.id}`)} onClick={() => void chamar(k(`p${p.id}`), "definir_grupo_produto", { p_produto: p.id, p_grupo: null })}>×</button>
          </span>
        ))}
      </div>
      <div className="flex flex-wrap items-center gap-2">
        <div className="w-80 max-w-full"><Busca value={item} onChange={setItem} opcoes={opcoes} placeholder="Adicionar item (digite para buscar)" /></div>
        <button type="button" className="btn-sec px-3 py-1 text-sm" disabled={item === "" || ocupado === k("add")}
          onClick={async () => { if (await chamar(k("add"), "definir_grupo_produto", { p_produto: item, p_grupo: g.id })) setItem(""); }}>
          {ocupado === k("add") ? "Adicionando..." : "Adicionar"}</button>
      </div>
    </li>
  );
}
