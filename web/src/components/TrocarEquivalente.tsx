"use client";
import { useEffect, useState } from "react";
import { createPortal } from "react-dom";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";

type KitLinha = { produto_id: number; nome: string; quantidade: number; livre?: number };
type KitGrupo = { grupo: string; obrigatorio: boolean; opcoes: { produto_id: number; nome: string; livre: number; leva?: KitLinha[] | null }[] };
// Quantidades do kit são POR UNIDADE trocada: o painel multiplica pela quantidade escolhida.
type Equivalente = { produto_id: number; nome: string; usa_chip: boolean; livre: number; atual: boolean; original: boolean;
  kit_sai?: KitLinha[] | null; kit_entra?: KitLinha[] | null; kit_grupos?: KitGrupo[] | null };

// Trocar por equivalente (trocar_item_equivalente): painel com os itens do mesmo grupo (equivalentes_item) e o
// saldo livre na origem, na mesma condição/chip da linha. Quantidade menor divide a linha; escolher o original
// = "Voltar ao original". A troca não fecha o modal do card: só recarrega os dados.
// Com kit: mostra a prévia (o que sai, o que entra com o saldo, e os grupos de escolha do kit novo);
// "Trocar também o kit" (p_com_kit) vem marcado; escolhas vão em p_escolhas {grupo: produto_id | 0 = nenhum}.
// Fica num portal no <body> (o modal do card tem transform na animação e prenderia o position: fixed).
export function TrocarEquivalente({ item, nome, quantidade, fechar }: { item: number; nome: string; quantidade: number; fechar: () => void }) {
  const router = useRouter();
  const [lista, setLista] = useState<Equivalente[] | null>(null);
  const [escolha, setEscolha] = useState<number | null>(null);
  const [qtd, setQtd] = useState(quantidade);
  const [motivo, setMotivo] = useState("");
  const [comKit, setComKit] = useState(true);
  const [escolhas, setEscolhas] = useState<Record<string, number | "">>({});
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");

  useEffect(() => {
    let vivo = true;
    void rpcSeguro<Equivalente[]>("equivalentes_item", { p_item: item }).then(({ data, error }) => {
      if (!vivo) return;
      if (error) { setErro(error.message); setLista([]); return; }
      setLista(data ?? []);
    });
    return () => { vivo = false; };
  }, [item]);

  const sel = lista?.find((e) => e.produto_id === escolha);
  const qtdOk = Number.isInteger(qtd) && qtd >= 1 && qtd <= quantidade;
  const n = qtdOk ? qtd : quantidade;
  const sai = sel?.kit_sai ?? [];
  const entra = sel?.kit_entra ?? [];
  const gruposKit = sel?.kit_grupos ?? [];
  const temKit = sai.length > 0 || entra.length > 0 || gruposKit.length > 0;
  const faltaEscolha = comKit ? gruposKit.filter((g) => g.obrigatorio && (escolhas[g.grupo] ?? "") === "").map((g) => g.grupo) : [];
  async function trocar() {
    if (!sel || ocupado) return;
    if (!qtdOk) return setErro(`Quantidade inválida: de 1 a ${quantidade}.`);
    if (faltaEscolha.length) return setErro(`Escolha uma opção do kit em: ${faltaEscolha.join(", ")}`);
    setOcupado(true); setErro("");
    const esc = Object.fromEntries(Object.entries(escolhas).filter(([, v]) => v !== "").map(([k, v]) => [k, Number(v)]));
    const { error } = await rpcSeguro("trocar_item_equivalente", {
      p_item: item, p_novo_produto: sel.produto_id, p_quantidade: qtd === quantidade ? null : qtd, p_motivo: motivo.trim() || null,
      ...(temKit ? { p_com_kit: comKit, p_escolhas: comKit && Object.keys(esc).length ? esc : null } : {}),
    });
    setOcupado(false);
    if (error) return setErro(error.message);
    fechar();
    router.refresh(); // a linha pode ter sido dividida ou juntada (ids novos)
  }

  const painel = (
    <div className="fixed inset-0 z-[60] flex items-end justify-center bg-black/40 animate-fade-in motion-reduce:animate-none sm:items-center sm:p-6"
      onClick={(e) => { e.stopPropagation(); if (!ocupado) fechar(); }}
      onKeyDown={(e) => { if (e.key === "Escape") { e.stopPropagation(); if (!ocupado) fechar(); } }}>
      <div role="dialog" aria-modal="true" aria-label="Trocar por equivalente" onClick={(e) => e.stopPropagation()}
        className="max-h-[92vh] w-full max-w-lg space-y-4 overflow-y-auto rounded-t-xl bg-white p-5 text-sm shadow-2xl animate-slide-up motion-reduce:animate-none sm:rounded-xl sm:animate-scale-in">
        <div className="flex items-start justify-between gap-3">
          <div>
            <h3 className="text-base font-semibold text-marinho-900">⇄ Trocar por equivalente</h3>
            <p className="text-slate-600">{quantidade}× {nome}</p>
          </div>
          <button type="button" className="btn-sec px-2 py-1" onClick={fechar} disabled={ocupado} aria-label="Fechar">✕</button>
        </div>

        {lista === null ? <p className="animate-pulse text-slate-500">Carregando os equivalentes...</p>
          : lista.length === 0 && !erro ? <p className="text-slate-500">Nenhum item equivalente cadastrado para este item.</p>
          : (
            <ul className="max-h-72 divide-y divide-slate-100 overflow-y-auto rounded-lg border border-slate-200" role="radiogroup" aria-label="Equivalentes">
              {lista.map((e) => {
                const semEstoque = e.livre <= 0 && !e.original;
                const off = e.atual || semEstoque;
                return (
                  <li key={e.produto_id}>
                    <label className={`flex items-center gap-3 px-3 py-2 ${off ? "cursor-not-allowed text-slate-400" : "cursor-pointer hover:bg-slate-50"} ${escolha === e.produto_id ? "bg-sky-50" : ""}`}>
                      <input type="radio" name={`equiv-${item}`} className="h-4 w-4" disabled={off} checked={escolha === e.produto_id} onChange={() => { setEscolha(e.produto_id); setEscolhas({}); setErro(""); }} />
                      <span className="flex-1">
                        {e.nome}
                        {e.original && <span className="ml-1.5 rounded-full bg-slate-100 px-2 py-0.5 text-[11px] font-medium text-slate-600">pedido</span>}
                        {e.atual && <span className="ml-1.5 rounded-full bg-sky-100 px-2 py-0.5 text-[11px] font-medium text-sky-800">atual</span>}
                      </span>
                      {e.livre > 0
                        ? <span className="tabular-nums text-xs text-slate-600">livre <strong>{e.livre}</strong></span>
                        : <span className="rounded-full bg-yellow-100 px-2 py-0.5 text-xs font-medium text-yellow-900">sem estoque</span>}
                    </label>
                  </li>
                );
              })}
            </ul>
          )}

        {sel && temKit && (
          <div className="space-y-2 rounded-lg border border-slate-200 bg-slate-50 p-3">
            <label className="flex items-center gap-2 font-medium text-marinho-900">
              <input type="checkbox" className="h-4 w-4" checked={comKit} onChange={(e) => setComKit(e.target.checked)} /> Trocar também o kit
            </label>
            {comKit ? (
              <>
                {sai.length > 0 && (
                  <p><span className="font-semibold text-marca-700">Sai:</span> {sai.map((k) => `${k.quantidade * n}× ${k.nome}`).join(", ")}</p>
                )}
                {entra.length > 0 && (
                  <p><span className="font-semibold text-emerald-700">Entra:</span>{" "}
                    {entra.map((k, i) => (
                      <span key={k.produto_id}>{i > 0 && ", "}{k.quantidade * n}× {k.nome}{" "}
                        {(k.livre ?? 0) > 0 ? <span className="text-xs text-slate-500">(livre {k.livre})</span>
                          : <span className="rounded-full bg-amber-100 px-1.5 py-0.5 text-[11px] font-medium text-amber-900">sem estoque</span>}
                      </span>
                    ))}
                  </p>
                )}
                {gruposKit.map((g) => {
                  const v = escolhas[g.grupo] ?? "";
                  const op = g.opcoes.find((o) => o.produto_id === v);
                  return (
                    <label key={g.grupo} className="block">{g.grupo}{g.obrigatorio && <span className="text-marca-700"> *</span>}
                      <select className={`campo mt-1 ${g.obrigatorio && v === "" ? "border-amber-400" : ""}`} value={v}
                        onChange={(e) => setEscolhas({ ...escolhas, [g.grupo]: e.target.value === "" ? "" : Number(e.target.value) })}>
                        <option value="">{g.obrigatorio ? "Escolha" : "Sem mudança"}</option>
                        <option value={0}>Nenhum</option>
                        {g.opcoes.map((o) => <option key={o.produto_id} value={o.produto_id}>{o.nome} {o.livre > 0 ? `(livre ${o.livre})` : "(sem estoque)"}</option>)}
                      </select>
                      {op?.leva && op.leva.length > 0 && <span className="mt-0.5 block text-xs text-slate-600">leva junto: {op.leva.map((l) => `${l.quantidade * n}× ${l.nome}`).join(", ")}</span>}
                    </label>
                  );
                })}
                {sai.length === 0 && entra.length === 0 && gruposKit.length === 0 && <p className="text-slate-500">O kit não muda.</p>}
              </>
            ) : <p className="text-slate-600">Só o item é trocado; o kit continua como está.</p>}
          </div>
        )}

        <div className="grid gap-3 sm:grid-cols-[8rem_1fr]">
          <label>Quantidade
            <input type="number" className="campo mt-1" min={1} max={quantidade} value={Number.isNaN(qtd) ? "" : qtd} onChange={(e) => setQtd(e.target.valueAsNumber)} />
            <span className="mt-0.5 block text-xs text-slate-500">{qtdOk && qtd < quantidade ? `divide a linha: ${quantidade - qtd} ficam` : `de 1 a ${quantidade}`}</span>
          </label>
          <label>Motivo (opcional)
            <input className="campo mt-1" maxLength={500} value={motivo} onChange={(e) => setMotivo(e.target.value)} placeholder="Ex.: a case pedida acabou" />
          </label>
        </div>

        {erro && <p role="alert" className="text-marca-700">{erro}</p>}
        <div className="flex justify-end gap-2">
          <button type="button" className="btn-sec" onClick={fechar} disabled={ocupado}>Cancelar</button>
          <button type="button" className="btn" onClick={trocar} disabled={!sel || ocupado || !qtdOk || faltaEscolha.length > 0}>
            {ocupado ? "Trocando..." : sel?.original ? "Voltar ao original" : "Trocar"}
          </button>
        </div>
      </div>
    </div>
  );
  return typeof document === "undefined" ? null : createPortal(painel, document.body);
}
