import { supabaseServer } from "@/lib/supabase/server";
import { getUsuario } from "@/lib/dados";
import { DadosEmpresa } from "@/components/CadastroForms";

export const dynamic = "force-dynamic";

// Configurações (só o administrador): dados da empresa, que saem como remetente na Declaração de conteúdo.
export default async function Configuracoes() {
  const usuario = (await getUsuario())!;
  if (usuario.perfil !== "admin") return <p className="text-sm">Somente administradores.</p>;
  const { data: empresa } = await supabaseServer().from("empresa_config").select("nome,endereco,cidade,uf,cep,cnpj").eq("id", 1).maybeSingle();
  return (
    <div className="space-y-6">
      <h1 className="text-xl font-bold text-marinho-900">Configurações</h1>
      <section className="card space-y-3">
        <h2 className="font-medium">Dados da empresa (remetente da DC)</h2>
        <p className="text-sm text-slate-600">Aparecem como remetente na Declaração de conteúdo dos envios.</p>
        <DadosEmpresa inicial={{ nome: "", endereco: "", cidade: "", uf: "", cep: "", cnpj: "", ...((empresa ?? {}) as Record<string, string>) }} />
      </section>
    </div>
  );
}
