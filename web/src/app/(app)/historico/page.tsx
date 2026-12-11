import Link from "next/link";
import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase/server";
import { getLocais, getUsuario } from "@/lib/dados";
import { Acao } from "@/components/Acao";
import { FiltrosHistorico } from "@/components/FiltrosHistorico";
import { Recarregar } from "@/components/Recarregar";
import { CardVisualizacao } from "@/components/CardVisualizacao";
import { ChamadoPilula } from "@/components/ChamadoPilula";
import { AbrirNf } from "@/components/ConcluirEnvio";
import { LinkDeclaracao } from "@/components/LinkDeclaracao";
import { nomeTecnicoSemCadastro, nomeModo, STATUS, TIPOS, VINCULOS, nomeItem, nomeUnidade, type Vinculo } from "@/lib/types";

export const dynamic = "force-dynamic";

type Mov = {
  id: number; tipo: string; status: string; data: string; chamado_url: string | null; observacao: string | null; numero_nf: string | null;
  modo_envio: string | null; codigo_rastreio: string | null; tecnico: { nome: string; vinculo: Vinculo } | null;
  local_origem_id: number | null; local_destino_id: number | null; criado_em: string;
  cliente_avulso: string | null; tecnico_nao_cadastrado: boolean | null; tecnico_nome: string | null;
  unidade: { nome: string; cliente: { nome: string } | null } | null; criador: { nome: string } | null;
  movimentacao_item: { quantidade: number; condicao: string; produto: { nome: string; usa_chip: boolean } | null }[];
};
type Sol = { id: number; movimentacao_id: number; chamado_url: string | null; responsavel_nome: string | null; finalizado_por_nome: string | null; cancelado_por_nome: string | null; tipo?: string; situacao?: string; nf_numero?: string | null; nf_arquivo?: string | null };
type Busca = { periodo?: string; de?: string; ate?: string; q?: string; tipo?: string; usuario?: string; situacao?: string; resp?: string; pagina?: string };
// Uma linha por entrega da solicitação (a parcial tem mais de uma: cada uma com o seu movimento e a sua NF).
type Entrega = { solicitacao_id: number; movimentacao_id: number; parcial: boolean | null; nf_numero: string | null; nf_arquivo: string | null };

const POR_PAGINA = 50;
// Selo por tipo de movimento.
const SELO: Record<string, string> = {
  ENTRADA_COMPRA: "bg-emerald-100 text-emerald-900", SAIDA_CLIENTE: "bg-sky-100 text-sky-900", TRANSFERENCIA: "bg-indigo-100 text-indigo-900",
  DEVOLUCAO_CLIENTE: "bg-teal-100 text-teal-900", DESCARTE: "bg-red-100 text-red-800", AJUSTE: "bg-amber-100 text-amber-900",
  CONSUMO_INTERNO: "bg-slate-200 text-slate-800", TROCA_CHIP: "bg-violet-100 text-violet-900",
};
const TZ = "America/Sao_Paulo";
const diaSP = (d: Date) => d.toLocaleDateString("sv-SE", { timeZone: TZ }); // YYYY-MM-DD
const hora = (d: string) => new Date(d).toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit", timeZone: TZ });
const hw = (url: string) => url.match(/HW-\d+/i)?.[0].toUpperCase() ?? "abrir chamado";
const somaDias = (dia: string, n: number) => { const d = new Date(`${dia}T12:00:00Z`); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };

// Período em dias de São Paulo (YYYY-MM-DD, inclusivo). Padrão: últimos 7 dias.
function periodoDe(b: Busca) {
  const hoje = diaSP(new Date());
  const p = b.periodo ?? "7d";
  if (p === "hoje") return { p, de: hoje, ate: hoje };
  if (p === "30d") return { p, de: somaDias(hoje, -29), ate: hoje };
  if (p === "mes") return { p, de: `${hoje.slice(0, 8)}01`, ate: hoje };
  if (p === "custom") return { p, de: b.de || somaDias(hoje, -6), ate: b.ate || hoje };
  return { p: "7d", de: somaDias(hoje, -6), ate: hoje };
}
// Meia-noite de São Paulo (UTC-3, sem horário de verão) em ISO, para filtrar criado_em.
const inicioSP = (dia: string) => `${dia}T00:00:00-03:00`;

