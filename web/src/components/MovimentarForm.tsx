"use client";
import { useState } from "react";
import { useSucesso } from "@/lib/useSucesso";
import { MsgErro } from "@/components/MsgErro";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { Busca } from "@/components/Busca";
import { ItensEditor, itemVazio, itensParaRpc, kitPendente } from "@/components/ItensEditor";
import { CLIENTE_NOVO, OPCAO_CLIENTE_NOVO, TECNICO_NAO_CADASTRADO, MODOS, MODOS_COM_RASTREIO, TIPOS, VINCULOS, hojeSP, nomeItem, nomeUnidade, type Associado, type ItemForm, type Local, type Produto, type Tecnico, type Unidade } from "@/lib/types";

export type Saldo = { local_id: number; produto_id: number; condicao: string; reservado_unidade_id: number | null; quantidade: number };
// Tipos que tiram do estoque do local escolhido (no ajuste, só as linhas "Reduzir").
const SAIDAS = ["SAIDA_CLIENTE", "ENVIO_TECNICO", "CONSUMO_INTERNO", "DESCARTE", "AJUSTE"];

type Props = { saldo: Saldo[]; tipos: string[]; locais: Local[]; produtos: Produto[]; unidades: Unidade[]; associados: Associado[]; tecnicos: Tecnico[]; ehTecnico: boolean };

