"use client";
import { useState } from "react";
import { rpcSeguro } from "@/lib/supabase/client";
import { CampoSenha } from "@/components/CampoSenha";

// Letras e números fáceis de ditar: sem 0/O e sem 1/l/I.
const ALFABETO = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789";
function gerarSenha(n = 8) {
  const v = new Uint32Array(n);
  crypto.getRandomValues(v);
  return Array.from(v, (x) => ALFABETO[x % ALFABETO.length]).join("");
}

// Admin: define uma senha temporária para o usuário (definir_senha_temporaria). Painel na própria tela, sem prompt.
// A senha só vai para o banco de autenticação; aqui ela fica só no estado do painel, para o admin copiar.
export function SenhaTemporaria({ usuarioId, nome }: { usuarioId: string; nome: string }) {
  const [aberto, setAberto] = useState(false);
  const [senha, setSenha] = useState("");
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");
  const [feito, setFeito] = useState(false);
  const [copiado, setCopiado] = useState(false);

  function fechar() { setAberto(false); setSenha(""); setErro(""); setFeito(false); setCopiado(false); }
  async function salvar(e: React.FormEvent) {
    e.preventDefault();
    if (ocupado) return;
    if (senha.length < 6) return setErro("A senha precisa ter pelo menos 6 caracteres");
    setOcupado(true); setErro("");
    const { error } = await rpcSeguro("definir_senha_temporaria", { p_usuario: usuarioId, p_senha: senha });
    setOcupado(false);
    if (error) return setErro(error.message);
    setFeito(true);
  }

  if (!aberto) return <button type="button" className="text-xs text-marinho-700 underline" onClick={() => setAberto(true)}>Definir senha temporária</button>;
  return (
    <form onSubmit={salvar} className="animate-pop motion-reduce:animate-none mt-2 space-y-2 rounded-lg border border-slate-200 bg-slate-50 p-3 text-sm">
      <div className="flex items-start justify-between gap-2">
        <strong>Senha temporária para {nome}</strong>
        <button type="button" className="text-slate-500 hover:text-slate-800" aria-label="Fechar" onClick={fechar}>✕</button>
      </div>
      {feito ? (
        <>
          <p className="text-green-700">Senha temporária definida. Passe para o usuário: ele vai criar uma nova no próximo acesso.</p>
          <p className="flex flex-wrap items-center gap-2">
            <code className="rounded bg-white px-2 py-1 font-mono text-base font-bold tracking-wider">{senha}</code>
            <button type="button" className="btn-sec px-2 py-1 text-xs" onClick={() => {
              try { void navigator.clipboard?.writeText(senha).then(() => setCopiado(true)); } catch { /* sem área de transferência */ }
            }}>{copiado ? "Copiado" : "Copiar"}</button>
            <button type="button" className="btn-sec px-2 py-1 text-xs" onClick={fechar}>Concluir</button>
          </p>
        </>
      ) : (
        <>
          <div className="flex flex-wrap items-end gap-2">
            <label className="min-w-48 grow text-xs">Nova senha (mínimo 6)
              <CampoSenha value={senha} onChange={setSenha} autoComplete="new-password" />
            </label>
            <button type="button" className="btn-sec" onClick={() => setSenha(gerarSenha())}>Gerar</button>
            <button className="btn" disabled={ocupado}>{ocupado ? "Salvando..." : "Salvar"}</button>
          </div>
          {erro && <p className="text-xs text-marca-700">{erro}</p>}
        </>
      )}
    </form>
  );
}