function tituloDia(dia: string) {
  const hoje = diaSP(new Date());
  if (dia === hoje) return "Hoje";
  if (dia === somaDias(hoje, -1)) return "Ontem";
  const d = new Date(`${dia}T12:00:00-03:00`);
  return `${d.toLocaleDateString("pt-BR", { weekday: "short", timeZone: TZ }).replace(".", "")}, ${dia.split("-").reverse().join("/")}`;
}

export default async function Historico({ searchParams }: { searchParams: Busca }) {
  const usuario = (await getUsuario())!;
  // O técnico não tem telas (o layout mostra o aviso).
  if ((usuario.perfil as string) === "tecnico") redirect("/");
  const sb = supabaseServer();
  const { p, de, ate } = periodoDe(searchParams);
  const q = (searchParams.q ?? "").trim();
  const pagina = Math.max(1, Number(searchParams.pagina) || 1);

  // Busca (item, cliente, HW do chamado ou nº da solicitação): resolve em ids e filtra no servidor.
  const filtros: string[] = [];
  if (q) {
    const like = `%${q.replace(/[%,()]/g, " ")}%`;
    const num = /^#?\d+$/.test(q) ? Number(q.replace("#", "")) : null;
    const [prods, clientes, unids, sols] = await Promise.all([
      sb.from("produto").select("id").ilike("nome", like).limit(200),
      sb.from("cliente").select("id").ilike("nome", like).limit(200),
      sb.from("unidade_cliente").select("id").ilike("nome", like).limit(200),
      num != null
        ? sb.from("solicitacao_acoes").select("movimentacao_id").eq("id", num)
        : sb.from("solicitacao_acoes").select("movimentacao_id").ilike("chamado_url", like).limit(200),
    ]);
    const prodIds = (prods.data ?? []).map((x) => x.id);
    const cliIds = (clientes.data ?? []).map((x) => x.id);
    const { data: unCli } = cliIds.length ? await sb.from("unidade_cliente").select("id").in("cliente_id", cliIds) : { data: [] };
    const unIds = [...new Set([...(unids.data ?? []), ...(unCli ?? [])].map((x) => x.id))];
    const { data: movItens } = prodIds.length ? await sb.from("movimentacao_item").select("movimentacao_id").in("produto_id", prodIds).limit(1000) : { data: [] };
    const movIds = [...new Set([...(movItens ?? []).map((x) => x.movimentacao_id), ...((sols.data ?? []) as { movimentacao_id: number | null }[]).map((x) => x.movimentacao_id).filter((x): x is number => x != null)])];
    filtros.push(`chamado_url.ilike.${like}`, `cliente_avulso.ilike.${like}`);
    if (unIds.length) filtros.push(`unidade_id.in.(${unIds.join(",")})`);
    if (movIds.length) filtros.push(`id.in.(${movIds.join(",")})`);
    if (num != null) filtros.push(`id.eq.${num}`);
  }

  // Filtro de situação (Encerrada parcialmente / Em transporte): os movimentos das entregas dessas solicitações.
  let movsSituacao: number[] | null = null;
  if (searchParams.situacao === "encerrada_parcial" || searchParams.situacao === "em_transporte") {
    const { data: sp } = await sb.from("solicitacao_acoes").select("id,movimentacao_id").eq("situacao", searchParams.situacao).limit(500);
    const solIds = ((sp ?? []) as { id: number; movimentacao_id: number | null }[]);
    const { data: ent } = solIds.length ? await sb.from("solicitacao_entrega").select("movimentacao_id").in("solicitacao_id", solIds.map((x) => x.id)) : { data: [] };
    movsSituacao = [...new Set([...((ent ?? []) as { movimentacao_id: number | null }[]).map((x) => x.movimentacao_id), ...solIds.map((x) => x.movimentacao_id)].filter((x): x is number => x != null))];
  }

  // Filtro Responsável: os movimentos (e as entregas parciais) das solicitações desse responsável (ou sem).
  let movsResp: number[] | null = null;
  if (searchParams.resp) {
    const base = sb.from("solicitacao_acoes").select("id,movimentacao_id");
    const { data: sr } = await (searchParams.resp === "sem" ? base.is("responsavel_id", null) : base.eq("responsavel_id", searchParams.resp)).limit(2000);
    const sol = (sr ?? []) as { id: number; movimentacao_id: number | null }[];
    const { data: ent } = sol.length ? await sb.from("solicitacao_entrega").select("movimentacao_id").in("solicitacao_id", sol.map((x) => x.id)) : { data: [] };
    movsResp = [...new Set([...((ent ?? []) as { movimentacao_id: number | null }[]).map((x) => x.movimentacao_id), ...sol.map((x) => x.movimentacao_id)].filter((x): x is number => x != null))];
    if (movsSituacao) { const so = new Set(movsSituacao); movsResp = movsResp.filter((x) => so.has(x)); }
  }
  const movsFiltro = movsResp ?? movsSituacao;

  let consulta = sb.from("movimentacao")
    .select("id,tipo,status,data,criado_em,chamado_url,observacao,numero_nf,modo_envio,codigo_rastreio,cliente_avulso,tecnico_nao_cadastrado,tecnico_nome,tecnico(nome,vinculo),local_origem_id,local_destino_id, unidade:unidade_cliente(nome, cliente(nome)), criador:usuario!movimentacao_criado_por_fkey(nome), movimentacao_item(quantidade, condicao, produto(nome, usa_chip))", { count: "exact" })
    .gte("criado_em", inicioSP(de)).lt("criado_em", inicioSP(somaDias(ate, 1)));
  if (searchParams.tipo) consulta = consulta.eq("tipo", searchParams.tipo);
  if (searchParams.usuario) consulta = consulta.eq("criado_por", searchParams.usuario);
  if (filtros.length) consulta = consulta.or(filtros.join(","));
  if (movsFiltro) consulta = consulta.in("id", movsFiltro.length ? movsFiltro : [-1]);
  const [{ todos }, { data, count, error }, us] = await Promise.all([
    getLocais(usuario),
    consulta.order("criado_em", { ascending: false }).order("id", { ascending: false }).range(0, pagina * POR_PAGINA - 1),
    sb.from("usuario").select("id,nome,perfil").eq("ativo", true).neq("perfil", "tecnico").order("nome"),
  ]);
  const quemResponde = ((us.data ?? []) as { id: string; nome: string; perfil: string }[]).filter((u) => ["admin", "operador", "lider_estoque"].includes(u.perfil));
  const movs = (data ?? []) as unknown as Mov[];
  const total = count ?? movs.length;

  // Movimentos que vieram de uma solicitação: número, chamado, responsável e quem finalizou (pela view).
  const ids = movs.map((m) => m.id);
  // Entregas parciais: cada movimento aponta para a solicitação pela solicitacao_entrega.
  const COLS_SOL = "id,movimentacao_id,chamado_url,responsavel_nome,finalizado_por_nome,cancelado_por_nome,tipo,situacao,nf_numero,nf_arquivo";
  const [{ data: sols }, { data: ents }] = ids.length
    ? await Promise.all([
      sb.from("solicitacao_acoes").select(COLS_SOL).in("movimentacao_id", ids),
      sb.from("solicitacao_entrega").select("solicitacao_id,movimentacao_id,parcial,nf_numero,nf_arquivo").in("movimentacao_id", ids),
    ])
    : [{ data: [] }, { data: [] }];
  const entregas = (ents ?? []) as Entrega[];
  const daEntrega = new Map(entregas.map((e) => [e.movimentacao_id, e]));
  const conhecidas = new Set(((sols ?? []) as Sol[]).map((s) => s.id));
  const faltam = [...new Set(entregas.map((e) => e.solicitacao_id).filter((id) => !conhecidas.has(id)))];
  const { data: outras } = faltam.length ? await sb.from("solicitacao_acoes").select(COLS_SOL).in("id", faltam) : { data: [] };
  const porId = new Map([...((sols ?? []) as Sol[]), ...((outras ?? []) as Sol[])].map((s) => [s.id, s]));
  const daMov = new Map(((sols ?? []) as Sol[]).map((s) => [s.movimentacao_id, s]));
  for (const e of entregas) { const s = porId.get(e.solicitacao_id); if (s) daMov.set(e.movimentacao_id, s); }
  const nome = new Map(todos.map((l) => [l.id, l.nome]));
  const tecnicoLocal = new Set(todos.filter((l) => l.tipo === "tecnico").map((l) => l.id)); // envio para o carro do técnico
  const nomeUn = (m: Mov) => m.unidade ? nomeUnidade({ id: 0, cliente_id: 0, nome: m.unidade.nome, cliente: m.unidade.cliente }) : m.cliente_avulso ? `${m.cliente_avulso} (não cadastrado)` : null;
  const rota = (m: Mov) => {
    const de = m.local_origem_id ? nome.get(m.local_origem_id) : m.tipo === "DEVOLUCAO_CLIENTE" ? nomeUn(m) : null;
    const para = m.local_destino_id ? nome.get(m.local_destino_id) : m.tipo === "SAIDA_CLIENTE" ? nomeUn(m) : null;
    return [de, para].filter(Boolean).join(" → ") || "-";
  };
  const rotuloTipo = (m: Mov) => (m.tipo === "TRANSFERENCIA" && tecnicoLocal.has(m.local_destino_id ?? 0) ? "Envio técnico" : TIPOS[m.tipo] ?? m.tipo);

  // Agrupa por dia (São Paulo).
  const dias: { dia: string; movs: Mov[] }[] = [];
  for (const m of movs) {
    const dia = diaSP(new Date(m.criado_em));
    const g = dias[dias.length - 1];
    if (g?.dia === dia) g.movs.push(m); else dias.push({ dia, movs: [m] });
  }
  const url = (extra: Record<string, string>) => `?${new URLSearchParams({ ...Object.fromEntries(Object.entries(searchParams).filter(([, v]) => v)), ...extra }).toString()}`;
  const tiposFiltro = Object.entries(TIPOS).filter(([k]) => k !== "ENVIO_TECNICO") as [string, string][];

  return (
    <div className="space-y-3">
      <h1 className="flex items-center gap-2 text-xl font-bold text-marinho-900">Histórico de movimentações
        <span className="ml-auto"><Recarregar tabelas={["movimentacao", "solicitacao"]} /></span></h1>
      <FiltrosHistorico periodo={p} de={de} ate={ate} q={q} tipo={searchParams.tipo ?? ""} usuario={searchParams.usuario ?? ""} situacao={searchParams.situacao ?? ""} resp={searchParams.resp ?? ""} responsaveis={quemResponde}
        tipos={tiposFiltro} usuarios={(us.data ?? []) as { id: string; nome: string }[]} />
      <p className="text-sm text-slate-600">
        <strong>{total}</strong> {total === 1 ? "movimentação" : "movimentações"} de {de.split("-").reverse().join("/")} a {ate.split("-").reverse().join("/")}
        {total > movs.length && ` · mostrando ${movs.length}`}
      </p>
      {error && <p className="text-sm text-marca-700">{error.message}</p>}

      {dias.map(({ dia, movs: doDia }) => (
        <section key={dia}>
          <h2 className="sticky top-0 z-20 -mx-4 bg-slate-50/95 px-4 py-1.5 text-sm font-semibold text-marinho-900 backdrop-blur">{tituloDia(dia)} <span className="font-normal text-slate-500">· {doDia.length}</span></h2>
          <ul className="space-y-2">
            {doDia.map((m) => {
              const s = daMov.get(m.id);
              const ent = daEntrega.get(m.id);
              // NF desta entrega (na parcial, cada entrega tem a sua); sem a tabela de entregas, a da solicitação.
              const nfArq = ent ? ent.nf_arquivo : s?.nf_arquivo;
              const nfNum = ent ? ent.nf_numero : s?.nf_numero;
              const estornada = m.status === "cancelado";
              const chamado = s?.chamado_url ?? m.chamado_url;
              const qtd = m.movimentacao_item.reduce((t, i) => t + i.quantidade, 0);
              const difere = s?.finalizado_por_nome && s.responsavel_nome && s.finalizado_por_nome !== s.responsavel_nome;
              return (
                <li key={m.id}>
                <CardVisualizacao className={`card text-sm ${estornada ? "opacity-60" : ""}`} titulo={`${rotuloTipo(m)} #${m.id}`}
                  solicitacaoId={s?.id ?? null} movimentacaoId={m.id} cliente={nomeUn(m)} dados={{ mov: String(m.id) }}
                  cabecalho={<>
                  <div className="flex flex-wrap items-start justify-between gap-2">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className={`rounded-md px-2 py-0.5 text-xs font-semibold ${SELO[m.tipo] ?? "bg-slate-100"}`}>{rotuloTipo(m)}</span>
                      <strong className={estornada ? "line-through" : ""}>{rota(m)}</strong>
                      {estornada && <span className="rounded-full bg-slate-200 px-2 py-0.5 text-xs">estornada</span>}
                      {m.tipo === "TRANSFERENCIA" && m.status === "em_transito" && <span className="rounded-full bg-sky-100 px-2 py-0.5 text-xs">{STATUS.em_transito}</span>}
                      {ent?.parcial && <span className="rounded-full bg-orange-100 px-2 py-0.5 text-xs font-medium text-orange-900">Entrega parcial</span>}
                      {s?.situacao === "encerrada_parcial" && <span className="rounded-full bg-orange-200 px-2 py-0.5 text-xs font-semibold text-orange-950">Encerrada parcialmente</span>}
                      {s?.situacao === "em_transporte" && <span className="rounded-full bg-sky-100 px-2 py-0.5 text-xs font-semibold text-sky-900">Em transporte</span>}
                    </div>
                    <span className="text-xs text-slate-500">{hora(m.criado_em)} · por {m.criador?.nome ?? "-"}</span>
                  </div>
                  <div className="mt-1 flex flex-wrap gap-x-4 gap-y-1 text-xs text-slate-600">
                    {s && <span>Solicitação <strong>#{s.id}</strong></span>}
                    {chamado && <ChamadoPilula url={chamado} />}
                    {s && <span>Responsável <strong>{s.responsavel_nome ?? "-"}</strong></span>}
                    {s?.finalizado_por_nome && (
                      <span className={difere ? "text-amber-700" : ""}>
                        {difere ? `⚠ Finalizado por ${s.finalizado_por_nome} (responsável: ${s.responsavel_nome})` : <>Finalizado por <strong>{s.finalizado_por_nome}</strong></>}
                      </span>
                    )}
                    {s?.cancelado_por_nome && <span>Cancelado por <strong>{s.cancelado_por_nome}</strong></span>}
                    {m.data !== diaSP(new Date(m.criado_em)) && <span>data do movimento {m.data.split("-").reverse().join("/")}</span>}
                    {m.numero_nf && <span>NF {m.numero_nf}</span>}
                    {m.modo_envio && <span>Envio: {nomeModo(m.modo_envio)}{m.tecnico ? ` · ${m.tecnico.nome} (${VINCULOS[m.tecnico.vinculo]})` : m.tecnico_nao_cadastrado ? ` · ${nomeTecnicoSemCadastro(m.tecnico_nome)}` : ""}{m.codigo_rastreio && ` · rastreio ${m.codigo_rastreio}`}</span>}
                  </div>
                  <p className="mt-2 text-xs text-slate-600">{m.movimentacao_item.length} {m.movimentacao_item.length === 1 ? "item" : "itens"} · {qtd} un. <span className="text-marinho-700 underline">Ver detalhes e trajeto</span></p>
                  </>}
                  rodape={s?.tipo === "envio_dispositivo" && (s.situacao === "atendida" || s.situacao === "em_transporte") ? <LinkDeclaracao id={s.id} /> : undefined}
                  corpo={<>
                    {nfArq ? <p className="mt-3"><AbrirNf caminho={nfArq} numero={nfNum} /></p> : null}
                    <div className="mt-3">
                      <h3 className="mb-1 font-medium text-marinho-900">Itens</h3>
                      <ul className="mt-1 divide-y divide-slate-100 rounded-lg border border-slate-100">
                        {m.movimentacao_item.map((i, k) => (
                          <li key={k} className="flex items-center gap-2 px-2 py-1">
                            <span className="min-w-12 rounded-full bg-slate-100 px-2 py-0.5 text-center text-xs font-semibold">{i.quantidade}×</span>
                            {nomeItem(i.produto?.nome, i.produto?.usa_chip, i.condicao)}
                          </li>
                        ))}
                      </ul>
                    </div>
                  {m.observacao && <p className="mt-2 rounded-lg bg-slate-50 px-3 py-2 text-slate-700"><span className="mr-1 text-xs font-semibold text-slate-500">Obs.</span>{m.observacao}</p>}
                  {usuario.perfil === "admin" && m.status === "registrado" && (
                    <div className="mt-2 flex justify-end border-t border-slate-100 pt-2">
                      <Acao fn="estornar_movimentacao" args={{ p_id: m.id }} texto="Estornar" secundario pedirMotivo confirmar="Estornar esta movimentação?" />
                    </div>
                  )}
                  </>} />
                </li>
              );
            })}
          </ul>
        </section>
      ))}
      {movs.length === 0 && !error && <p className="text-sm text-slate-500">Nada encontrado neste período.</p>}
      {total > movs.length && (
        <div className="flex justify-center">
          <Link scroll={false} className="btn-sec" href={url({ pagina: String(pagina + 1) })}>Carregar mais ({total - movs.length} restantes)</Link>
        </div>
      )}
      <p className="text-xs text-slate-500">{STATUS.registrado}: a movimentação já alterou o saldo. Estornadas ficam apagadas e não contam mais no saldo.</p>
    </div>
  );
}
