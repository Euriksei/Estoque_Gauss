"use client";
import { useEffect, useRef, useState } from "react";
import { useSucesso } from "@/lib/useSucesso";
import { mesclarCep, useCep } from "@/lib/cep";
import { MsgErro } from "@/components/MsgErro";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { Busca } from "@/components/Busca";
import { ItensEditor, itemVazio, itensParaRpc, kitPendente, linhasKit } from "@/components/ItensEditor";
import { ChamadoPilula } from "@/components/ChamadoPilula";
import { BadgeSentido, Bloco } from "@/components/BlocosPedido";
import { CHIPS, CLIENTE_NOVO, nomeTecnicoSemCadastro, OPCAO_CLIENTE_NOVO, TECNICO_NAO_CADASTRADO, VINCULOS, hojeSP, msgChamadoRepetido, nomeUnidade, numeroChamado, type Associado, type ItemForm, type Local, type Produto, type Tecnico, type Unidade } from "@/lib/types";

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
// "Enviar" (ou "Salvar alterações") abre a tela de confirmação com o SLA; "Confirmar e enviar" grava.
export type SaldoLivre = { local_id: number; produto_id: number; condicao: string; quantidade: number };
// Edição (editar_solicitacao, antes do aceite): o formulário vem preenchido; salvar também passa pela confirmação.
export type InicialSolicitacao = {
  tipo: string; origem_id: number | null; unidade_id: number | null; cliente_avulso: string | null; finalidade: string | null; chamado_url: string | null;
  prazo: string | null; prazo_indefinido?: boolean; observacao: string | null; endereco_indefinido: boolean; documento: string | null;
  end: { remetente: string; cep: string; rua: string; numero: string; complemento: string; bairro: string; cidade: string; uf: string };
  tecnico_id: number | null; tecnico_nao_cadastrado: boolean; tecnico_nome: string | null; itens: ItemForm[];
};

