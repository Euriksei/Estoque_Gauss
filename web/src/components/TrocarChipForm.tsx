"use client";
import { useState } from "react";
import { useSucesso } from "@/lib/useSucesso";
import { MsgErro } from "@/components/MsgErro";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { Busca } from "@/components/Busca";
import { CHIPS, REDES, hojeSP, type Local, type Produto } from "@/lib/types";

// Bloco recolhido: um card grande com ícone e frase; abre o formulário só quando a pessoa clica.
export function BlocoRecolhido({ icone, titulo, frase, children }: { icone: string; titulo: string; frase: string; children: React.ReactNode }) {
  const [aberto, setAberto] = useState(false);
  if (aberto) return (
    <div className="space-y-2 lg:col-span-2">
      <div className="flex items-center justify-between gap-2">
        <h2 className="font-medium">{titulo}</h2>
        <button type="button" className="btn-sec" onClick={() => setAberto(false)}>Fechar</button>
      </div>
      {children}
    </div>
  );
  return (
    <button type="button" onClick={() => setAberto(true)}
      className="card flex w-full items-center gap-4 text-left transition hover:border-marinho-700 hover:shadow-md">
      <span className="flex h-12 w-12 shrink-0 items-center justify-center rounded-full bg-marinho-700 text-2xl text-white" aria-hidden>{icone}</span>
      <span><strong className="block text-marinho-900">{titulo}</strong><span className="text-sm text-slate-600">{frase}</span></span>
    </button>
  );
}

// Pílula do chip, com a cor da operadora.
const COR_CHIP: Record<string, string> = { vivo: "bg-purple-600 text-white", claro: "bg-red-600 text-white", arqia: "bg-teal-600 text-white", novo: "bg-slate-200 text-slate-700" };
export function PilulaChip({ chip }: { chip: string }) {
  return <span className={`inline-block rounded-full px-2.5 py-0.5 text-xs font-semibold ${COR_CHIP[chip] ?? "bg-slate-200 text-slate-700"}`}>{chip === "novo" ? "S/ Chip" : CHIPS[chip] ?? chip}</span>;
}

