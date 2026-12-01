"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { avisarEAtualizar } from "@/lib/etapa";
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
