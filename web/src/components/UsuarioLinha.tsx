"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { supabaseBrowser } from "@/lib/supabase/client";
import { SenhaTemporaria } from "@/components/SenhaTemporaria";
import { ehOperador, PERFIS, PERFIS_OPCOES, type Local, type Perfil, type Usuario } from "@/lib/types";

export function UsuarioLinha({ u, locais, meusLocais, mostrarEstoque = true, eu }: { u: Usuario; locais: Local[]; meusLocais: number[]; mostrarEstoque?: boolean; eu?: string }) {
  const router = useRouter();
  const [erro, setErro] = useState("");
  const sb = supabaseBrowser();
  const carro = locais.find((l) => l.tecnico?.usuario_id === u.id);

  async function rodar(p: PromiseLike<{ error: { message: string } | null }>) {
    let error: { message: string } | null;
    try { ({ error } = await p); } catch { error = { message: "Sem conexão com o servidor. Tente de novo." }; }
    setErro(error?.message ?? "");
    if (!error) router.refresh();
  }

  return (
    <tr className="align-top">
      <td className="td"><div className="font-medium">{u.nome}</div><div className="text-xs text-slate-500">{u.email}</div>
        {/* O admin troca a própria senha em "Trocar senha"; aqui só a dos outros. */}
        {eu && u.id !== eu && <SenhaTemporaria usuarioId={u.id} nome={u.nome} />}
        {u.deve_trocar_senha && <div className="text-xs text-amber-700">Senha temporária: troca no próximo acesso</div>}</td>
      <td className="td">
        <select className="campo w-auto" value={u.perfil} onChange={(e) => rodar(sb.from("usuario").update({ perfil: e.target.value as Perfil }).eq("id", u.id))}>
          {PERFIS_OPCOES.map((k) => <option key={k} value={k}>{PERFIS[k]}</option>)}
          {!PERFIS_OPCOES.includes(u.perfil) && <option value={u.perfil}>{PERFIS[u.perfil] ?? u.perfil}</option>}
        </select>
      </td>
      <td className="td">
        <label className="flex items-center gap-1 text-sm">
          <input type="checkbox" checked={u.ativo} onChange={(e) => rodar(sb.from("usuario").update({ ativo: e.target.checked }).eq("id", u.id))} /> Ativo
        </label>
        {!mostrarEstoque && erro && <div className="text-xs text-marca-700">{erro}</div>}
      </td>
      {mostrarEstoque && <td className="td">
        {ehOperador(u.perfil) && locais.filter((l) => l.tipo === "estoque").map((l) => (
          <label key={l.id} className="mr-3 inline-flex items-center gap-1 text-sm">
            <input type="checkbox" checked={meusLocais.includes(l.id)} onChange={(e) =>
              rodar(e.target.checked
                ? sb.from("usuario_local").insert({ usuario_id: u.id, local_id: l.id })
                : sb.from("usuario_local").delete().eq("usuario_id", u.id).eq("local_id", l.id))} /> {l.nome}
          </label>
        ))}
        {(u.perfil === "agendamento" || u.perfil === "servicedesk") && (
          <label className="flex items-center gap-2 text-sm">Estoque do {PERFIS[u.perfil]}
            <select className="campo w-auto" value={meusLocais.length === 1 ? meusLocais[0] : ""} onChange={async (e) => {
              const del = await sb.from("usuario_local").delete().eq("usuario_id", u.id);
              if (del.error) return setErro(del.error.message);
              rodar(sb.from("usuario_local").insert({ usuario_id: u.id, local_id: Number(e.target.value) }));
            }}>
              <option value="" disabled>Selecione</option>
              {locais.filter((l) => l.tipo === "estoque").map((l) => <option key={l.id} value={l.id}>{l.nome}</option>)}
            </select>
          </label>
        )}
        {u.perfil === "tecnico" && <a className="text-sm underline" href="/cadastros">{carro ? `Estoque: ${carro.nome}` : "Ligue este login a um técnico em Cadastros"}</a>}
        {erro && <div className="text-xs text-marca-700">{erro}</div>}
      </td>}
    </tr>
  );
}
