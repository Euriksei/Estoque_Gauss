"use client";
import { useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { TrocarEquivalente } from "@/components/TrocarEquivalente";

export type LinhaChecklist = {
  id: number; nivel: 0 | 1; quantidade: number; nome: string; extra?: string; separado: boolean;
  falta?: { falta: number; livre: number } | null;
  // Encerrar parcialmente: entregue = já saiu numa entrega anterior (travada, fora do progresso);
  // depois = não vai nesta entrega parcial (esmaecida); pendente = falta entregar (encerrada parcialmente).
  estado?: "entregue" | "depois" | "pendente";
  // Troca por equivalente: de = o que foi pedido (a linha mostra "~~de~~ → nome"); trocar = mostra o botão ⇄ Trocar.
  troca?: { de: string; por?: string | null; motivo?: string | null } | null;
  trocar?: boolean;
  kitTroca?: boolean; // entrou com o kit de uma troca (é item de verdade: conta no checklist)
};

// Lista de itens da solicitação com o checklist de separação.
// podeMarcar (responsável ou admin, em produção): caixinha em cada linha, marca/desmarca na hora (otimista, volta se der erro).
// Os outros só veem o estado (✓ verde). Com mostrarProgresso, a barra "Separados X de Y" fica no topo.
export function ChecklistItens({ linhas, podeMarcar, mostrarProgresso, rodapeExtra }: {
  linhas: LinhaChecklist[]; podeMarcar: boolean; mostrarProgresso: boolean; rodapeExtra?: React.ReactNode;
}) {
  const router = useRouter();
  const [marcado, setMarcado] = useState<Record<number, boolean>>(() => Object.fromEntries(linhas.map((l) => [l.id, l.separado])));
  const [ocupados, setOcupados] = useState<Set<number>>(new Set());
  const [erro, setErro] = useState("");
  const [trocando, setTrocando] = useState<LinhaChecklist | null>(null);
  const emVoo = useRef(new Set<number>());
  // Dados novos do servidor (router.refresh): sincroniza o que não está em voo.
  const chaveServidor = linhas.map((l) => `${l.id}:${l.separado ? 1 : 0}`).join(",");
  useEffect(() => {
    setMarcado((m) => ({ ...m, ...Object.fromEntries(linhas.filter((l) => !emVoo.current.has(l.id)).map((l) => [l.id, l.separado])) }));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [chaveServidor]);

  const ativas = linhas.filter((l) => l.estado !== "entregue"); // as entregues não contam no progresso
  const total = ativas.length;
  const feitos = ativas.filter((l) => marcado[l.id]).length;
  const completo = total > 0 && feitos === total;

  async function marcar(ids: number[], valor: boolean) {
    const travadas = new Set(linhas.filter((l) => l.estado === "entregue").map((l) => l.id));
    const alvo = ids.filter((id) => !travadas.has(id) && !emVoo.current.has(id) && !!marcado[id] !== valor);
    if (alvo.length === 0) return;
    alvo.forEach((id) => emVoo.current.add(id));
    setOcupados(new Set(emVoo.current));
    setErro("");
    const antes = Object.fromEntries(alvo.map((id) => [id, !!marcado[id]]));
    setMarcado((m) => ({ ...m, ...Object.fromEntries(alvo.map((id) => [id, valor])) })); // otimista
    // Uma chamada por item (marcar_item_separado); o que falhar volta ao estado anterior.
    const res = await Promise.all(alvo.map((id) => rpcSeguro("marcar_item_separado", { p_item: id, p_marcado: valor }).then((r) => ({ id, error: r.error }))));
    alvo.forEach((id) => emVoo.current.delete(id));
    setOcupados(new Set(emVoo.current));
    const falhas = res.filter((r) => r.error);
    if (falhas.length) {
      setMarcado((m) => ({ ...m, ...Object.fromEntries(falhas.map((f) => [f.id, antes[f.id]])) })); // volta ao que era
      setErro(falhas[0].error!.message);
    }
    if (falhas.length < alvo.length) router.refresh(); // atualiza o rodapé (Separação concluída / Registrar retirada) e a pílula do card
  }

  return (
    <div>
      {mostrarProgresso && total > 0 && (
        <div className="mb-2">
          <div className="mb-1 flex items-center justify-between gap-2 text-sm">
            <span className={completo ? "font-medium text-emerald-700" : "text-slate-700"}>Separados {feitos} de {total}</span>
            {podeMarcar && !completo && (
              <button type="button" className="text-xs text-marinho-700 underline disabled:opacity-50" disabled={ocupados.size > 0}
                onClick={() => marcar(linhas.map((l) => l.id), true)}>Marcar todos</button>
            )}
          </div>
          <div className="h-2 overflow-hidden rounded-full bg-slate-100" role="progressbar" aria-valuemin={0} aria-valuemax={total} aria-valuenow={feitos}>
            <div className={`h-full rounded-full transition-[width,background-color] duration-200 ease-out motion-reduce:transition-none ${completo ? "bg-emerald-500" : "bg-sky-500"}`}
              style={{ width: `${(feitos / total) * 100}%` }} />
          </div>
        </div>
      )}
      <ul className="divide-y divide-slate-100 rounded-lg border border-slate-200">
        {linhas.map((l) => {
          const entregue = l.estado === "entregue";
          const ok = !entregue && !!marcado[l.id];
          const conteudo = (
            <>
              <span className={`min-w-12 rounded-full px-2 py-0.5 text-center text-xs font-semibold ${l.nivel ? "bg-slate-50 text-slate-600" : "bg-slate-100 text-slate-800"}`}>{l.quantidade}×</span>
              <span className={`transition-colors duration-200 motion-reduce:transition-none ${ok && mostrarProgresso ? "text-slate-400 line-through" : l.nivel ? "text-slate-600" : ""}`}>
                {l.troca ? (
                  <span title={[`Solicitado: ${l.troca.de}`, l.troca.por && `trocado por ${l.troca.por}`, l.troca.motivo && `motivo: ${l.troca.motivo}`].filter(Boolean).join(" · ")}>
                    <s className="text-slate-400">{l.troca.de}</s> <span aria-hidden>→</span><span className="sr-only">trocado por</span> <strong>{l.nome}</strong>
                    <span className="ml-1.5 rounded-full bg-sky-100 px-1.5 py-0.5 align-middle text-[11px] font-semibold text-sky-800">⇄ trocado</span>
                  </span>
                ) : l.nome}{l.kitTroca && <span className="ml-1.5 rounded-full bg-sky-50 px-1.5 py-0.5 align-middle text-[11px] font-semibold text-sky-700 ring-1 ring-sky-200">kit da troca</span>}{l.extra && <span className="text-slate-500"> · {l.extra}</span>}
              </span>
              {l.trocar && !entregue && (
                <button type="button" className="ml-auto inline-flex shrink-0 items-center gap-1 rounded-full border border-slate-300 bg-white px-2 py-0.5 text-xs font-medium text-marinho-900 hover:bg-slate-50"
                  onClick={(e) => { e.preventDefault(); e.stopPropagation(); setTrocando(l); }} aria-label={`Trocar ${l.nome} por equivalente`}>⇄ Trocar</button>
              )}
              {l.falta && <span className="ml-auto rounded-full bg-yellow-100 px-2 py-0.5 text-xs font-medium text-yellow-900">sem estoque · faltam {l.falta.falta} · livre {l.falta.livre}</span>}
              {entregue && <span className="ml-auto rounded-full bg-emerald-100 px-2 py-0.5 text-xs font-medium text-emerald-800">✓ entregue</span>}
              {l.estado === "depois" && <span className="ml-auto rounded-full bg-slate-100 px-2 py-0.5 text-xs font-medium text-slate-600">fica para depois</span>}
              {l.estado === "pendente" && <span className="ml-auto rounded-full bg-orange-100 px-2 py-0.5 text-xs font-medium text-orange-900">pendente</span>}
            </>
          );
          const fundo = entregue ? "bg-slate-50 text-slate-500" : l.estado === "depois" ? "opacity-50" : l.estado === "pendente" ? "bg-orange-50" : ok && mostrarProgresso ? "bg-emerald-50" : "";
          return (
            <li key={l.id} className={`transition-colors duration-200 motion-reduce:transition-none ${fundo}`}>
              {podeMarcar && !entregue ? (
                <label className={`flex cursor-pointer items-center gap-3 px-3 py-2 ${l.nivel ? "pl-10" : ""}`}>
                  <input type="checkbox" className="h-4 w-4 accent-emerald-600" checked={ok} disabled={ocupados.has(l.id)}
                    onChange={(e) => marcar([l.id], e.target.checked)} aria-label={`Separado: ${l.nome}`} />
                  {conteudo}
                </label>
              ) : (
                <div className={`flex items-center gap-3 px-3 py-2 ${l.nivel ? "pl-10" : ""}`}>
                  {mostrarProgresso && !entregue && <span className={`w-4 text-center font-bold ${ok ? "text-emerald-600" : "text-slate-300"}`} aria-label={ok ? "separado" : "não separado"}>{ok ? "✓" : "·"}</span>}
                  {conteudo}
                </div>
              )}
            </li>
          );
        })}
        {rodapeExtra}
      </ul>
      {trocando && <TrocarEquivalente item={trocando.id} nome={trocando.nome} quantidade={trocando.quantidade} fechar={() => setTrocando(null)} />}
      {erro && <p role="alert" className="animate-pop mt-1 text-xs text-marca-700 motion-reduce:animate-none">{erro}</p>}
    </div>
  );
}
