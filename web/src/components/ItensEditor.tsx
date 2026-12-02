"use client";
import { Busca } from "@/components/Busca";
import { CHIPS, REDES, nomeUnidade, type Associado, type ItemForm, type Produto, type Unidade } from "@/lib/types";

type Props = {
  itens: ItemForm[];
  onChange: (itens: ItemForm[]) => void;
  produtos: Produto[];
  associados: Associado[];
  unidades: Unidade[];
  // "reservado": usar item já reservado (saída/ajuste); "reservar": reservar no destino (transferência)
  reserva?: "reservado" | "reservar" | "nenhuma";
  permiteNegativo?: boolean; // ajuste de inventário: mostra Aumentar/Reduzir (a quantidade é sempre positiva)
  // "sim": cada item com associados (item_associado) ganha o "Com kit": um periférico por linha, com caixa e quantidade.
  chicote?: "sim" | "nenhum";
  // "sim": cada módulo de telemetria ganha a escolha do chip (sem chip, Claro, Vivo, Arqia).
  chip?: "sim" | "nenhum";
  // Saídas: saldo disponível da linha no local escolhido (null = não mostrar) e se a quantidade passou dele.
  disponivel?: (it: ItemForm) => { disponivel: number; passou: boolean } | null;
  cards?: boolean; // cada item num card, com os rótulos em todos (Solicitações)
  valido?: (it: ItemForm) => boolean; // card verde quando o item está completo
  aviso?: (it: ItemForm) => string | null; // aviso âmbar no card (ex.: sem estoque)
  permiteVazio?: boolean; // deixa tirar a última linha (pedido que leva só dedicado)
  // Saldo livre no estoque de origem por item + chip ("novo" = sem chip); null = não mostrar (entrada, ajuste...).
  // Com ele, o card mostra "Disponível" no item e "(disp. N)" em cada opção do kit, descontando o que os outros cards já usam.
  saldo?: (produto_id: number, condicao: string) => number | null;
};

export const itemVazio = (): ItemForm => ({ produto_id: "", quantidade: 1 });

