"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { avisarEAtualizar } from "@/lib/etapa";
import { mesclarEnvio, useCep } from "@/lib/cep";
import { TECNICO_NAO_CADASTRADO, VINCULOS, type Tecnico } from "@/lib/types";

// Voltar etapa (voltar_etapa): confirmação na tela com motivo opcional. Fecha o modal e avisa na lista.
export function VoltarEtapa({ id, para }: { id: number; para: string }) {
  const router = useRouter();
  const [aberto, setAberto] = useState(false);
  const [motivo, setMotivo] = useState("");
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");
  async function voltar() {
    if (ocupado) return;
    setOcupado(true); setErro("");
    const { error } = await rpcSeguro("voltar_etapa", { p_solicitacao: id, p_motivo: motivo.trim() || null });
    setOcupado(false);
    if (error) return setErro(error.message);
    setAberto(false); setMotivo("");
    avisarEAtualizar(`Solicitação #${id} voltou para ${para}`, () => router.refresh());
  }
  if (!aberto) return <button type="button" className="btn-sec" onClick={() => setAberto(true)}>Voltar etapa</button>;
  return (
    <span className="animate-pop inline-flex w-full flex-wrap items-end gap-2 rounded-lg border border-slate-200 bg-white p-2 motion-reduce:animate-none sm:w-auto">
      <span className="text-sm text-slate-700">Voltar para <strong>{para}</strong>?</span>
      <input className="campo w-56 py-1" placeholder="Motivo (opcional)" value={motivo} onChange={(e) => setMotivo(e.target.value)} aria-label="Motivo" />
      <button type="button" className="btn" disabled={ocupado} onClick={voltar}>{ocupado ? "Salvando..." : "Confirmar"}</button>
      <button type="button" className="btn-sec" disabled={ocupado} onClick={() => { setAberto(false); setErro(""); }}>Cancelar</button>
      {erro && <span className="w-full text-xs text-marca-700">{erro}</span>}
    </span>
  );
}

// Confirmar retirada (confirmar_retirada, líder/admin): o técnico vem da solicitação, mas pode ser corrigido.
export function ConfirmarRetirada({ id, tecnicos, tecnicoId, tecnicoNome }: { id: number; tecnicos: Tecnico[]; tecnicoId: number | null; tecnicoNome: string | null }) {
  const router = useRouter();
  const [aberto, setAberto] = useState(false);
  const [tec, setTec] = useState<number | "">(tecnicoId ?? TECNICO_NAO_CADASTRADO);
  const [nome, setNome] = useState(tecnicoNome ?? "");
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");
  const semCadastro = tec === TECNICO_NAO_CADASTRADO;
  async function confirmar(e: React.FormEvent) {
    e.preventDefault();
    if (ocupado) return;
    if (tec === "") return setErro("Escolha o técnico.");
    setOcupado(true); setErro("");
    const { error } = await rpcSeguro("confirmar_retirada", {
      p_solicitacao: id, p_tecnico_id: semCadastro ? null : tec, p_tecnico_nome: semCadastro ? nome.trim() || null : null, p_tecnico_nao_cadastrado: semCadastro,
    });
    setOcupado(false);
    if (error) return setErro(error.message);
    setAberto(false);
    avisarEAtualizar(`Solicitação #${id} foi para Concluídas (retirada confirmada)`, () => router.refresh());
  }
  if (!aberto) return <button type="button" className="btn" onClick={() => setAberto(true)}>Confirmar retirada</button>;
  return (
    <form onSubmit={confirmar} className="animate-pop flex w-full flex-wrap items-end gap-2 rounded-lg border border-slate-200 bg-white p-3 text-sm motion-reduce:animate-none">
      <label>Técnico que retirou
        <select className="campo mt-1 w-auto" value={tec} onChange={(e) => setTec(e.target.value ? Number(e.target.value) : "")}>
          <option value="">Selecione</option>
          {tecnicos.map((t) => <option key={t.id} value={t.id}>{t.nome} ({VINCULOS[t.vinculo]})</option>)}
          <option value={TECNICO_NAO_CADASTRADO}>Técnico não cadastrado</option>
        </select>
      </label>
      {semCadastro && <label>Nome (opcional)<input className="campo mt-1 w-48" value={nome} onChange={(e) => setNome(e.target.value)} /></label>}
      <button className="btn" disabled={ocupado}>{ocupado ? "Salvando..." : "Confirmar retirada"}</button>
      <button type="button" className="btn-sec" disabled={ocupado} onClick={() => { setAberto(false); setErro(""); }}>Voltar</button>
      {erro && <span className="w-full text-xs text-marca-700">{erro}</span>}
    </form>
  );
}

