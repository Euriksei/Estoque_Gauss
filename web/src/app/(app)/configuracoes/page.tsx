import { supabaseServer } from "@/lib/supabase/server";
import { getUsuario } from "@/lib/dados";
import { DadosEmpresa } from "@/components/CadastroForms";
import { ItensEquivalentes, type GrupoEquivalencia } from "@/components/ItensEquivalentes";

export const dynamic = "force-dynamic";

// Configurações (só o administrador): dados da empresa (remetente da Declaração de conteúdo) e itens equivalentes.
export default async function Configuracoes() {
  const usuario = (await getUsuario())!;
  if (usuario.perfil !== "admin") return <p className="text-sm">Somente administradores.</p>;
  const sb = supabaseServer();
  const [{ data: empresa }, grupos, produtos] = await Promise.all([
    sb.from("empresa_config").select("nome,endereco,cidade,uf,cep,cnpj").eq("id", 1).maybeSingle(),
    sb.from("grupo_equivalencia").select("id,nome,ativo, produto(id,nome)").order("nome"),
    sb.from("produto").select("id,nome,grupo_equivalencia_id").eq("ativo", true).order("nome"),
  ]);
  return (
    <div className="space-y-6">
      <h1 className="text-xl font-bold text-marinho-900">Configurações</h1>
      <section className="card space-y-3">
        <h2 className="font-medium">Dados da empresa (remetente da DC)</h2>
        <p className="text-sm text-slate-600">Aparecem como remetente na Declaração de conteúdo dos envios.</p>
        <DadosEmpresa inicial={{ nome: "", endereco: "", cidade: "", uf: "", cep: "", cnpj: "", ...((empresa ?? {}) as Record<string, string>) }} />
      </section>
      <section className="card space-y-3">
        <h2 className="font-medium">Itens equivalentes</h2>
        <p className="text-sm text-slate-600">Itens do mesmo grupo podem substituir uns aos outros na produção (botão ⇄ Trocar no modal da solicitação). Cada item fica em um grupo só.</p>
        {grupos.error || produtos.error
          ? <p className="text-sm text-marca-700">Não foi possível carregar os grupos: {(grupos.error ?? produtos.error)!.message}</p>
          : <ItensEquivalentes grupos={(grupos.data ?? []) as unknown as GrupoEquivalencia[]} produtos={(produtos.data ?? []) as { id: number; nome: string; grupo_equivalencia_id: number | null }[]} />}
      </section>
    </div>
  );
}