export function MovimentarForm({ saldo, tipos, locais, produtos, unidades, associados, tecnicos, ehTecnico }: Props) {
  const router = useRouter();
  const localInicial = locais.length === 1 ? locais[0].id : "";
  const [tipo, setTipo] = useState(tipos[0]);
  const [localId, setLocalId] = useState<number | "">(localInicial);
  const [data, setData] = useState(hojeSP);
  const [unidadeId, setUnidadeId] = useState<number | "">("");
  const [clienteAvulso, setClienteAvulso] = useState("");
  const [tecnicoNome, setTecnicoNome] = useState("");
  const [nf, setNf] = useState("");
  const [finalidade, setFinalidade] = useState("");
  const [chamado, setChamado] = useState("");
  const [modo, setModo] = useState("");
  const [rastreio, setRastreio] = useState("");
  const [tecnicoId, setTecnicoId] = useState<number | "">("");
  const [obs, setObs] = useState("");
  const [itens, setItens] = useState<ItemForm[]>([itemVazio()]);
  const [msg, setMsg] = useState<{ ok: boolean; texto: string } | null>(null); // só erros (ok: false)
  const [sucesso, mostrarSucesso, classeSucesso] = useSucesso();
  const [enviando, setEnviando] = useState(false);

  const cliente = tipo === "SAIDA_CLIENTE" || tipo === "DEVOLUCAO_CLIENTE";
  const saida = tipo === "SAIDA_CLIENTE";
  const devolucao = tipo === "DEVOLUCAO_CLIENTE";
  // Todos os tipos sugerem o kit do item (Com kit); o usuário desmarca o que não vai junto.
  const linhasRpc = () => itensParaRpc(itens, associados);

  // Disponível no local escolhido, por item + chip + reserva (livre ou dedicado), como na view saldo.
  const confere = SAIDAS.includes(tipo) && localId !== "";
  const usaChip = (id: number | "") => !!produtos.find((p) => p.id === id)?.usa_chip;
  const chave = (pid: number | "", chip: string | undefined, res: number | "" | null | undefined) => `${pid}|${usaChip(pid) ? chip || "novo" : "novo"}|${res || ""}`;
  // No ajuste o item sai da reserva escolhida; nas demais saídas, do estoque livre (ou do reservado informado).
  const reservaDe = (l: { reservado_unidade_id?: number | "" | null; reservar_para_unidade_id?: number | "" | null }) =>
    tipo === "AJUSTE" ? l.reservar_para_unidade_id || l.reservado_unidade_id : l.reservado_unidade_id;
  const disponivel = new Map<string, number>();
  for (const s of saldo) if (s.local_id === localId) {
    const k = `${s.produto_id}|${s.condicao}|${s.reservado_unidade_id ?? ""}`;
    disponivel.set(k, (disponivel.get(k) ?? 0) + s.quantidade);
  }
  // Quanto sai de cada item/chip/reserva, somando linhas repetidas e os chicotes gerados.
  const retirada = new Map<string, { qtd: number; produto_id: number; chip?: string; res: number | null }>();
  if (confere) for (const l of linhasRpc()) {
    if (l.produto_id === "" || (usaChip(l.produto_id) && !l.condicao)) continue;
    const res = reservaDe(l) || null;
    const k = chave(l.produto_id, l.condicao, res);
    const r = retirada.get(k) ?? { qtd: 0, produto_id: l.produto_id, chip: l.condicao, res };
    r.qtd += tipo === "AJUSTE" ? -l.quantidade : l.quantidade;
    retirada.set(k, r);
  }
  const nomeLocal = locais.find((l) => l.id === localId)?.nome ?? "";
  const faltas = [...retirada.entries()].filter(([k, r]) => r.qtd > 0 && r.qtd > (disponivel.get(k) ?? 0)).map(([k, r]) => {
    const p = produtos.find((x) => x.id === r.produto_id);
    const u = unidades.find((x) => x.id === r.res);
    return `Só há ${disponivel.get(k) ?? 0} ${nomeItem(p?.nome, p?.usa_chip, r.chip || "novo")}${u ? ` dedicado(s) a ${nomeUnidade(u)}` : " livre(s)"} em ${nomeLocal} (você está tirando ${r.qtd}).`;
  });
  // Linha do editor: mostra o disponível quando o item (e o chip, se for módulo) já foi escolhido.
  const dispLinha = (it: ItemForm) => {
    if (!confere || it.produto_id === "" || (usaChip(it.produto_id) && !it.chip) || (tipo === "AJUSTE" && it.sentido !== "menos")) return null;
    const k = chave(it.produto_id, it.chip, reservaDe(it));
    const d = disponivel.get(k) ?? 0;
    return { disponivel: d, passou: (retirada.get(k)?.qtd ?? 0) > d };
  };

  // Card verde quando o item está completo; amarelo quando a saída passa do saldo.
  const itemValido = (it: ItemForm) => it.produto_id !== "" && it.quantidade > 0 && (!usaChip(it.produto_id) || !!it.chip) && !kitPendente([it], associados);
  const semSaldo = (it: ItemForm) => (tipo === "AJUSTE" && dispLinha(it)?.passou ? "Sem saldo suficiente neste estoque" : null);
  // Saldo livre do estoque escolhido para o card (item e kit). No ajuste vale o "Disponível" por reserva (dispLinha).
  const saldoCard = confere && tipo !== "AJUSTE" ? (pid: number, cond: string) => disponivel.get(`${pid}|${cond}|`) ?? 0 : undefined;

  // Volta o formulário ao estado inicial (tipo padrão, hoje, sem itens, campos limpos).
  function limpar() {
    setTipo(tipos[0]); setLocalId(localInicial); setData(hojeSP()); setUnidadeId(""); setClienteAvulso(""); setTecnicoNome(""); setNf("");
    setFinalidade(""); setChamado(""); setModo(""); setRastreio(""); setTecnicoId(""); setObs(""); setItens([itemVazio()]); setMsg(null);
  }

  // Cancelar: volta tudo ao estado inicial, sem gravar.
  function cancelar() {
    if (itens.some((it) => it.produto_id !== "") && !confirm("Descartar os itens preenchidos?")) return;
    limpar();
  }

  async function enviar(e: React.FormEvent) {
    e.preventDefault();
    if (enviando) return;
    if (faltas.length > 0) return setMsg({ ok: false, texto: faltas.join(" ") });
    setEnviando(true);
    setMsg(null);
    const { data: novoId, error } = await rpcSeguro<number>("registrar_movimentacao", {
      p: {
        tipo, data, local_id: localId,
        ...(unidadeId === CLIENTE_NOVO ? { unidade_id: null, cliente_avulso: clienteAvulso.trim() } : { unidade_id: unidadeId || null }),
        numero_nf: nf, finalidade, chamado_url: chamado, observacao: obs, itens: linhasRpc(),
        modo_envio: modo, codigo_rastreio: rastreio,
        ...(tecnicoId === TECNICO_NAO_CADASTRADO && tipo !== "ENVIO_TECNICO"
          ? { tecnico_id: null, tecnico_nao_cadastrado: true, tecnico_nome: tecnicoNome.trim() || null }
          : { tecnico_id: tecnicoId || null }),
      },
    });
    setEnviando(false);
    if (error) return setMsg({ ok: false, texto: error.message });
    limpar();
    mostrarSucesso(novoId ? `Movimentação registrada (#${novoId})` : "Movimentação registrada");
    router.refresh();
  }

  return (
    <form onSubmit={enviar} className="card space-y-4">
      <div className={`grid gap-3 ${locais.length > 1 ? "sm:grid-cols-3" : "sm:grid-cols-2"}`}>
        <label className="text-sm">Tipo
          <select className="campo mt-1" value={tipo} onChange={(e) => {
            const t = e.target.value;
            setTipo(t);
            // "Dedicado para" só existe no ajuste: não leva a escolha para outro tipo.
            if (t !== "AJUSTE") setItens(itens.map((it) => ({ ...it, reservar_para_unidade_id: undefined })));
            if (tecnicoId === TECNICO_NAO_CADASTRADO) { setTecnicoId(""); setTecnicoNome(""); }
          }}>
            {tipos.map((t) => <option key={t} value={t}>{TIPOS[t]}</option>)}
          </select>
        </label>
        {/* Só os estoques que o usuário movimenta; se for um só, o seletor some e ele já vem escolhido. */}
        {locais.length > 1 && (
          <label className="text-sm">Local
            <select className="campo mt-1" value={localId} onChange={(e) => setLocalId(e.target.value ? Number(e.target.value) : "")} required>
              <option value="">Selecione</option>
              {locais.map((l) => <option key={l.id} value={l.id}>{l.nome}</option>)}
            </select>
          </label>
        )}
        <label className="text-sm">Data
          <input type="date" className="campo mt-1" value={data} max={hojeSP()} onChange={(e) => setData(e.target.value)} required />
        </label>
      </div>

      {cliente && (
        <div className="grid gap-3 sm:grid-cols-3">
          <div className="text-sm sm:col-span-2">Cliente / unidade
            <div className="mt-1"><Busca required value={unidadeId} onChange={(v) => { setUnidadeId(v); if (v !== CLIENTE_NOVO) setClienteAvulso(""); }} placeholder="Digite para buscar o cliente"
              opcoes={[OPCAO_CLIENTE_NOVO, ...unidades.map((u) => ({ value: u.id, label: nomeUnidade(u) }))]} /></div>
            {unidadeId === CLIENTE_NOVO && (
              <label className="mt-2 block text-sm">Nome do cliente (obrigatório; não cria cadastro)
                <input className="campo mt-1" value={clienteAvulso} onChange={(e) => setClienteAvulso(e.target.value)} required />
              </label>
            )}
          </div>
          {tipo === "SAIDA_CLIENTE" && (
            <label className="text-sm">Finalidade
              <select className="campo mt-1" value={finalidade} onChange={(e) => setFinalidade(e.target.value)}>
                <option value="">-</option>
                <option value="mobilizacao">Mobilização</option>
                <option value="manutencao">Manutenção</option>
              </select>
            </label>
          )}
          {((saida && !ehTecnico) || devolucao) && (
            <>
              <label className="text-sm">{devolucao ? "Modo de recebimento" : "Modo de envio"}
                <select className="campo mt-1" value={modo} onChange={(e) => { setModo(e.target.value); setTecnicoId(""); }} required>
                  <option value="">Selecione</option>
                  {Object.entries(MODOS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
              </label>
              {modo === "tecnico" && (
                <label className="text-sm sm:col-span-2">{devolucao ? "Técnico que entregou" : "Técnico que leva o material"}
                  <select className="campo mt-1" value={tecnicoId} onChange={(e) => { setTecnicoId(e.target.value ? Number(e.target.value) : ""); setTecnicoNome(""); }} required>
                    <option value="">Selecione</option>
                    {tecnicos.map((t) => <option key={t.id} value={t.id}>{t.nome} ({VINCULOS[t.vinculo]})</option>)}
                    <option value={TECNICO_NAO_CADASTRADO}>Técnico não cadastrado</option>
                  </select>
                </label>
              )}
              {modo === "tecnico" && tecnicoId === TECNICO_NAO_CADASTRADO && (
                <label className="text-sm">Nome (opcional)
                  <input className="campo mt-1" value={tecnicoNome} onChange={(e) => setTecnicoNome(e.target.value)} />
                </label>
              )}
              {MODOS_COM_RASTREIO.includes(modo) && (
                <label className="text-sm sm:col-span-2">Código de rastreio
                  <input className="campo mt-1" value={rastreio} onChange={(e) => setRastreio(e.target.value)} />
                </label>
              )}
            </>
          )}
          {saida && ehTecnico && <p className="text-sm text-slate-600 sm:col-span-3">Envio por técnico: você é registrado como o técnico que levou o material.</p>}
          <label className="text-sm sm:col-span-3">Link do chamado no Jira (opcional)
            <input className="campo mt-1" value={chamado} onChange={(e) => setChamado(e.target.value)} placeholder="https://.../browse/HW-5698" />
          </label>
        </div>
      )}


      {tipo === "ENVIO_TECNICO" && (
        <div className="grid gap-3 sm:grid-cols-3">
          <label className="text-sm">Técnico que recebe
            <select className="campo mt-1" value={tecnicoId} onChange={(e) => setTecnicoId(e.target.value ? Number(e.target.value) : "")} required>
              <option value="">Selecione</option>
              {tecnicos.map((t) => <option key={t.id} value={t.id}>{t.nome} ({VINCULOS[t.vinculo]})</option>)}
            </select>
          </label>
          <label className="text-sm">Modo de envio
            <select className="campo mt-1" value={modo} onChange={(e) => setModo(e.target.value)} required>
              <option value="">Selecione</option>
              {Object.entries(MODOS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label className="text-sm">Link do chamado no Jira (opcional)
            <input className="campo mt-1" value={chamado} onChange={(e) => setChamado(e.target.value)} placeholder="https://.../browse/HW-5698" />
          </label>
        </div>
      )}

      {tipo === "ENTRADA_COMPRA" && (
        <div className="grid gap-3 sm:grid-cols-2">
          <label className="text-sm">NF de entrada
            <input className="campo mt-1" value={nf} onChange={(e) => setNf(e.target.value)} />
          </label>
        </div>
      )}

      <ItensEditor key={tipo} itens={itens} onChange={setItens} produtos={produtos} associados={associados}
        chicote="sim" chip="sim" disponivel={tipo === "AJUSTE" ? dispLinha : undefined} saldo={saldoCard} cards valido={itemValido} aviso={semSaldo}
        unidades={unidades} reserva={tipo === "AJUSTE" ? "reservar" : "nenhuma"} permiteNegativo={tipo === "AJUSTE"} />

      <label className="block text-sm">{tipo === "AJUSTE" ? "Justificativa (obrigatória; escolha Aumentar ou Reduzir em cada item)" : tipo === "DESCARTE" ? "Justificativa (obrigatória)" : "Observação"}
        <textarea className="campo mt-1" rows={2} value={obs} onChange={(e) => setObs(e.target.value)} required={tipo === "AJUSTE" || tipo === "DESCARTE"} />
      </label>

      {msg && <MsgErro texto={msg.texto} fechar={() => setMsg(null)} />}
      {sucesso && <p role="status" className={`text-sm text-green-700 ${classeSucesso}`}>{sucesso}</p>}
      <div className="flex gap-2">
        <button className="btn" disabled={enviando}>{enviando ? "Salvando..." : "Registrar"}</button>
        <button type="button" className="btn-sec" onClick={cancelar} disabled={enviando}>Cancelar</button>
      </div>
    </form>
  );
}
