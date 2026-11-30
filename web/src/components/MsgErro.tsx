"use client";
import { useState } from "react";

// Mensagem de erro: fica na tela até a pessoa corrigir (novo envio) ou fechar no X (com fade de saída).
export function MsgErro({ texto, fechar }: { texto: string; fechar: () => void }) {
  const [saindo, setSaindo] = useState(false);
  return (
    <p key={texto} role="alert" className={`flex items-start gap-2 text-sm text-marca-700 ${saindo ? "animate-fade-out" : "animate-pop"} motion-reduce:animate-none`}>
      <span className="grow">{texto}</span>
      <button type="button" onClick={() => { setSaindo(true); setTimeout(() => { setSaindo(false); fechar(); }, 160); }} aria-label="Fechar mensagem" className="px-1 leading-none text-marca-700 hover:text-marca-600">✕</button>
    </p>
  );
}
