// Peças visuais do pedido (selo do tipo e blocos do painel), usadas no modal do card (PedidoCard) e na
// tela de confirmação da Nova solicitação/Editar (SolicitacaoForm). Sem "use client": servem aos dois lados.

// Envio ou retirada, para reconhecer o card à primeira vista.
const SENTIDO: Record<string, "envio" | "retirada" | "separacao" | "transferencia"> = {
  envio_dispositivo: "envio", enviar_cliente: "envio", enviar_dedicado: "envio",
  separacao_retirada: "retirada", separacao: "separacao", retirar_dedicado: "retirada", transferencia: "transferencia", legado: "transferencia",
};
export function BadgeSentido({ tipo }: { tipo: string }) {
  const k = SENTIDO[tipo] ?? "transferencia";
  const estilo = k === "envio" ? "bg-sky-600 text-white" : k === "retirada" ? "bg-orange-500 text-white" : k === "separacao" ? "bg-teal-600 text-white" : "bg-slate-600 text-white";
  return (
    <span className={`inline-flex items-center gap-1.5 rounded-md px-2.5 py-1 text-sm font-bold ${estilo}`}>
      <svg viewBox="0 0 24 24" className="h-4 w-4" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden>
        {k === "envio" ? <><path d="M3 7h11v9H3z" /><path d="M14 10h4l3 3v3h-7z" /><circle cx="7" cy="18" r="1.6" /><circle cx="17" cy="18" r="1.6" /></>
          : k === "retirada" ? <><circle cx="9" cy="6" r="2.5" /><path d="M5 21v-6a4 4 0 0 1 8 0v6" /><path d="M15 12h6v7h-6z" /></>
          : k === "separacao" ? <><path d="M3 8l9-4 9 4-9 4z" /><path d="M3 8v8l9 4 9-4V8" /><path d="M12 12v8" /></>
          : <><path d="M4 8h13l-3-3" /><path d="M20 16H7l3 3" /></>}
      </svg>
      {k === "envio" ? "Envio" : k === "retirada" ? "Retirada" : k === "separacao" ? "Separação" : "Transferência"}
    </span>
  );
}

// Bloco do painel de informações do modal: título pequeno com ícone.
const ICONES: Record<string, React.ReactNode> = {
  relogio: <><circle cx="12" cy="12" r="9" /><path d="M12 7v5l3 2" /></>,
  pessoa: <><circle cx="12" cy="8" r="4" /><path d="M4 21a8 8 0 0 1 16 0" /></>,
  alvo: <><circle cx="12" cy="12" r="9" /><circle cx="12" cy="12" r="4" /></>,
  caminhao: <><path d="M3 7h11v9H3z" /><path d="M14 10h4l3 3v3h-7z" /><circle cx="7" cy="18" r="1.6" /><circle cx="17" cy="18" r="1.6" /></>,
  nota: <><path d="M5 4h14v16H5z" /><path d="M8 9h8M8 13h8M8 17h5" /></>,
  doc: <><path d="M6 3h9l4 4v14H6z" /><path d="M14 3v5h5" /></>,
  caixa: <><path d="M3 8l9-4 9 4-9 4z" /><path d="M3 8v8l9 4 9-4V8" /><path d="M12 12v8" /></>,
};
export function Bloco({ icone, titulo, children }: { icone: string; titulo: string; children: React.ReactNode }) {
  return (
    <div className="rounded-lg border border-slate-200 p-3">
      <p className="mb-1 flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide text-slate-500">
        <svg viewBox="0 0 24 24" className="h-4 w-4" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden>{ICONES[icone]}</svg>{titulo}
      </p>
      <div className="space-y-0.5 text-sm text-slate-800">{children}</div>
    </div>
  );
}
