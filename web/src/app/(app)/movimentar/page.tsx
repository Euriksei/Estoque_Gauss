import { Ajuda } from "@/components/Ajuda";
import { AJUDA } from "@/components/AjudaTextos";
import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase/server";
import { getCatalogo, getLocais, getTecnicos, getUsuario } from "@/lib/dados";
import { MovimentarForm, type Saldo } from "@/components/MovimentarForm";

export const dynamic = "force-dynamic";

export default async function Movimentar() {
  const usuario = (await getUsuario())!;
  // O técnico não tem telas (o layout mostra o aviso).
  if ((usuario.perfil as string) === "tecnico") redirect("/");
  if (usuario.perfil === "consulta" || usuario.perfil === "agendamento" || usuario.perfil === "servicedesk") return <p className="text-sm">Seu perfil não registra movimentações.</p>;
  const sb = supabaseServer();
  const [{ operaveis }, cat, tecnicos, { data: saldoBruto }] = await Promise.all([getLocais(usuario), getCatalogo(), getTecnicos(), sb.from("saldo").select("*")]);
  // Saldo dos locais que o usuário movimenta: a tela mostra o disponível nas saídas (o banco continua barrando o que faltar).
  // Local de origem/destino: só estoques fixos ativos (os carros dos técnicos não aparecem; o envio técnico escolhe o técnico).
  const estoques = operaveis.filter((l) => l.tipo === "estoque");
  const ids = new Set(estoques.map((l) => l.id));
  const saldo = ((saldoBruto ?? []) as Saldo[]).filter((s) => ids.has(s.local_id) && s.quantidade !== 0);
  // O técnico só dá baixa de saída para cliente, no próprio estoque/carro.
  const tipos = usuario.perfil === "tecnico"
    ? ["SAIDA_CLIENTE"]
    : ["SAIDA_CLIENTE", "ENVIO_TECNICO", "ENTRADA_COMPRA", "DEVOLUCAO_CLIENTE", "CONSUMO_INTERNO", "DESCARTE", "AJUSTE"];
  return (
    <div className="space-y-3">
      <h1 className="flex items-center gap-2 text-xl font-bold text-marinho-900">{usuario.perfil === "tecnico" ? "Dar baixa no cliente" : "Registrar entrada ou saída"} <Ajuda titulo="Registrar">{AJUDA.registrar}</Ajuda></h1>
      {estoques.length === 0
        ? <p className="text-sm">Você ainda não tem um estoque liberado. Fale com um administrador.</p>
        : <MovimentarForm tipos={tipos} locais={estoques} produtos={cat.produtos} unidades={cat.unidades} associados={cat.associados} saldo={saldo}
            tecnicos={tecnicos.filter((t) => t.ativo)} ehTecnico={usuario.perfil === "tecnico"} />}
    </div>
  );
}
