"use client";
import { useState } from "react";
import { useSucesso } from "@/lib/useSucesso";
import { mesclarCep, useCep } from "@/lib/cep";
import { MsgErro } from "@/components/MsgErro";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { Busca } from "@/components/Busca";
import { ItensEditor, itemVazio, itensParaRpc, kitPendente, linhasKit } from "@/components/ItensEditor";
import { CHIPS, CLIENTE_NOVO, nomeTecnicoSemCadastro, OPCAO_CLIENTE_NOVO, TECNICO_NAO_CADASTRADO, VINCULOS, hojeSP, nomeUnidade, type Associado, type ItemForm, type Local, type Produto, type Tecnico, type Unidade } from "@/lib/types";

const TIPOS = {
  envio_dispositivo: "Envio",
  separacao_retirada: "Retirada",
  separacao: "Separação",
} as const;
type Tipo = keyof typeof TIPOS;
const FINALIDADES: Record<string, string> = { mobilizacao: "Mobilização", manutencao: "Manutenção" };
const SEM_CADASTRO = TECNICO_NAO_CADASTRADO;
const dataBR = (d: string) => d.split("-").reverse().slice(0, 2).join("/");

// Nova solicitação (agendamento e administrador), sempre do estoque livre:
//  - Envio de dispositivo: os itens saem para o cliente/unidade (com os dados de envio, ou "endereço ainda não definido");
//  - Retirada: um técnico (cadastrado ou não) retira os itens no estoque;
//  - Separação: ainda não se sabe se vai ser envio ou retirada; o destino é definido depois da separação.
// "Enviar" abre o resumo com o SLA; "Confirmar" grava.
export type SaldoLivre = { local_id: number; produto_id: number; condicao: string; quantidade: number };
// Edição (editar_solicitacao, antes do aceite): o formulário vem preenchido e salva direto, sem o resumo.
export type InicialSolicitacao = {
  tipo: string; origem_id: number | null; unidade_id: number | null; cliente_avulso: string | null; finalidade: string | null; chamado_url: string | null;
  prazo: string | null; observacao: string | null; endereco_indefinido: boolean; documento: string | null;
  end: { remetente: string; cep: string; rua: string; numero: string; complemento: string; bairro: string; cidade: string; uf: string };
  tecnico_id: number | null; tecnico_nao_cadastrado: boolean; tecnico_nome: string | null; itens: ItemForm[];
};

