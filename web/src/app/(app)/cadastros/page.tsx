import { supabaseServer } from "@/lib/supabase/server";
import { getCatalogo, getLocais, getTecnicos, getUsuario } from "@/lib/dados";
import { DadosEmpresa, AssociadosEditor, ClientesLista, EstoqueMinimo, NovaUnidade, NovoCliente, NovoProduto, NovoTecnico, ProdutosTabela, TecnicoLinha } from "@/components/CadastroForms";
import { Colapsavel } from "@/components/Colapsavel";
import { nomeUnidade, type Produto } from "@/lib/types";

export const dynamic = "force-dynamic";

export default async function Cadastros() {
  const usuario = (await getUsuario())!;
  if (usuario.perfil !== "admin") return <p className="text-sm">Somente administradores.</p>;
  const sb = supabaseServer();
  const [cat, c, k, tecnicos, { todos }, us, todosItens, { data: empresa }] = await Promise.all([
    getCatalogo(),
    sb.from("cliente").select("id, nome, ativo").order("nome"),
    sb.from("categoria").select("id, nome").order("nome"),
    getTecnicos(),
    getLocais(usuario),
    sb.from("usuario").select("id, nome, email").eq("ativo", true).order("nome"),
    // Cadastros lista também os inativos (reativar pelo Editar).
    sb.from("produto").select("*, categoria(nome)").order("nome"),
    sb.from("empresa_config").select("nome,endereco,cidade,uf,cep,cnpj").eq("id", 1).maybeSingle(),
  ]);
  const usuarios = (us.data ?? []) as { id: string; nome: string; email: string }[];
  const clientes = c.data ?? [];
  return (
    <div className="space-y-6">
      <h1 className="text-xl font-bold text-marinho-900">Cadastros</h1>
      <section className="card space-y-3">
        <h2 className="font-medium">Dados da empresa (remetente da DC)</h2>
        <p className="text-sm text-slate-600">Aparecem como remetente na Declaração de conteúdo dos envios.</p>
        <DadosEmpresa inicial={{ nome: "", endereco: "", cidade: "", uf: "", cep: "", cnpj: "", ...((empresa ?? {}) as Record<string, string>) }} />
      </section>
      <section className="card space-y-3">
        <h2 className="font-medium">Clientes e unidades</h2>
        {/* Os formulários de criar começam fechados e só abrem no botão. */}
        <div className="flex flex-wrap gap-3">
          <Colapsavel rotulo="+ Novo cliente"><NovoCliente /></Colapsavel>
          <Colapsavel rotulo="+ Nova unidade"><NovaUnidade clientes={clientes.filter((x) => x.ativo !== false)} /></Colapsavel>
        </div>
        <ClientesLista clientes={clientes} unidades={cat.todasUnidades} />
      </section>
      <section className="card space-y-3">
        <h2 className="font-medium">Técnicos</h2>
        <p className="text-sm text-slate-600">Cada técnico (CLT ou PJ) tem o próprio estoque. Quem leva material ao cliente é escolhido aqui na saída. Se o técnico também usa o sistema, ligue-o ao login dele para ele ver e movimentar o próprio estoque.</p>
        <Colapsavel rotulo="+ Novo técnico"><NovoTecnico usuarios={usuarios} bases={todos.filter((l) => l.tipo === "estoque")} /></Colapsavel>
        <div className="overflow-x-auto">
          <table className="w-full">
            <thead><tr><th className="th">Técnico</th><th className="th">Vínculo</th><th className="th">Login</th><th className="th">Situação</th><th className="th">Estoque base</th><th className="th">Estoque</th></tr></thead>
            <tbody className="divide-y divide-slate-100">
              {tecnicos.map((t) => <TecnicoLinha key={t.id} t={t} usuarios={usuarios} estoque={todos.find((l) => l.tecnico_id === t.id)?.nome ?? null} localId={todos.find((l) => l.tecnico_id === t.id)?.id ?? null} baseId={todos.find((l) => l.tecnico_id === t.id)?.base_id ?? null} bases={todos.filter((l) => l.tipo === "estoque")} />)}
              {tecnicos.length === 0 && <tr><td className="td text-slate-500" colSpan={6}>Nenhum técnico cadastrado.</td></tr>}
            </tbody>
          </table>
        </div>
      </section>
      <section className="card space-y-3">
        <h2 className="font-medium">Itens e estoque mínimo</h2>
        <Colapsavel rotulo="+ Novo item"><NovoProduto categorias={k.data ?? []} /></Colapsavel>
        <ProdutosTabela produtos={(todosItens.data ?? []) as unknown as Produto[]} categorias={k.data ?? []} />
        <Colapsavel rotulo="Kit dos itens (Com kit)"><AssociadosEditor produtos={cat.produtos} associados={cat.associados} /></Colapsavel>
      </section>
    </div>
  );
}