// Encerrar parcialmente (concluir_separacao_parcial): segue só com os itens marcados; o restante fica pendente.
// Habilitado com pelo menos 1 marcado e nem todos. Confirmação na tela com motivo opcional.
export function EncerrarParcial({ id, marcados, restante, para }: { id: number; marcados: number; restante: number; para: string }) {
  const router = useRouter();
  const [aberto, setAberto] = useState(false);
  const [motivo, setMotivo] = useState("");
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");
  const dica = marcados === 0 ? "Marque os itens que vão agora" : restante === 0 ? "Tudo marcado: use Separação concluída" : "";
  async function encerrar() {
    if (ocupado) return;
    setOcupado(true); setErro("");
    const { error } = await rpcSeguro("concluir_separacao_parcial", { p_solicitacao: id, p_motivo: motivo.trim() || null });
    setOcupado(false);
    if (error) return setErro(error.message);
    setAberto(false); setMotivo("");
    avisarEAtualizar(`Solicitação #${id} foi para ${para} (parcial: ${marcados} ${marcados === 1 ? "item" : "itens"})`, () => router.refresh());
  }
  const it = (n: number) => `${n} ${n === 1 ? "item" : "itens"}`;
  if (!aberto) return (
    <span className="inline-flex items-center gap-2">
      {dica && <span className="text-xs text-slate-500">{dica}</span>}
      <button type="button" className="btn-sec" disabled={!!dica} title={dica || undefined} onClick={() => setAberto(true)}>Encerrar parcialmente</button>
    </span>
  );
  return (
    <span className="animate-pop inline-flex w-full flex-wrap items-end gap-2 rounded-lg border border-orange-200 bg-orange-50 p-2 motion-reduce:animate-none">
      <span className="w-full text-sm text-slate-800">Seguir só com os {it(marcados)} marcados? O restante ({it(restante)}) fica pendente para um próximo envio.</span>
      <input className="campo w-64 py-1" placeholder="Motivo (opcional)" value={motivo} onChange={(e) => setMotivo(e.target.value)} aria-label="Motivo" />
      <button type="button" className="btn" disabled={ocupado} onClick={encerrar}>{ocupado ? "Salvando..." : "Encerrar parcialmente"}</button>
      <button type="button" className="btn-sec" disabled={ocupado} onClick={() => { setAberto(false); setErro(""); }}>Cancelar</button>
      {erro && <span className="w-full text-xs text-marca-700">{erro}</span>}
    </span>
  );
}