export function SolicitacaoForm({ produtos, associados, unidades, estoques, tecnicos, saldo, aoConcluir, edicao }: {
  produtos: Produto[]; associados: Associado[]; unidades: Unidade[]; estoques: Local[]; tecnicos: Tecnico[]; saldo: SaldoLivre[]; aoConcluir?: () => void;
  edicao?: { id: number; inicial: InicialSolicitacao; cancelar: () => void };
}) {
  const ini = edicao?.inicial;
  const router = useRouter();
  const [tipo, setTipo] = useState<Tipo>(ini && ini.tipo in TIPOS ? ini.tipo as Tipo : "envio_dispositivo");
  const [unidade, setUnidade] = useState<number | "">(ini ? ini.unidade_id ?? (ini.cliente_avulso ? CLIENTE_NOVO : "") : "");
  const [clienteAvulso, setClienteAvulso] = useState(ini?.cliente_avulso ?? "");
  const [origem, setOrigem] = useState<number | "">(ini?.origem_id ?? (estoques.length === 1 ? estoques[0].id : ""));
  const [finalidade, setFinalidade] = useState(ini?.finalidade ?? "");
  const [chamado, setChamado] = useState(ini?.chamado_url ?? "");
  const [itens, setItens] = useState<ItemForm[]>(ini?.itens ?? []);
  const [semEndereco, setSemEndereco] = useState(!!ini?.endereco_indefinido);
  const [documento, setDocumento] = useState(ini?.documento ?? ""); // CPF/CNPJ do destinatário (opcional; vai na Declaração de conteúdo)
  const [end, setEnd] = useState(ini?.end ?? { remetente: "", cep: "", rua: "", numero: "", complemento: "", bairro: "", cidade: "", uf: "" });
  const [tecnico, setTecnico] = useState<number | "">(ini ? (ini.tecnico_nao_cadastrado ? SEM_CADASTRO : ini.tecnico_id ?? "") : "");
  const [tecnicoNome, setTecnicoNome] = useState(ini?.tecnico_nome ?? "");
  const [prazo, setPrazo] = useState(ini?.prazo ?? "");
  const [obs, setObs] = useState(ini?.observacao ?? "");
  const [envioAberto, setEnvioAberto] = useState(true);
  const [resumo, setResumo] = useState<{ sla_dias: number; sla_data: string } | null>(null);
  const [msg, setMsg] = useState<{ ok: boolean; texto: string } | null>(null);
  const [ocupado, setOcupado] = useState(false);

  const prod = new Map(produtos.map((p) => [p.id, p]));
  const linhas = () => itensParaRpc(itens.filter((i) => i.produto_id !== ""), associados)
    .map((i) => ({ produto_id: i.produto_id, quantidade: i.quantidade, condicao: i.condicao ?? "novo" }));
  const total = () => linhas().reduce((s, l) => s + l.quantidade, 0);
  const envio = tipo === "envio_dispositivo";
  const separacao = tipo === "separacao";

  // Item completo: escolhido, quantidade > 0, chip (se usa chip) e kit do tablet escolhido.
  const itemValido = (it: ItemForm) => it.produto_id !== "" && it.quantidade > 0
    && (!prod.get(it.produto_id)?.usa_chip || !!it.chip) && !kitPendente([it], associados);
  // Sem estoque livre na origem (somando todas as linhas e kits): a solicitação segue e vai para compra.
  const chaveS = (pid: number | "", cond?: string) => `${pid}|${cond || "novo"}`;
  const livre = new Map<string, number>();
  for (const s of saldo) if (s.local_id === origem) livre.set(chaveS(s.produto_id, s.condicao), (livre.get(chaveS(s.produto_id, s.condicao)) ?? 0) + s.quantidade);
  const pedido = new Map<string, number>();
  if (origem !== "") for (const l of linhas()) pedido.set(chaveS(l.produto_id, l.condicao), (pedido.get(chaveS(l.produto_id, l.condicao)) ?? 0) + l.quantidade);
  const falta = new Set([...pedido.entries()].filter(([k, q]) => q > (livre.get(k) ?? 0)).map(([k]) => k));
  const semEstoque = (it: ItemForm) => it.produto_id !== "" && (!prod.get(it.produto_id)?.usa_chip || !!it.chip)
    && (falta.has(chaveS(it.produto_id, it.chip)) || linhasKit(it, associados).some((l) => l.on && falta.has(chaveS(l.produto_id))));
  const vaiCompra = falta.size > 0;
  // CEP: busca no ViaCEP ao completar 8 dígitos (ou no blur) e preenche rua, bairro, cidade e UF.
  const cep = useCep((novo, anterior) => setEnd((e) => ({ ...e, ...mesclarCep({ rua: e.rua, bairro: e.bairro, cidade: e.cidade, uf: e.uf }, novo, anterior) })));
  const campo = (k: keyof typeof end, rotulo: string, obrig: boolean, cls = "") => (
    <label className={`text-sm ${cls}`}>{rotulo}{obrig && !semEndereco && <span className="text-marca-700"> *</span>}
      {k === "cep" && !!cep.dica && <span className={`ml-2 text-xs ${cep.buscando ? "text-slate-500" : "text-amber-700"}`} aria-live="polite">{cep.dica}</span>}
      <input className="campo mt-1" value={end[k]} ref={k === "numero" ? cep.numeroRef : undefined} inputMode={k === "cep" ? "numeric" : undefined} placeholder={k === "cep" ? "00000-000" : undefined}
        onChange={(e) => setEnd({ ...end, [k]: k === "uf" ? e.target.value.toUpperCase().slice(0, 2) : k === "cep" ? cep.mudou(e.target.value) : e.target.value })}
        onBlur={k === "cep" ? () => void cep.consultar(end.cep) : undefined} required={obrig && !semEndereco} />
    </label>
  );

  function payload() {
    const cli = unidade === CLIENTE_NOVO ? { unidade_id: null, cliente_avulso: clienteAvulso.trim() } : { unidade_id: unidade };
    const base = { tipo, origem_id: origem, ...cli, finalidade, chamado_url: chamado.trim(), observacao: obs, prazo, itens: linhas() };
    if (envio) return { ...base, endereco_indefinido: semEndereco, envio_remetente: end.remetente, envio_cep: end.cep, envio_rua: end.rua, envio_numero: end.numero,
      envio_complemento: end.complemento, envio_bairro: end.bairro, envio_cidade: end.cidade, envio_uf: end.uf, destinatario_documento: documento.trim() || null };
    if (separacao) return base; // sem endereço e sem técnico
    return tecnico === SEM_CADASTRO ? { ...base, tecnico_nao_cadastrado: true, retirada_tecnico_nome: tecnicoNome.trim() || null } : { ...base, retirada_tecnico_id: tecnico };
  }

  // Enviar: confere e abre o resumo com o SLA calculado pelo banco.
  async function abrirResumo(e: React.FormEvent) {
    e.preventDefault();
    setMsg(null);
    // Validação por código (o formulário é noValidate): o navegador barrava em silêncio campos escondidos.
    const erro = (texto: string) => { setMsg({ ok: false, texto }); return true; };
    const faltaEnd = envio && !semEndereco && (["remetente", "cep", "rua", "numero", "cidade", "uf"] as const).filter((k) => !end[k].trim());
    if (origem === "" && erro("Escolha o estoque de onde sai.")) return;
    if (unidade === "" && erro("Escolha o cliente/unidade.")) return;
    if (unidade === CLIENTE_NOVO && !clienteAvulso.trim() && erro("Informe o nome do cliente novo.")) return;
    if (!finalidade && erro("Escolha a finalidade.")) return;
    if (itens.filter((i) => i.produto_id !== "").length === 0 && erro("Adicione ao menos um item.")) return;
    const ruim = itens.find((i) => !itemValido(i));
    if (ruim) {
      const p = ruim.produto_id !== "" ? prod.get(ruim.produto_id) : undefined;
      return void erro(!p ? "Escolha o item em todos os cards (ou tire o card vazio)." : ruim.quantidade <= 0 ? `Informe a quantidade de ${p.nome}.`
        : p.usa_chip && !ruim.chip ? `Escolha o chip de ${p.nome}.` : `Escolha o suporte e a case de ${p.nome} (ou Nenhum/Nenhuma).`);
    }
    if (faltaEnd && faltaEnd.length > 0) { setEnvioAberto(true); return void erro("Preencha os dados de envio: remetente, CEP, rua, número, cidade e UF (ou marque Endereço ainda não definido)."); }
    if (tipo === "separacao_retirada" && tecnico === "" && erro("Escolha o técnico que vai retirar.")) return;
    if ((!prazo || prazo < hojeSP()) && erro("Informe o prazo (de hoje em diante).")) return;
    if (edicao) return void confirmar(); // edição: salva direto (o banco recalcula o SLA e o em compra)
    setOcupado(true);
    const { data, error } = await rpcSeguro("calcular_sla", { p_total: total() });
    setOcupado(false);
    if (error) return setMsg({ ok: false, texto: error.message });
    const r = (Array.isArray(data) ? data[0] : data) as { sla_dias: number; sla_data: string };
    setResumo(r);
  }

  async function confirmar() {
    setOcupado(true); setMsg(null);
    const { error } = edicao
      ? await rpcSeguro("editar_solicitacao", { p_solicitacao: edicao.id, p: payload() })
      : await rpcSeguro("criar_solicitacao", { p: payload() });
    setOcupado(false);
    if (edicao) { if (error) return setMsg({ ok: false, texto: error.message }); return aoConcluir?.(); }
    if (error) { setResumo(null); return setMsg({ ok: false, texto: error.message }); }
    setResumo(null); setItens([]); setObs(""); setChamado(""); setPrazo(""); setTecnico(""); setTecnicoNome("");
    setEnd({ remetente: "", cep: "", rua: "", numero: "", complemento: "", bairro: "", cidade: "", uf: "" }); setSemEndereco(false);
    router.refresh();
    aoConcluir?.();
  }

  if (resumo) {
    const un = unidades.find((u) => u.id === unidade);
    const tec = tecnico === SEM_CADASTRO ? nomeTecnicoSemCadastro(tecnicoNome) : tecnicos.find((t) => t.id === tecnico)?.nome;
    return (
      <div className="card grid gap-4 sm:grid-cols-3">
        <div className="space-y-2 text-sm sm:col-span-2">
          <h2 className="font-medium">Resumo da solicitação</h2>
          <p><strong>{TIPOS[tipo]}</strong> · sai de {estoques.find((l) => l.id === origem)?.nome}</p>
          <p>Cliente: <strong>{un ? nomeUnidade(un) : unidade === CLIENTE_NOVO ? `${clienteAvulso.trim()} (não cadastrado)` : "-"}</strong> · finalidade: <strong>{FINALIDADES[finalidade]}</strong></p>
          <p>Chamado: {chamado.trim() || "-"}</p>
          <ul className="list-disc pl-5">
            {itens.filter((i) => i.produto_id !== "").map((i, k) => {
              const p = prod.get(i.produto_id as number);
              const kit = linhasKit(i, associados).filter((l) => l.on && l.qtd > 0).map((l) => `${l.qtd}× ${prod.get(l.produto_id)?.nome}`);
              return <li key={k}>{i.quantidade}× {p?.nome}{p?.usa_chip && ` (${CHIPS[i.chip ?? "novo"]})`}{kit.length > 0 && <span className="text-slate-600"> · kit: {kit.join(", ")}</span>}</li>;
            })}
          </ul>
          {envio ? (
            <p>Envio: {semEndereco ? "endereço ainda não definido" : `${end.remetente} · ${end.rua}, ${end.numero}${end.complemento ? ` ${end.complemento}` : ""}${end.bairro ? ` - ${end.bairro}` : ""} · ${end.cidade}/${end.uf} · CEP ${end.cep}`}</p>
          ) : separacao ? <p>Destino: definido depois da separação</p> : <p>Retira: <strong>{tec}</strong></p>}
          <p>Prazo: <strong>{dataBR(prazo)}</strong></p>
          {obs && <p className="text-slate-600">{obs}</p>}
          {vaiCompra && <p className="font-medium text-amber-700">Esta solicitação vai para o fluxo de compra: falta estoque livre de algum item.</p>}
          {msg && <MsgErro texto={msg.texto} fechar={() => setMsg(null)} />}
          <div className="flex gap-2">
            <button type="button" className="btn" disabled={ocupado} onClick={confirmar}>{ocupado ? "Salvando..." : "Confirmar"}</button>
            <button type="button" className="btn-sec" disabled={ocupado} onClick={() => setResumo(null)}>Voltar</button>
          </div>
        </div>
        <aside className="h-fit rounded-lg border border-slate-200 bg-slate-50 p-3 text-sm">
          <p className="text-xs text-slate-500">SLA ({total()} itens com o kit)</p>
          <p className="text-lg font-semibold text-marinho-900">{resumo.sla_dias} {resumo.sla_dias === 1 ? "dia útil" : "dias úteis"}</p>
          <p>até {dataBR(resumo.sla_data)}</p>
        </aside>
      </div>
    );
  }

  return (
    <form onSubmit={abrirResumo} noValidate className="card space-y-4">
      <h2 className="font-medium">{edicao ? `Editar solicitação #${edicao.id}` : "Nova solicitação"}</h2>
      <div className="grid gap-3 sm:grid-cols-2">
        <label className="text-sm">Tipo
          <select className="campo mt-1" value={tipo} onChange={(e) => setTipo(e.target.value as Tipo)}>
            {Object.entries(TIPOS).map(([v, n]) => <option key={v} value={v}>{n}</option>)}
          </select>
        </label>
        {estoques.length > 1 && (
          <label className="text-sm">Sai do estoque
            <select className="campo mt-1" value={origem} onChange={(e) => setOrigem(e.target.value ? Number(e.target.value) : "")} required>
              <option value="">Selecione</option>
              {estoques.map((l) => <option key={l.id} value={l.id}>{l.nome}</option>)}
            </select>
          </label>
        )}
        <div className="text-sm">Cliente / unidade
          <div className="mt-1"><Busca required value={unidade} onChange={(v) => { setUnidade(v); if (v !== CLIENTE_NOVO) setClienteAvulso(""); }} placeholder="Digite para buscar o cliente"
            opcoes={[OPCAO_CLIENTE_NOVO, ...unidades.map((u) => ({ value: u.id, label: nomeUnidade(u) }))]} /></div>
          {unidade === CLIENTE_NOVO && (
            <label className="mt-2 block text-sm">Nome do cliente (obrigatório; não cria cadastro)
              <input className="campo mt-1" value={clienteAvulso} onChange={(e) => setClienteAvulso(e.target.value)} required />
            </label>
          )}
        </div>
        <label className="text-sm">Finalidade
          <select className="campo mt-1" value={finalidade} onChange={(e) => setFinalidade(e.target.value)} required>
            <option value="">Selecione</option>
            {Object.entries(FINALIDADES).map(([v, n]) => <option key={v} value={v}>{n}</option>)}
          </select>
        </label>
      </div>

      <label className="block text-sm">Link do chamado no Jira (opcional)
        <input className="campo mt-1" value={chamado} onChange={(e) => setChamado(e.target.value)} placeholder="https://.../browse/HW-5698" />
      </label>

      <div className="space-y-2">
        <p className="text-sm font-medium">Itens</p>
        <ItensEditor itens={itens} onChange={setItens} produtos={produtos} associados={associados} unidades={unidades} chicote="sim" chip="sim" cards permiteVazio saldo={origem === "" ? undefined : (pid, cond) => livre.get(chaveS(pid, cond)) ?? 0} valido={itemValido} aviso={(it) => (semEstoque(it) ? "Sem estoque: vai para compra" : null)} />
      </div>

      {envio ? (
        <details className="rounded-lg border border-slate-200 p-3" open={envioAberto} onToggle={(e) => setEnvioAberto((e.target as HTMLDetailsElement).open)}>
          <summary className="cursor-pointer text-sm font-medium">Dados de envio</summary>
          <label className="mt-2 flex items-center gap-2 text-sm">
            <input type="checkbox" checked={semEndereco} onChange={(e) => setSemEndereco(e.target.checked)} /> Endereço ainda não definido
          </label>
          <div className="mt-2 grid gap-3 sm:grid-cols-6">
            {campo("remetente", "Nome do remetente", true, "sm:col-span-4")}
            {campo("cep", "CEP", true, "sm:col-span-2")}
            {campo("rua", "Rua", true, "sm:col-span-4")}
            {campo("numero", "Número", true, "sm:col-span-2")}
            {campo("complemento", "Complemento", false, "sm:col-span-3")}
            {campo("bairro", "Bairro", false, "sm:col-span-3")}
            {campo("cidade", "Cidade", true, "sm:col-span-4")}
            {campo("uf", "UF", true, "sm:col-span-2")}
          </div>
          <label className="mt-3 block text-sm sm:w-1/2">CPF/CNPJ do destinatário (opcional)
            <input className="campo mt-1" inputMode="numeric" value={documento} onChange={(e) => setDocumento(e.target.value)} />
          </label>
        </details>
      ) : separacao ? (
        <p className="rounded-lg bg-slate-50 px-3 py-2 text-sm text-slate-700">O destino (envio ou retirada) é definido depois da separação pela equipe de agendamento.</p>
      ) : (
        <div className="grid gap-3 sm:grid-cols-2">
          <label className="text-sm">Técnico que vai retirar
            <select className="campo mt-1" value={tecnico} onChange={(e) => setTecnico(e.target.value ? Number(e.target.value) : "")} required>
              <option value="">Selecione</option>
              {tecnicos.map((t) => <option key={t.id} value={t.id}>{t.nome} ({VINCULOS[t.vinculo]})</option>)}
              <option value={SEM_CADASTRO}>Técnico não cadastrado</option>
            </select>
          </label>
          {tecnico === SEM_CADASTRO && (
            <label className="text-sm">Nome (opcional)
              <input className="campo mt-1" value={tecnicoNome} onChange={(e) => setTecnicoNome(e.target.value)} />
            </label>
          )}
        </div>
      )}

      <label className="block text-sm sm:w-1/2">Prazo{separacao ? "" : ` (${envio ? "envio" : "retirada"})`}
        <input type="date" className="campo mt-1" value={prazo} min={hojeSP()} onChange={(e) => setPrazo(e.target.value)} required />
      </label>
      <label className="block text-sm">Observação
        <textarea className="campo mt-1" rows={2} value={obs} onChange={(e) => setObs(e.target.value)} />
      </label>
      {msg && <MsgErro texto={msg.texto} fechar={() => setMsg(null)} />}
      {edicao ? (
        <div className="flex gap-2">
          <button className="btn" disabled={ocupado}>{ocupado ? "Salvando..." : "Salvar alterações"}</button>
          <button type="button" className="btn-sec" disabled={ocupado} onClick={edicao.cancelar}>Cancelar</button>
        </div>
      ) : <button className="btn" disabled={ocupado}>Enviar</button>}
    </form>
  );
}

// Botão "Nova solicitação" + formulário; fecha sozinho depois de confirmar.
export function NovaSolicitacao(props: Omit<Parameters<typeof SolicitacaoForm>[0], "aoConcluir">) {
  const [aberto, setAberto] = useState(false);
  // O formulário só existe aberto: ao reabrir, ele vem limpo. A mensagem de sucesso some sozinha (~4 s).
  const [ok, mostrarOk, classeOk] = useSucesso();
  return (
    <div className="space-y-3">
      <div className="flex items-center gap-3">
        <button type="button" className={aberto ? "btn-sec" : "btn"} onClick={() => setAberto(!aberto)}>{aberto ? "Fechar" : "Nova solicitação"}</button>
        {ok && <span role="status" className={`text-sm text-green-700 ${classeOk}`}>{ok}</span>}
      </div>
      {aberto && <SolicitacaoForm {...props} aoConcluir={() => { setAberto(false); mostrarOk("Solicitação enviada. Ela fica pendente até o estoque aceitar."); }} />}
    </div>
  );
}