export function SolicitacaoForm({ produtos, associados, unidades, estoques, tecnicos, saldo, aoConcluir, edicao, autor }: {
  produtos: Produto[]; associados: Associado[]; unidades: Unidade[]; estoques: Local[]; tecnicos: Tecnico[]; saldo: SaldoLivre[]; aoConcluir?: () => void;
  // Em produção (só o admin): tipo e estoque travados, motivo obrigatório (exigeMotivo) e os itens já entregues
  // não podem ser removidos nem reduzidos abaixo do entregue (as quantidades vão somadas, como o banco espera).
  edicao?: { id: number; inicial: InicialSolicitacao; cancelar: () => void; emProducao?: boolean; exigeMotivo?: boolean;
    entregues?: { produto_id: number; condicao: string | null; quantidade: number; nome: string }[] };
  autor?: string; // nome de quem está criando/editando (cabeçalho da confirmação)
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
  const [prazoIndef, setPrazoIndef] = useState(!!ini?.prazo_indefinido);
  const [conferi, setConferi] = useState(false); // confirmação obrigatória do chamado
  const [motivo, setMotivo] = useState(""); // motivo da alteração (editar_exige_motivo)
  const travado = !!edicao?.emProducao;
  const motivoOk = !edicao?.exigeMotivo || motivo.trim().length >= 5;
  // Chamado único (chamado_em_uso): consulta com debounce ao digitar e ao sair do campo; repetido bloqueia o envio.
  const [chamadoUso, setChamadoUso] = useState<{ id: number } | null>(null);
  const consulta = useRef(0);
  async function checarChamado(valor: string) {
    const n = ++consulta.current;
    if (!valor.trim()) return setChamadoUso(null);
    const { data, error } = await rpcSeguro<{ id: number }[] | { id: number } | null>("chamado_em_uso", { p_chave: valor.trim(), p_ignorar: edicao?.id ?? null });
    if (n !== consulta.current || error) return; // resposta velha, ou a função ainda não existe: não bloqueia
    const r = Array.isArray(data) ? data[0] : data;
    setChamadoUso(r?.id ? { id: r.id } : null);
  }
  useEffect(() => {
    const t = setTimeout(() => void checarChamado(chamado), 600);
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [chamado]);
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
    const base = { tipo, origem_id: origem, ...cli, finalidade, chamado_url: chamado.trim(), observacao: obs, ...(prazoIndef ? { prazo_indefinido: true } : { prazo, prazo_indefinido: false }), itens: linhas() };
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
    if (chamadoUso && erro(`Já existe a solicitação #${chamadoUso.id} com esse chamado.`)) return;
    for (const e of edicao?.entregues ?? []) {
      const pedidoAgora = linhas().filter((l) => l.produto_id === e.produto_id && (l.condicao || "novo") === (e.condicao || "novo")).reduce((t, l) => t + l.quantidade, 0);
      if (pedidoAgora < e.quantidade) return void erro(`${e.nome} já foi entregue (${e.quantidade} un.): não dá para remover nem reduzir abaixo disso.`);
    }
    // Em produção, o prazo que já estava gravado vale mesmo que já tenha passado.
    const prazoMantido = travado && !!prazo && prazo === (ini?.prazo ?? "");
    if (!prazoIndef && !prazoMantido && (!prazo || prazo < hojeSP()) && erro("Informe o prazo (ou marque Prazo não definido).")) return;
    setOcupado(true);
    const { data, error } = await rpcSeguro("calcular_sla", { p_total: total() });
    setOcupado(false);
    if (error) return setMsg({ ok: false, texto: error.message });
    const r = (Array.isArray(data) ? data[0] : data) as { sla_dias: number; sla_data: string };
    setConferi(false);
    setResumo(r);
  }

  async function confirmar() {
    setOcupado(true); setMsg(null);
    const { error } = edicao
      ? await rpcSeguro("editar_solicitacao", { p_solicitacao: edicao.id, p: payload(), ...(edicao.exigeMotivo ? { p_motivo: motivo.trim() } : {}) })
      : await rpcSeguro("criar_solicitacao", { p: payload() });
    setOcupado(false);
    // Erro: a confirmação continua aberta com a mensagem (o chamado repetido vira texto amigável).
    if (error) { if (/chamado/i.test(error.message)) void checarChamado(chamado); return setMsg({ ok: false, texto: msgChamadoRepetido(error.message, chamado) }); }
    if (edicao) { setResumo(null); return aoConcluir?.(); }
    setResumo(null); setItens([]); setObs(""); setChamado(""); setPrazo(""); setPrazoIndef(false); setTecnico(""); setTecnicoNome("");
    setEnd({ remetente: "", cep: "", rua: "", numero: "", complemento: "", bairro: "", cidade: "", uf: "" }); setSemEndereco(false);
    router.refresh();
    aoConcluir?.();
  }

  // Tela de confirmação (mesmo visual do modal do card): o formulário continua montado embaixo, então
  // "Voltar e corrigir" só fecha e mantém tudo preenchido.
  const confirmacao = (() => {
    if (!resumo) return null;
    const un = unidades.find((u) => u.id === unidade);
    const cliente = un ? nomeUnidade(un) : unidade === CLIENTE_NOVO ? clienteAvulso.trim() : "-";
    const tec = tecnico === SEM_CADASTRO ? nomeTecnicoSemCadastro(tecnicoNome) : tecnicos.find((t) => t.id === tecnico)?.nome;
    const num = numeroChamado(chamado);
    const ls = linhas();
    const compra = [...falta].map((k) => { const [pid, cond] = k.split("|"); const p = prod.get(Number(pid)); return p ? `${p.nome}${p.usa_chip ? ` (${CHIPS[cond] ?? cond})` : ""}` : ""; }).filter(Boolean);
    const fecharConf = () => { if (!ocupado) setResumo(null); };
    return (
      <div className="fixed inset-0 z-50 flex items-stretch justify-center bg-black/50 animate-fade-in motion-reduce:animate-none sm:items-center sm:p-6" onClick={fecharConf}
        onKeyDown={(e) => { if (e.key === "Escape") fecharConf(); }}>
        <div role="dialog" aria-modal="true" aria-label="Confirmar solicitação" onClick={(e) => e.stopPropagation()}
          className="flex h-full w-full flex-col bg-white text-base shadow-2xl animate-slide-up motion-reduce:animate-none sm:h-auto sm:max-h-[90vh] sm:max-w-5xl sm:animate-scale-in sm:rounded-xl">
          <div className="flex-1 overflow-y-auto p-5 sm:p-7">
            <div className="flex flex-wrap items-start justify-between gap-4">
              <div className="space-y-2">
                <div className="flex flex-wrap items-center gap-3">
                  <BadgeSentido tipo={tipo} />
                  <h2 className="text-2xl font-bold text-marinho-900">{cliente}
                    {unidade === CLIENTE_NOVO && <span className="ml-1.5 rounded-full bg-slate-200 px-2 py-0.5 align-middle text-[11px] font-medium text-slate-600">não cadastrado</span>}</h2>
                </div>
                <p className="text-sm text-slate-600">{edicao ? `Editar solicitação #${edicao.id}` : "Nova solicitação"}{autor && ` · por ${autor}`} · sai de {estoques.find((l) => l.id === origem)?.nome ?? "-"}</p>
              </div>
              <ChamadoPilula url={chamado.trim() || null} grande />
            </div>

            {(compra.length > 0 || (envio && semEndereco)) && (
              <div className="mt-4 space-y-1 rounded-lg border border-amber-300 bg-amber-50 px-4 py-3 text-sm text-amber-900" role="note">
                {compra.length > 0 && <p><strong>Vai para Em compra</strong> (sem estoque livre): {compra.join(", ")}.</p>}
                {envio && semEndereco && <p><strong>Endereço não definido:</strong> o envio fica aguardando o endereço.</p>}
              </div>
            )}

            <div className="mt-5 grid gap-6 md:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
              <section>
                <div className="mb-2 flex items-baseline justify-between gap-2">
                  <h3 className="font-semibold text-marinho-900">Itens</h3>
                  <span className="text-sm text-slate-600">{ls.length} {ls.length === 1 ? "item" : "itens"} · {total()} un.</span>
                </div>
                <ul className="divide-y divide-slate-100 rounded-lg border border-slate-200 text-sm">
                  {itens.filter((i) => i.produto_id !== "").map((i, k) => {
                    const p = prod.get(i.produto_id as number);
                    const kit = linhasKit(i, associados).filter((l) => l.on && l.qtd > 0);
                    return (
                      <li key={k} className="px-3 py-2">
                        <p><strong className="tabular-nums">{i.quantidade}×</strong> {p?.nome}{p?.usa_chip && <span className="text-slate-600"> ({CHIPS[i.chip ?? "novo"]})</span>}</p>
                        {kit.map((l) => <p key={l.produto_id} className="pl-5 text-slate-600"><span className="tabular-nums">{l.qtd}×</span> {prod.get(l.produto_id)?.nome}</p>)}
                      </li>
                    );
                  })}
                </ul>
              </section>
              <aside className="space-y-3">
                <Bloco icone="relogio" titulo="Prazos">
                  <p>Prazo {prazoIndef ? <em className="text-slate-500">não definido</em> : <strong>{dataBR(prazo)}</strong>}</p>
                  <p>SLA previsto {resumo.sla_dias} {resumo.sla_dias === 1 ? "dia útil" : "dias úteis"} · até <strong>{dataBR(resumo.sla_data)}</strong></p>
                </Bloco>
                <Bloco icone="alvo" titulo="Finalidade"><p>{FINALIDADES[finalidade] ?? "-"}</p></Bloco>
                {envio ? (
                  <Bloco icone="caminhao" titulo="Entrega">
                    {semEndereco ? <p className="text-amber-700">Endereço ainda não definido</p> : (
                      <address className="not-italic leading-relaxed">
                        <span className="block font-medium">{end.remetente}</span>
                        <span className="block">{[end.rua, end.numero].filter(Boolean).join(", ")}{end.complemento && ` - ${end.complemento}`}</span>
                        {end.bairro && <span className="block">{end.bairro}</span>}
                        <span className="block">{[end.cidade, end.uf].filter(Boolean).join("/")}{end.cep && ` · CEP ${end.cep}`}</span>
                      </address>
                    )}
                    {documento.trim() && <p className="mt-1">CPF/CNPJ {documento.trim()}</p>}
                  </Bloco>
                ) : separacao ? (
                  <Bloco icone="caminhao" titulo="Entrega"><p className="text-slate-600">Destino definido depois da separação</p></Bloco>
                ) : <Bloco icone="pessoa" titulo="Retirada"><p>{tec}</p></Bloco>}
                {obs.trim() && <Bloco icone="nota" titulo="Observação"><p className="whitespace-pre-line">{obs}</p></Bloco>}
              </aside>
            </div>
          </div>
          <div className="space-y-3 border-t border-slate-200 bg-slate-50 px-5 py-3 sm:rounded-b-xl">
            {msg && <MsgErro texto={msg.texto} fechar={() => setMsg(null)} />}
            {edicao?.exigeMotivo && (
              <label className="block text-sm font-medium text-marinho-900">Motivo da alteração <span className="text-marca-700">*</span>
                <textarea className="campo mt-1 font-normal" rows={2} maxLength={500} value={motivo} onChange={(e) => setMotivo(e.target.value)}
                  placeholder="Ex.: o cliente pediu mais 2 cases" />
                {!motivoOk && <span className="mt-0.5 block text-xs font-normal text-slate-500">Pelo menos 5 caracteres. Fica registrado no trajeto.</span>}
              </label>
            )}
            <div className="flex flex-wrap items-center justify-between gap-3">
              <label className="flex items-center gap-2 text-sm font-medium text-marinho-900">
                <input type="checkbox" className="h-4 w-4" checked={conferi} onChange={(e) => setConferi(e.target.checked)} autoFocus />
                {chamado.trim() ? <>Conferi o número do chamado <span className="font-mono">{num ?? chamado.trim()}</span></> : "Esta solicitação não tem chamado"}
              </label>
              <div className="flex flex-wrap gap-2">
                <button type="button" className="btn-sec" disabled={ocupado} onClick={fecharConf}>Voltar e corrigir</button>
                <button type="button" className="btn" disabled={ocupado || !conferi || !motivoOk} onClick={confirmar}>
                  {ocupado ? "Enviando..." : edicao ? "Confirmar alterações" : "Confirmar e enviar"}</button>
              </div>
            </div>
          </div>
        </div>
      </div>
    );
  })();

  return (
    <form onSubmit={abrirResumo} noValidate className="card space-y-4">
      <h2 className="font-medium">{edicao ? `Editar solicitação #${edicao.id}` : "Nova solicitação"}{travado && <span className="ml-2 rounded-full bg-sky-100 px-2 py-0.5 text-xs font-medium text-sky-900">em produção</span>}</h2>
      {travado && <p className="text-sm text-slate-600">Em produção não dá para mudar o tipo nem o estoque. Linhas que não mudarem mantêm a marcação do checklist; as novas ou alteradas entram desmarcadas.</p>}
      <div className="grid gap-3 sm:grid-cols-2">
        <label className="text-sm">Tipo
          <select className="campo mt-1 disabled:bg-slate-100" value={tipo} disabled={travado} title={travado ? "Em produção não dá para mudar o tipo" : undefined} onChange={(e) => setTipo(e.target.value as Tipo)}>
            {Object.entries(TIPOS).map(([v, n]) => <option key={v} value={v}>{n}</option>)}
          </select>
        </label>
        {estoques.length > 1 && (
          <label className="text-sm">Sai do estoque
            <select className="campo mt-1 disabled:bg-slate-100" value={origem} disabled={travado} onChange={(e) => setOrigem(e.target.value ? Number(e.target.value) : "")} required>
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
        <input className={`campo mt-1 ${chamadoUso ? "border-marca-500 ring-1 ring-marca-500" : ""}`} value={chamado} onChange={(e) => setChamado(e.target.value)}
          onBlur={() => void checarChamado(chamado)} placeholder="https://.../browse/HW-5698" aria-invalid={!!chamadoUso} />
        {chamadoUso && (
          <span className="mt-1 block text-sm font-medium text-marca-700" role="alert">
            Já existe a solicitação #{chamadoUso.id} com esse chamado · <a className="underline" href={`/solicitacoes?q=${chamadoUso.id}`} target="_blank" rel="noreferrer">abrir</a>
          </span>
        )}
      </label>

      <div className="space-y-2">
        <p className="text-sm font-medium">Itens</p>
        {(edicao?.entregues ?? []).length > 0 && (
          <div className="rounded-lg border border-emerald-200 bg-emerald-50 px-3 py-2 text-sm text-emerald-900">
            <p className="font-medium">🔒 Já entregue (numa entrega parcial): não dá para remover nem reduzir abaixo disso</p>
            <ul className="mt-1 list-disc pl-5">{edicao!.entregues!.map((e, k) => <li key={k}>{e.quantidade}× {e.nome} <span className="text-xs text-emerald-700">· já entregue</span></li>)}</ul>
          </div>
        )}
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

      <div className="flex flex-wrap items-end gap-x-4 gap-y-2">
        <label className="block text-sm sm:w-1/2">Prazo{separacao ? "" : ` (${envio ? "envio" : "retirada"})`}
          <input type="date" className="campo mt-1 disabled:bg-slate-100 disabled:text-slate-400" value={prazo} min={hojeSP()} disabled={prazoIndef}
            onChange={(e) => setPrazo(e.target.value)} required={!prazoIndef} />
        </label>
        <label className="flex items-center gap-2 pb-2 text-sm">
          <input type="checkbox" checked={prazoIndef} onChange={(e) => { setPrazoIndef(e.target.checked); if (e.target.checked) setPrazo(""); }} /> Prazo não definido
        </label>
      </div>
      <label className="block text-sm">Observação
        <textarea className="campo mt-1" rows={2} value={obs} onChange={(e) => setObs(e.target.value)} />
      </label>
      {msg && <MsgErro texto={msg.texto} fechar={() => setMsg(null)} />}
      {edicao ? (
        <div className="flex gap-2">
          <button className="btn" disabled={ocupado || !!chamadoUso}>{ocupado && !resumo ? "Calculando..." : "Salvar alterações"}</button>
          <button type="button" className="btn-sec" disabled={ocupado} onClick={edicao.cancelar}>Cancelar</button>
        </div>
      ) : <button className="btn" disabled={ocupado || !!chamadoUso}>Enviar</button>}
      {confirmacao}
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