export function ItensEditor({ itens, onChange, produtos, associados, unidades, reserva = "nenhuma", permiteNegativo, chicote = "nenhum", chip = "sim", disponivel, permiteVazio, cards, valido, aviso, saldo }: Props) {
  const nomeUn = (u: Unidade) => nomeUnidade(u);
  const nomeProd = new Map(produtos.map((p) => [p.id, p.nome]));

  // Uso de cada card (item principal + periféricos marcados do kit), por item|chip. O kit consome qtd do item x qtd do periférico.
  const usaChipP = (pid: number) => !!produtos.find((p) => p.id === pid)?.usa_chip;
  const chaveS = (pid: number, cond: string) => `${pid}|${cond}`;
  const usoCard = (it: ItemForm) => {
    const m = new Map<string, number>();
    if (it.produto_id === "") return m;
    const add = (k: string, q: number) => m.set(k, (m.get(k) ?? 0) + q);
    if (!usaChipP(it.produto_id) || it.chip) add(chaveS(it.produto_id, usaChipP(it.produto_id) ? it.chip! : "novo"), it.quantidade || 0);
    for (const l of linhasKit(it, associados)) if (l.on && l.qtd > 0) add(chaveS(l.produto_id, "novo"), l.qtd);
    return m;
  };
  const usos = saldo ? itens.map(usoCard) : [];
  const usoTotal = new Map<string, number>();
  for (const u of usos) for (const [k, q] of u) usoTotal.set(k, (usoTotal.get(k) ?? 0) + q);
  // Disponível para o card i = saldo − o que os OUTROS cards já pedem do mesmo item.
  const dispCard = (i: number, pid: number, cond = "novo") => {
    const s = saldo?.(pid, cond);
    if (s == null) return null;
    const k = chaveS(pid, cond);
    return Math.max(0, s - ((usoTotal.get(k) ?? 0) - (usos[i]?.get(k) ?? 0)));
  };
  const faltaCard = (i: number) => !!saldo && [...(usos[i] ?? new Map<string, number>()).entries()]
    .some(([k, q]) => { const [pid, cond] = k.split("|"); const d = dispCard(i, Number(pid), cond); return d != null && q > d; });
  // "(disp. N)" em cinza; na opção escolhida sem saldo suficiente, âmbar "disp. N, precisa M".
  const dispTxt = (i: number, pid: number, escolhido: boolean, cond = "novo") => {
    const d = dispCard(i, pid, cond);
    if (d == null) return null;
    const precisa = escolhido ? usos[i]?.get(chaveS(pid, cond)) ?? 0 : 0;
    const falta = escolhido && precisa > d;
    return <span className={`text-xs ${falta ? "font-medium text-amber-700" : "text-slate-500"}`}>({falta ? `disp. ${d}, precisa ${precisa}` : `disp. ${d}`})</span>;
  };

  function mudar(i: number, parte: Partial<ItemForm>) {
    onChange(itens.map((it, k) => (k === i ? { ...it, ...parte } : it)));
  }

  return (
    <div className="space-y-2">
      {itens.map((it, i) => (
        <div key={i} className={`grid grid-cols-12 items-end gap-2 ${cards ? `rounded-lg border p-3 ${aviso?.(it) || faltaCard(i) ? "border-yellow-300 bg-yellow-50" : valido?.(it) ? "border-emerald-300 bg-emerald-50" : "border-slate-200"}` : ""}`}>
          <div className="col-span-12 text-xs sm:col-span-5">{(cards || i === 0) && <span className="block">Item</span>}
            <Busca required value={it.produto_id} onChange={(v) => { const ob = !!produtos.find((p) => p.id === v)?.kit_escolha_obrigatoria; mudar(i, { produto_id: v, chip: undefined, kitObrigatorio: ob || undefined, kitAberto: ob || undefined, kit: undefined, kitGrupo: undefined }); }} placeholder="Digite para buscar o item"
              opcoes={produtos.map((p) => ({ value: p.id, label: p.nome }))} />
            {saldo && it.produto_id !== "" && (!usaChipP(it.produto_id) || it.chip) && (() => {
              const cond = usaChipP(it.produto_id) ? it.chip! : "novo";
              const d = dispCard(i, it.produto_id, cond);
              if (d == null) return null;
              const precisa = usos[i]?.get(chaveS(it.produto_id, cond)) ?? 0;
              return <span data-disponivel={d} className={`mt-0.5 block ${precisa > d ? "font-medium text-amber-700" : "text-slate-600"}`}>
                Disponível: {d}{precisa > d && ` (precisa ${precisa})`}</span>;
            })()}
          </div>
          {permiteNegativo && (
            <label className="col-span-5 text-xs sm:col-span-2">{(cards || i === 0) && "Ajuste"}
              <select className="campo" value={it.sentido ?? "mais"} onChange={(e) => mudar(i, { sentido: e.target.value as "mais" | "menos" })}>
                <option value="mais">Aumentar</option>
                <option value="menos">Reduzir</option>
              </select>
            </label>
          )}
          <label className="col-span-3 text-xs sm:col-span-1">{(cards || i === 0) && "Qtd."}
            <input type="number" className="campo" min={1} step={1} inputMode="numeric" value={it.quantidade || ""}
              onKeyDown={(e) => { if (["-", "+", "e", "E", ".", ","].includes(e.key)) e.preventDefault(); }}
              onChange={(e) => { const n = Math.floor(Number(e.target.value)); mudar(i, { quantidade: n > 0 ? n : 0 }); }} required />
          </label>
          {reserva !== "nenhuma" && (
            <div className="col-span-12 text-xs sm:col-span-3">{i === 0 && <span className="block">{reserva === "reservar" ? "Dedicado para (opcional)" : "Item reservado de (opcional)"}</span>}
              <Busca vazio="Estoque livre" placeholder="Estoque livre" opcoes={unidades.map((u) => ({ value: u.id, label: nomeUn(u) }))}
                value={(reserva === "reservar" ? it.reservar_para_unidade_id : it.reservado_unidade_id) ?? ""}
                onChange={(v) => mudar(i, reserva === "reservar" ? { reservar_para_unidade_id: v } : { reservado_unidade_id: v })} />
            </div>
          )}
          <button type="button" className="btn-sec col-span-2 whitespace-nowrap sm:col-span-1" title="Tira esta linha da lista antes de registrar" onClick={() => onChange(itens.filter((_, k) => k !== i))} disabled={!permiteVazio && itens.length === 1}>
            Tirar
          </button>
          {chip === "sim" && it.produto_id !== "" && produtos.find((x) => x.id === it.produto_id)?.usa_chip && (
            <label className="col-span-12 flex items-center gap-2 pl-1 text-sm">Chip{(() => { const r = produtos.find((x) => x.id === it.produto_id)?.chip_rede; return r ? ` (usa chip ${REDES[r]})` : ""; })()}
              <select className="campo w-auto" required value={it.chip ?? ""} onChange={(e) => mudar(i, { chip: e.target.value })}>
                <option value="">Escolha o chip</option>
                {Object.entries(CHIPS).map(([v, n]) => <option key={v} value={v}>{n}</option>)}
              </select>
            </label>
          )}
          {(() => { const a = aviso?.(it); return a && <p className="col-span-12 pl-1 text-xs font-medium text-amber-700">{a}</p>; })()}
          {(() => {
            const d = disponivel?.(it);
            return d && (
              <p data-disponivel={d.disponivel} className={`col-span-12 pl-1 text-xs ${d.passou ? "font-medium text-marca-700" : "text-slate-600"}`}>
                Disponível: {d.disponivel}{d.passou && " (a quantidade passa do disponível)"}
              </p>
            );
          })()}
          {chicote === "sim" && it.produto_id !== "" && associados.some((a) => a.produto_id === it.produto_id) && (() => {
            const linhas = linhasKit(it, associados);
            const grupos = [...new Set(associados.filter((a) => a.produto_id === it.produto_id && a.grupo).map((a) => a.grupo as string))];
            const disp = (l: LinhaKit) => {
              if (saldo) return dispTxt(i, l.produto_id, l.on);
              const d = l.on ? disponivel?.({ produto_id: l.produto_id, quantidade: l.qtd, reservado_unidade_id: it.reservado_unidade_id, reservar_para_unidade_id: it.reservar_para_unidade_id, sentido: it.sentido }) : null;
              return d && <span className={`text-xs ${d.passou ? "font-medium text-marca-700" : "text-slate-500"}`}>disponível: {d.disponivel}</span>;
            };
            const linha = (l: LinhaKit) => (
              <div key={l.chave} className={`flex flex-wrap items-center gap-2 ${l.nivel ? "pl-10" : "pl-5"}`}>
                <label className="flex items-center gap-2">
                  <input type="checkbox" checked={l.on} onChange={(e) => mudar(i, { kit: { ...it.kit, [l.chave]: { ...it.kit?.[l.chave], on: e.target.checked } } })} />
                  {nomeProd.get(l.produto_id)}{l.opcional && <span className="text-xs text-slate-500">(opcional)</span>}
                </label>
                {disp(l)}
              </div>
            );
            return (
              <div className="col-span-12 space-y-1 pl-1 text-sm">
                {it.kitObrigatorio ? <p>Kit <span className="text-xs text-slate-500">(escolha uma opção em cada grupo)</span></p> : <label className="flex flex-wrap items-center gap-2">
                  <input type="checkbox" checked={!it.kitAberto} onChange={(e) => mudar(i, { kitAberto: !e.target.checked, kit: undefined, kitGrupo: undefined })} />
                  Kit completo
                  <span className="text-xs text-slate-500">({linhasKit({ ...it, kitAberto: false }, associados).filter((l) => l.on).map((l, k, arr) => <span key={l.chave}>{nomeProd.get(l.produto_id)}{saldo && <> {dispTxt(i, l.produto_id, true)}</>}{k < arr.length - 1 && ", "}</span>)}{linhasKit({ ...it, kitAberto: false }, associados).every((l) => !l.on) && "nada obrigatório"})</span>
                </label>}
                {it.kitAberto && !it.kitObrigatorio && <p className="text-xs text-slate-500">Marque o que vai junto (a quantidade é a do kit).</p>}
                {it.kitAberto && linhas.filter((l) => !l.grupo && l.nivel === 0).map((l) => [linha(l), ...linhas.filter((x) => x.pai === l.produto_id && l.on).map(linha)])}
                {it.kitAberto && grupos.map((g) => (
                  <div key={g} className="space-y-1 pl-5">
                    <p className="text-xs text-slate-600">{g} (escolha um)</p>
                    {[{ associado_id: 0 }, ...associados.filter((a) => a.produto_id === it.produto_id && a.grupo === g)].map((a) => {
                      const l = linhas.find((x) => x.grupo === g && x.produto_id === a.associado_id);
                      return (
                        <div key={a.associado_id} className="space-y-1">
                          <div className="flex flex-wrap items-center gap-2 pl-5">
                            <label className="flex items-center gap-2">
                              <input type="radio" name={`kit-${i}-${g}`} checked={(it.kitGrupo?.[g] ?? (it.kitObrigatorio ? -1 : 0)) === a.associado_id} required={it.kitObrigatorio}
                                onChange={() => mudar(i, { kitGrupo: { ...it.kitGrupo, [g]: a.associado_id } })} />
                              {a.associado_id ? nomeProd.get(a.associado_id) : g.toLowerCase().startsWith("case") ? "Nenhuma" : "Nenhum"}
                            </label>
                            {saldo ? a.associado_id !== 0 && dispTxt(i, a.associado_id, !!l) : l && disp(l)}
                          </div>
                          {l && linhas.filter((x) => x.pai === l.produto_id).map(linha)}
                        </div>
                      );
                    })}
                  </div>
                ))}
              </div>
            );
          })()}
        </div>
      ))}
      <button type="button" className="btn-sec" onClick={() => onChange([...itens, itemVazio()])}>+ Adicionar item</button>
    </div>
  );
}