// Instala, troca ou retira o chip de módulos que estão no estoque. Mexe nos chips avulsos junto.
export function TrocarChipForm({ locais, modulos }: { locais: Local[]; modulos: Produto[] }) {
  const router = useRouter();
  const [local, setLocal] = useState<number | "">(locais.length === 1 ? locais[0].id : "");
  const [produto, setProduto] = useState<number | "">("");
  const [qtd, setQtd] = useState(1);
  const [de, setDe] = useState("novo");
  const [para, setPara] = useState("claro");
  const [retirado, setRetirado] = useState("estoque");
  const [obs, setObs] = useState("");
  const [msg, setMsg] = useState("");
  const [ocupado, setOcupado] = useState(false);
  const [sucesso, mostrarSucesso, classeSucesso] = useSucesso();

  async function enviar(e: React.FormEvent) {
    e.preventDefault();
    setOcupado(true); setMsg("");
    const { error } = await rpcSeguro("trocar_chip", {
      p: { local_id: local, produto_id: produto, quantidade: qtd, de, para, chip_retirado: mesmo ? "descartar" : retirado, observacao: obs },
    });
    setOcupado(false);
    if (error) return setMsg(error.message);
    // Volta ao estado inicial depois de gravar.
    setProduto(""); setQtd(1); setDe("novo"); setPara("claro"); setRetirado("estoque"); setObs("");
    mostrarSucesso("Troca de chip gravada.");
    router.refresh();
  }

  const rede = modulos.find((m) => m.id === produto)?.chip_rede;
  const retira = de !== "novo";
  const mesmo = de === para && de !== "novo"; // trocar por outro chip da mesma operadora: o antigo é descartado
  return (
    <form onSubmit={enviar} className="card grid gap-3 sm:grid-cols-2">
      {locais.length > 1 && (
        <label className="text-sm">Estoque
          <select className="campo mt-1" required value={local} onChange={(e) => setLocal(Number(e.target.value))}>
            <option value="">Selecione</option>
            {locais.map((l) => <option key={l.id} value={l.id}>{l.nome}</option>)}
          </select>
        </label>
      )}
      <div className="text-sm">Equipamento
        <Busca required value={produto} onChange={setProduto} placeholder="Digite para buscar o equipamento" opcoes={modulos.map((m) => ({ value: m.id, label: m.nome }))} />
        {rede && <span className="text-xs text-slate-600">usa chip {REDES[rede]}</span>}
      </div>
      <label className="text-sm">Quantidade de equipamentos
        <input type="number" className="campo mt-1" min={1} step={1} inputMode="numeric" value={qtd || ""} required
          onKeyDown={(e) => { if (["-", "+", "e", "E", ".", ","].includes(e.key)) e.preventDefault(); }}
          onChange={(e) => { const n = Math.floor(Number(e.target.value)); setQtd(n > 0 ? n : 0); }} />
      </label>
      <label className="text-sm">Chip que ele tem hoje
        <select className="campo mt-1" value={de} onChange={(e) => setDe(e.target.value)}>
          {Object.entries(CHIPS).map(([v, n]) => <option key={v} value={v}>{n}</option>)}
        </select>
      </label>
      <label className="text-sm">Chip que ele vai ficar
        <select className="campo mt-1" value={para} onChange={(e) => setPara(e.target.value)}>
          {Object.entries(CHIPS).map(([v, n]) => <option key={v} value={v}>{n === "Sem chip" ? "Sem chip (só retirar)" : n}</option>)}
        </select>
      </label>
      {retira && (
        <label className="text-sm sm:col-span-2">O que fazer com o chip retirado
          <select className="campo mt-1" value={mesmo ? "descartar" : retirado} disabled={mesmo} onChange={(e) => setRetirado(e.target.value)}>
            <option value="estoque">Voltar para o estoque de chips avulsos</option>
            <option value="descartar">Descartar (chip ruim, módulo não comunicou)</option>
          </select>
        </label>
      )}
      <label className="text-sm sm:col-span-2">Observação{(retirado === "descartar" || mesmo) && retira ? " (obrigatória ao descartar)" : ""}
        <textarea className="campo mt-1" rows={2} value={obs} onChange={(e) => setObs(e.target.value)} required={(retirado === "descartar" || mesmo) && retira} />
      </label>
      <p className="text-xs text-slate-500 sm:col-span-2">
        Instalar um chip baixa 1 chip avulso da operadora escolhida por equipamento, do tipo que ele usa (módulos: M2M; MDVR e DashCAM: Voz e Dados). Trocar de operadora devolve o chip antigo ao estoque avulso (ou descarta, se você escolher). Para trocar um chip ruim por outro da mesma operadora, deixe o mesmo chip nos dois campos: o antigo é descartado e sai outro do avulso.
      </p>
      <div className="flex items-center gap-3 sm:col-span-2">
        <button className="btn" disabled={ocupado}>{ocupado ? "Salvando..." : "Registrar troca de chip"}</button>
        {msg && <MsgErro texto={msg} fechar={() => setMsg("")} />}{sucesso && <p role="status" className={`text-sm text-green-700 ${classeSucesso}`}>{sucesso}</p>}
      </div>
    </form>
  );
}

