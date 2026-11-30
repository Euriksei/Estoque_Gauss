"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { CHIPS, MODOS, MODOS_COM_RASTREIO, VINCULOS, hojeSP, type Tecnico } from "@/lib/types";

// Atender um pedido (atender_solicitacao). O que se pede depende do tipo:
//  - "transferencia": preparar e enviar (data, meio, rastreio, prazo de chegada) -> transferência em trânsito;
//  - "cliente": enviar ao cliente (data, meio, técnico, rastreio) -> saída para cliente na hora;
//  - "chegada": retirar dedicado chegou (data) -> devolução de cliente já dedicada.
// Módulos do pedido sem chip definido pedem o chip (chave = solicitacao_item.id).
// Envio de dispositivo: encerra com o código de rastreio (obrigatório) e, se o endereço ficou "a definir", pede o endereço.
export function AtenderSolicitacao({ id, tipo, modulos, tecnicos = [], envioDispositivo, enderecoIndefinido, bloqueado }: {
  id: number; tipo: "transferencia" | "cliente" | "chegada" | "retirada"; modulos: { id: number; nome: string }[]; tecnicos?: Tecnico[];
  envioDispositivo?: boolean; enderecoIndefinido?: boolean;
  bloqueado?: string; // botão desabilitado com dica (ex.: checklist incompleto)
}) {
  const router = useRouter();
  const [aberto, setAberto] = useState(false);
  const [data, setData] = useState(hojeSP);
  const [modo, setModo] = useState(envioDispositivo ? "correios" : "");
  const [end, setEnd] = useState<Record<string, string>>({});
  const [tecnicoId, setTecnicoId] = useState<number | "">("");
  const [rastreio, setRastreio] = useState("");
  const [prazo, setPrazo] = useState("");
  const [obs, setObs] = useState("");
  const [chips, setChips] = useState<Record<string, string>>({});
  const [erro, setErro] = useState("");
  const [ocupado, setOcupado] = useState(false);
  const rotulo = tipo === "transferencia" ? "Preparar e enviar" : tipo === "cliente" ? (envioDispositivo ? "Enviar e encerrar" : "Enviar ao cliente") : tipo === "retirada" ? "Registrar retirada" : "Registrar chegada";
  const semEnvio = tipo === "chegada" || tipo === "retirada"; // só data e observação

  async function enviar(e: React.FormEvent) {
    e.preventDefault();
    if (ocupado) return;
    setOcupado(true); setErro("");
    const p = semEnvio
      ? { data, observacao: obs, chips }
      : envioDispositivo
      ? { data, modo_envio: "correios", codigo_rastreio: rastreio.trim(), observacao: obs, chips, ...(enderecoIndefinido ? end : {}) }
      : { data, modo_envio: modo, codigo_rastreio: rastreio, observacao: obs, chips,
          ...(tipo === "transferencia" ? { prazo_chegada: prazo } : { tecnico_id: modo === "tecnico" ? tecnicoId || null : null }) };
    const { error } = await rpcSeguro("atender_solicitacao", { p_id: id, p });
    setOcupado(false);
    if (error) return setErro(error.message);
    setAberto(false);
    router.refresh();
  }

  if (!aberto) return <span className="inline-flex items-center gap-2">{bloqueado && <span className="text-xs text-slate-500">{bloqueado}</span>}<button type="button" className="btn" disabled={!!bloqueado} title={bloqueado} onClick={() => setAberto(true)}>{rotulo}</button></span>;
  return (
    <form onSubmit={enviar} className="grid gap-2 rounded border border-slate-200 p-3 sm:grid-cols-4">
      <label className="text-xs">{tipo === "chegada" ? "Data da chegada" : tipo === "retirada" ? "Data da retirada" : "Data de envio"}
        <input type="date" className="campo" value={data} max={hojeSP()} onChange={(e) => setData(e.target.value)} required />
      </label>
      {!semEnvio && !envioDispositivo && (
        <label className="text-xs">Meio de envio
          <select className="campo" value={modo} onChange={(e) => { setModo(e.target.value); setTecnicoId(""); }} required>
            <option value="">Selecione</option>
            {Object.entries(MODOS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
      )}
      {tipo === "cliente" && modo === "tecnico" && (
        <label className="text-xs sm:col-span-2">Técnico que leva o material
          <select className="campo" value={tecnicoId} onChange={(e) => setTecnicoId(e.target.value ? Number(e.target.value) : "")} required>
            <option value="">Selecione</option>
            {tecnicos.map((t) => <option key={t.id} value={t.id}>{t.nome} ({VINCULOS[t.vinculo]})</option>)}
          </select>
        </label>
      )}
      {!semEnvio && (envioDispositivo || MODOS_COM_RASTREIO.includes(modo)) && (
        <label className="text-xs">Código de rastreio{envioDispositivo && " (obrigatório)"}
          <input className="campo" value={rastreio} onChange={(e) => setRastreio(e.target.value)} required={envioDispositivo} />
        </label>
      )}
      {envioDispositivo && enderecoIndefinido && (
        <fieldset className="grid gap-2 rounded border border-amber-300 bg-amber-50 p-2 sm:col-span-4 sm:grid-cols-4">
          <legend className="px-1 text-xs font-medium text-amber-800">Endereço de entrega (obrigatório para encerrar o envio)</legend>
          {([["envio_remetente", "Remetente", true, "sm:col-span-2"], ["envio_cep", "CEP", true, ""], ["envio_uf", "UF", true, ""],
            ["envio_rua", "Rua", true, "sm:col-span-2"], ["envio_numero", "Número", true, ""], ["envio_complemento", "Complemento", false, ""],
            ["envio_bairro", "Bairro", false, "sm:col-span-2"], ["envio_cidade", "Cidade", true, "sm:col-span-2"]] as const).map(([k, n, ob, c]) => (
            <label key={k} className={`text-xs ${c}`}>{n}{!ob && " (opcional)"}
              <input className="campo" required={ob} maxLength={k === "envio_uf" ? 2 : undefined} value={end[k] ?? ""}
                onChange={(e) => setEnd({ ...end, [k]: k === "envio_uf" ? e.target.value.toUpperCase() : e.target.value })} />
            </label>
          ))}
        </fieldset>
      )}
      {tipo === "transferencia" && (
        <label className="text-xs">Prazo de chegada
          <input type="date" className="campo" value={prazo} onChange={(e) => setPrazo(e.target.value)} />
        </label>
      )}
      {modulos.map((m) => (
        <label key={m.id} className="text-xs sm:col-span-2">Chip de {m.nome}
          <select className="campo" value={chips[m.id] ?? ""} onChange={(e) => setChips({ ...chips, [m.id]: e.target.value })} required>
            <option value="">Escolha o chip</option>
            {Object.entries(CHIPS).map(([v, n]) => <option key={v} value={v}>{n}</option>)}
          </select>
        </label>
      ))}
      <label className="text-xs sm:col-span-4">Observação
        <input className="campo" value={obs} onChange={(e) => setObs(e.target.value)} />
      </label>
      <div className="flex flex-wrap items-center gap-2 sm:col-span-4">
        <button className="btn" disabled={ocupado}>{ocupado ? "Salvando..." : rotulo}</button>
        <button type="button" className="btn-sec" onClick={() => setAberto(false)}>Fechar</button>
        {erro && <span className="text-xs text-marca-700">{erro}</span>}
      </div>
    </form>
  );
}