// Uma linha do kit: periférico do item (nível 0) ou associado da peça escolhida (nível 1, ex.: o plug da case).
export type LinhaKit = { chave: string; produto_id: number; qtd: number; on: boolean; opcional: boolean; grupo: string | null; nivel: 0 | 1; pai?: number };

// Monta o kit da linha a partir de item_associado: padrão = quantidade do associado x a do item; opcional vem
// desmarcado; no grupo só entra o escolhido. A peça escolhida traz os associados dela (um nível só).
export function linhasKit(it: ItemForm, associados: Associado[]): LinhaKit[] {
  const out: LinhaKit[] = [];
  if (it.produto_id === "") return out;
  // Kit completo (padrão): vale o kit como cadastrado, sem os ajustes; opcional e grupo sem escolha não vão.
  if (!it.kitAberto && !it.kitObrigatorio) it = { ...it, kit: undefined, kitGrupo: undefined };
  for (const a of associados.filter((x) => x.produto_id === it.produto_id)) {
    const chave = String(a.associado_id);
    if (a.grupo && it.kitGrupo?.[a.grupo] !== a.associado_id) continue;
    const on = a.grupo ? true : it.kit?.[chave]?.on ?? !a.opcional;
    const qtd = a.quantidade * (it.quantidade || 0);
    out.push({ chave, produto_id: a.associado_id, qtd, on, opcional: !!a.opcional, grupo: a.grupo ?? null, nivel: 0 });
    for (const b of associados.filter((x) => x.produto_id === a.associado_id)) {
      const c2 = `${a.associado_id}>${b.associado_id}`;
      out.push({ chave: c2, produto_id: b.associado_id, qtd: b.quantidade * qtd, on: on && (it.kit?.[c2]?.on ?? !b.opcional), opcional: !!b.opcional, grupo: null, nivel: 1, pai: a.associado_id });
    }
  }
  return out;
}