// Definir destino (definir_destino) de uma Separação em Separados: agendamento, ServiceDesk, líder ou admin.
// Retirada: técnico (cadastrado ou não) e dia; Envio: endereço com CEP automático e CPF/CNPJ (prazo opcional).
const VAZIO_END = { envio_remetente: "", envio_cep: "", envio_rua: "", envio_numero: "", envio_complemento: "", envio_bairro: "", envio_cidade: "", envio_uf: "", destinatario_documento: "" };
export function DefinirDestino({ id, tecnicos }: { id: number; tecnicos: Tecnico[] }) {
  const router = useRouter();
  const [aberto, setAberto] = useState(false);
  const [destino, setDestino] = useState<"" | "retirada" | "envio">("");
  const [tec, setTec] = useState<number | "">("");
  const [nome, setNome] = useState("");
  const [prazo, setPrazo] = useState("");
  const [indef, setIndef] = useState(false); // "Prazo não definido" (p_prazo_indefinido)
  const [end, setEnd] = useState<Record<string, string>>(VAZIO_END);
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");
  const cep = useCep((novo, anterior) => setEnd((v) => mesclarEnvio(v, novo, anterior)));
  const semCadastro = tec === TECNICO_NAO_CADASTRADO;

  async function salvar(e: React.FormEvent) {
    e.preventDefault();
    if (ocupado) return;
    if (!destino) return setErro("Escolha Retirada ou Envio.");
    if (destino === "retirada" && tec === "") return setErro("Informe o técnico que vai retirar (ou marque Técnico não cadastrado).");
    if (destino === "retirada" && !prazo && !indef) return setErro("Informe o prazo da retirada (ou marque Prazo não definido).");
    const falta = (["envio_remetente", "envio_cep", "envio_rua", "envio_numero", "envio_cidade", "envio_uf"] as const).filter((k) => !end[k].trim());
    if (destino === "envio" && falta.length) return setErro("Preencha o endereço de envio: remetente, CEP, rua, número, cidade e UF.");
    setOcupado(true); setErro("");
    const endereco = Object.fromEntries(Object.entries(end).map(([k, v]) => [k, v.trim() || null]));
    const pz = indef ? { p_prazo: null, p_prazo_indefinido: true } : { p_prazo: prazo || null };
    const { error } = await rpcSeguro("definir_destino", destino === "retirada"
      ? { p_solicitacao: id, p_destino: "retirada", p_tecnico_id: semCadastro ? null : tec, p_tecnico_nome: semCadastro ? nome.trim() || null : null, p_tecnico_nao_cadastrado: semCadastro, ...pz }
      : { p_solicitacao: id, p_destino: "envio", ...pz, p_endereco: endereco });
    setOcupado(false);
    if (error) return setErro(error.message);
    setAberto(false);
    avisarEAtualizar(`Solicitação #${id} foi para ${destino === "retirada" ? "Aguardando retirada" : "Aguardando NF"}`, () => router.refresh());
  }

  if (!aberto) return <button type="button" className="btn" onClick={() => setAberto(true)}>Definir destino</button>;
  const botao = (v: "retirada" | "envio", rotulo: string, dica: string) => (
    <button type="button" aria-pressed={destino === v} onClick={() => { setDestino(v); setErro(""); }}
      className={`flex-1 rounded-lg border-2 px-4 py-3 text-left transition-colors duration-150 motion-reduce:transition-none ${destino === v ? "border-marinho-700 bg-slate-50" : "border-slate-200 bg-white hover:border-slate-300"}`}>
      <span className="block text-base font-semibold text-marinho-900">{rotulo}</span>
      <span className="block text-xs text-slate-600">{dica}</span>
    </button>
  );
  const caixaIndef = (
    <label className="flex items-center gap-2 pb-2"><input type="checkbox" checked={indef} onChange={(e) => { setIndef(e.target.checked); if (e.target.checked) setPrazo(""); }} /> Prazo não definido</label>
  );
  const campos: [string, string, string][] = [["envio_cep", "CEP", ""], ["envio_remetente", "Remetente (quem recebe)", "sm:col-span-2"], ["envio_uf", "UF", ""],
    ["envio_rua", "Rua", "sm:col-span-2"], ["envio_numero", "Número", ""], ["envio_complemento", "Complemento (opcional)", ""],
    ["envio_bairro", "Bairro (opcional)", "sm:col-span-2"], ["envio_cidade", "Cidade", "sm:col-span-2"], ["destinatario_documento", "CPF/CNPJ do destinatário (opcional)", "sm:col-span-2"]];
  return (
    <form onSubmit={salvar} noValidate className="animate-pop w-full space-y-3 rounded-lg border border-slate-200 bg-white p-4 text-left text-sm motion-reduce:animate-none">
      <div className="flex items-center justify-between">
        <strong className="text-marinho-900">Definir destino</strong>
        <button type="button" className="text-slate-500 hover:text-slate-800" aria-label="Fechar" onClick={() => setAberto(false)}>✕</button>
      </div>
      <div className="flex flex-col gap-2 sm:flex-row">
        {botao("retirada", "Retirada", "Um técnico busca o material na base")}
        {botao("envio", "Envio", "O material vai para o cliente")}
      </div>
      {destino === "retirada" && (
        <div className="flex flex-wrap items-end gap-3">
          <label>Técnico que vai retirar
            <select className="campo mt-1 w-auto" value={tec} onChange={(e) => setTec(e.target.value ? Number(e.target.value) : "")}>
              <option value="">Selecione</option>
              {tecnicos.map((t) => <option key={t.id} value={t.id}>{t.nome} ({VINCULOS[t.vinculo]})</option>)}
              <option value={TECNICO_NAO_CADASTRADO}>Técnico não cadastrado</option>
            </select>
          </label>
          {semCadastro && <label>Nome (opcional)<input className="campo mt-1 w-48" value={nome} onChange={(e) => setNome(e.target.value)} /></label>}
          <label>Prazo da retirada<input type="date" className="campo mt-1 w-auto disabled:bg-slate-100 disabled:text-slate-400" value={prazo} disabled={indef} onChange={(e) => setPrazo(e.target.value)} /></label>
          {caixaIndef}
        </div>
      )}
      {destino === "envio" && (
        <div className="grid gap-2 sm:grid-cols-4">
          {campos.map(([k, n, c]) => (
            <label key={k} className={`text-xs ${c}`}>{n}
              {k === "envio_cep" && !!cep.dica && <span className={`ml-2 text-xs ${cep.buscando ? "text-slate-500" : "text-amber-700"}`} aria-live="polite">{cep.dica}</span>}
              <input className="campo" value={end[k] ?? ""} maxLength={k === "envio_uf" ? 2 : undefined}
                ref={k === "envio_numero" ? cep.numeroRef : undefined} inputMode={k === "envio_cep" || k === "destinatario_documento" ? "numeric" : undefined} placeholder={k === "envio_cep" ? "00000-000" : undefined}
                onBlur={k === "envio_cep" ? () => void cep.consultar(end.envio_cep) : undefined}
                onChange={(e) => setEnd({ ...end, [k]: k === "envio_uf" ? e.target.value.toUpperCase() : k === "envio_cep" ? cep.mudou(e.target.value) : e.target.value })} />
            </label>
          ))}
          <label className="text-xs sm:col-span-2">Prazo do envio (opcional)<input type="date" className="campo disabled:bg-slate-100 disabled:text-slate-400" value={prazo} disabled={indef} onChange={(e) => setPrazo(e.target.value)} /></label>
          <div className="flex items-end sm:col-span-2">{caixaIndef}</div>
        </div>
      )}
      {erro && <p className="text-marca-700">{erro}</p>}
      <div className="flex justify-end gap-2">
        <button type="button" className="btn-sec" disabled={ocupado} onClick={() => setAberto(false)}>Voltar</button>
        <button className="btn" disabled={ocupado || !destino}>{ocupado ? "Salvando..." : "Salvar destino"}</button>
      </div>
    </form>
  );
}