// Troca os chips entre dois equipamentos no mesmo estoque (mesmo tipo de chip, só estoque livre).
// Com B sem chip, o chip de A passa para B (mover chip).
export function TrocarChipsEntreForm({ locais, equipamentos }: { locais: Local[]; equipamentos: Produto[] }) {
  const router = useRouter();
  const [local, setLocal] = useState<number | "">(locais.length === 1 ? locais[0].id : "");
  const [a, setA] = useState<number | "">("");
  const [chipA, setChipA] = useState("vivo");
  const [b, setB] = useState<number | "">("");
  const [chipB, setChipB] = useState("claro");
  const [qtd, setQtd] = useState(1);
  const [obs, setObs] = useState("");
  const [msg, setMsg] = useState("");
  const [ocupado, setOcupado] = useState(false);
  const [sucesso, mostrarSucesso, classeSucesso] = useSucesso();
  const redeA = equipamentos.find((m) => m.id === a)?.chip_rede;
  const nomeA = equipamentos.find((m) => m.id === a)?.nome ?? "A";
  const nomeB = equipamentos.find((m) => m.id === b)?.nome ?? "B";

  async function enviar(e: React.FormEvent) {
    e.preventDefault();
    setOcupado(true); setMsg("");
    const { error } = await rpcSeguro("trocar_chips_entre", {
      p: { local_id: local, produto_a_id: a, chip_a: chipA, produto_b_id: b, chip_b: chipB, quantidade: qtd, data: hojeSP(), observacao: obs },
    });
    setOcupado(false);
    if (error) return setMsg(error.message);
    setA(""); setChipA("vivo"); setB(""); setChipB("claro"); setQtd(1); setObs("");
    mostrarSucesso("Troca entre equipamentos gravada.");
    router.refresh();
  }

  return (
    <form onSubmit={enviar} className="card space-y-4">
      <div className="grid gap-3 sm:grid-cols-2">
        {locais.length > 1 && (
          <label className="text-sm">Estoque
            <select className="campo mt-1" required value={local} onChange={(e) => setLocal(Number(e.target.value))}>
              <option value="">Selecione</option>
              {locais.map((l) => <option key={l.id} value={l.id}>{l.nome}</option>)}
            </select>
          </label>
        )}
        <label className="text-sm">Quantidade de cada lado
          <input type="number" className="campo mt-1" min={1} step={1} inputMode="numeric" value={qtd || ""} required
            onKeyDown={(e) => { if (["-", "+", "e", "E", ".", ","].includes(e.key)) e.preventDefault(); }}
            onChange={(e) => { const n = Math.floor(Number(e.target.value)); setQtd(n > 0 ? n : 0); }} />
        </label>
      </div>
      <div className="flex flex-col items-stretch gap-2 md:flex-row md:items-center">
        <div className="flex-1 space-y-2 rounded-lg border border-slate-200 bg-slate-50 p-3 text-sm">
          <strong className="block text-marinho-900">Equipamento A</strong>
          <Busca required value={a} onChange={(v) => { setA(v); setB(""); }} placeholder="Digite para buscar" opcoes={equipamentos.map((m) => ({ value: m.id, label: m.nome }))} />
          {redeA && <span className="block text-xs text-slate-600">usa chip {REDES[redeA]}</span>}
          <label className="flex items-center gap-2 text-xs">Chip atual <PilulaChip chip={chipA} />
            <select className="campo w-auto" value={chipA} onChange={(e) => setChipA(e.target.value)} aria-label="Chip atual de A">
              {Object.entries(CHIPS).map(([v, n]) => <option key={v} value={v}>{n}</option>)}
            </select>
          </label>
        </div>
        <span className="self-center text-3xl text-marinho-700 rotate-90 md:rotate-0" aria-hidden>⇄</span>
        <div className="flex-1 space-y-2 rounded-lg border border-slate-200 bg-slate-50 p-3 text-sm">
          <strong className="block text-marinho-900">Equipamento B <span className="font-normal text-slate-500">(mesmo tipo de chip)</span></strong>
          <Busca required value={b} onChange={setB} placeholder="Digite para buscar" opcoes={equipamentos.filter((m) => !redeA || m.chip_rede === redeA).map((m) => ({ value: m.id, label: m.nome }))} />
          <label className="flex items-center gap-2 text-xs">Chip atual <PilulaChip chip={chipB} />
            <select className="campo w-auto" value={chipB} onChange={(e) => setChipB(e.target.value)} aria-label="Chip atual de B">
              {Object.entries(CHIPS).map(([v, n]) => <option key={v} value={v}>{n}</option>)}
            </select>
          </label>
        </div>
      </div>
      <div className="rounded-lg border border-emerald-200 bg-emerald-50 p-3 text-sm">
        <strong className="block text-emerald-800">Depois da troca</strong>
        <p className="mt-1 flex flex-wrap items-center gap-2">{qtd} {nomeA} fica com <PilulaChip chip={chipB} /></p>
        <p className="mt-1 flex flex-wrap items-center gap-2">{qtd} {nomeB} fica com <PilulaChip chip={chipA} /></p>
        <p className="mt-1 text-xs text-slate-600">Só usa o estoque livre.</p>
      </div>
      <label className="block text-sm">Observação
        <textarea className="campo mt-1" rows={2} value={obs} onChange={(e) => setObs(e.target.value)} />
      </label>
      <div className="flex items-center gap-3 sm:col-span-2">
        <button className="btn" disabled={ocupado}>{ocupado ? "Salvando..." : "Trocar chips"}</button>
        {msg && <MsgErro texto={msg} fechar={() => setMsg("")} />}{sucesso && <p role="status" className={`text-sm text-green-700 ${classeSucesso}`}>{sucesso}</p>}
      </div>
    </form>
  );
}