// Converte o formulário no formato que as funções do banco esperam. Com `associados`, cada periférico marcado
// do kit vira também uma linha (somando quando o mesmo item aparece em várias linhas).
export function itensParaRpc(itens: ItemForm[], associados: Associado[] = []) {
  const linhas = itens.map((i) => ({
    produto_id: i.produto_id,
    quantidade: i.sentido === "menos" ? -Math.abs(i.quantidade) : Math.abs(i.quantidade),
    reservado_unidade_id: i.reservado_unidade_id || null,
    reservar_para_unidade_id: i.reservar_para_unidade_id || null,
    condicao: i.chip || undefined,
  }));
  for (const i of itens) {
    for (const k of linhasKit(i, associados)) {
      if (!k.on || k.qtd <= 0) continue;
      const sinal = i.sentido === "menos" ? -1 : 1;
      const igual = linhas.find((l) => l.produto_id === k.produto_id && !l.condicao && l.reservado_unidade_id === (i.reservado_unidade_id || null) && l.reservar_para_unidade_id === (i.reservar_para_unidade_id || null));
      if (igual) igual.quantidade += sinal * k.qtd;
      else linhas.push({ produto_id: k.produto_id, quantidade: sinal * k.qtd, reservado_unidade_id: i.reservado_unidade_id || null, reservar_para_unidade_id: i.reservar_para_unidade_id || null, condicao: undefined });
    }
  }
  return linhas;
}

// Tablet (kit_escolha_obrigatoria): cada grupo do kit precisa de uma escolha (inclusive "Nenhum").
export const kitPendente = (itens: ItemForm[], associados: Associado[]) =>
  itens.some((it) => it.kitObrigatorio && associados.some((a) => a.produto_id === it.produto_id && a.grupo && it.kitGrupo?.[a.grupo] === undefined));

// Edição: remonta os cards do formulário a partir das linhas gravadas (o banco guarda tudo somado, kit incluído).
// Item principal = linha que não é periférico de outra linha; o kit dele é tirado das linhas (pelo que existe),
// em "Kit completo" quando bate com o padrão, senão periférico a periférico. O que sobrar vira item avulso.
export function itensDeLinhas(linhas: { produto_id: number; quantidade: number; condicao: string | null }[], produtos: Produto[], associados: Associado[]): ItemForm[] {
  const prod = new Map(produtos.map((p) => [p.id, p]));
  const chave = (pid: number, cond: string | null) => (prod.get(pid)?.usa_chip ? `${pid}|${cond ?? "novo"}` : String(pid));
  const pool = new Map<string, number>();
  for (const l of linhas) pool.set(chave(l.produto_id, l.condicao), (pool.get(chave(l.produto_id, l.condicao)) ?? 0) + l.quantidade);
  const tem = (pid: number, q: number) => (pool.get(String(pid)) ?? 0) >= q && q > 0;
  const tira = (pid: number, q: number) => pool.set(String(pid), (pool.get(String(pid)) ?? 0) - q);
  const presentes = new Set(linhas.map((l) => l.produto_id));
  const ehPeriferico = (pid: number) => associados.some((a) => a.associado_id === pid && presentes.has(a.produto_id) && a.produto_id !== pid);

  const out: ItemForm[] = [];
  for (const l of linhas.filter((x) => !ehPeriferico(x.produto_id))) {
    const k = chave(l.produto_id, l.condicao);
    const q = Math.min(l.quantidade, pool.get(k) ?? 0);
    if (q <= 0) continue;
    pool.set(k, (pool.get(k) ?? 0) - q);
    const p = prod.get(l.produto_id);
    const it: ItemForm = { produto_id: l.produto_id, quantidade: q, chip: p?.usa_chip ? l.condicao ?? "novo" : undefined };
    const assoc = associados.filter((a) => a.produto_id === l.produto_id);
    if (assoc.length) {
      const kit: Record<string, { on?: boolean }> = {};
      const kitGrupo: Record<string, number> = {};
      let padrao = true;
      for (const a of assoc) {
        const qa = a.quantidade * q;
        let on: boolean;
        if (a.grupo) {
          if (kitGrupo[a.grupo] && kitGrupo[a.grupo] !== 0) continue; // grupo já escolhido
          on = tem(a.associado_id, qa);
          if (on) { kitGrupo[a.grupo] = a.associado_id; padrao = false; } else if (kitGrupo[a.grupo] === undefined) kitGrupo[a.grupo] = 0;
        } else {
          on = tem(a.associado_id, qa);
          kit[String(a.associado_id)] = { on };
          if (on !== !a.opcional) padrao = false;
        }
        if (!on) continue;
        tira(a.associado_id, qa);
        for (const b of associados.filter((x) => x.produto_id === a.associado_id)) {
          const qb = b.quantidade * qa;
          const onB = tem(b.associado_id, qb);
          kit[`${a.associado_id}>${b.associado_id}`] = { on: onB };
          if (onB !== !b.opcional) padrao = false;
          if (onB) tira(b.associado_id, qb);
        }
      }
      if (p?.kit_escolha_obrigatoria) Object.assign(it, { kitObrigatorio: true, kitAberto: true, kit, kitGrupo });
      else if (!padrao) Object.assign(it, { kitAberto: true, kit, kitGrupo });
    }
    out.push(it);
  }
  // Sobras (pedidas além do kit ou sem item principal): itens avulsos.
  for (const [k, q] of pool) {
    if (q <= 0) continue;
    const [pid, cond] = k.split("|");
    const p = prod.get(Number(pid));
    out.push({ produto_id: Number(pid), quantidade: q, chip: p?.usa_chip ? cond ?? "novo" : undefined });
  }
  return out;
}
