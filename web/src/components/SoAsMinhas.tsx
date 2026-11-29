"use client";
import { useEffect, useState } from "react";

// Filtro rápido "Só as minhas": esconde os cards em que o usuário não é o responsável (data-minha="0").
// A escolha fica no localStorage (com try/catch: sem localStorage, começa desligado).
const CHAVE = "solicitacoes:so-minhas";
export function SoAsMinhas({ total, children }: { total: number; children: React.ReactNode }) {
  const [so, setSo] = useState(false);
  useEffect(() => {
    try { setSo(localStorage.getItem(CHAVE) === "1"); } catch { /* sem localStorage */ }
  }, []);
  const alternar = () => {
    const v = !so;
    setSo(v);
    try { localStorage.setItem(CHAVE, v ? "1" : "0"); } catch { /* sem localStorage */ }
  };
  return (
    <div className="space-y-5">
      <div className="flex flex-wrap items-center gap-3">
        <button type="button" role="switch" aria-checked={so} onClick={alternar}
          className={`inline-flex items-center gap-2 rounded-full border px-3 py-1.5 text-sm font-medium ${so ? "border-marca-500 bg-marca-500 text-white" : "border-slate-300 bg-white text-slate-700"}`}>
          <span className={`h-3 w-3 rounded-full ${so ? "bg-white" : "bg-slate-300"}`} aria-hidden />
          Só as minhas
        </button>
        <span className="text-sm text-slate-600">Você é responsável por <strong>{total}</strong> {total === 1 ? "solicitação em aberto" : "solicitações em aberto"}</span>
      </div>
      <div className={`space-y-5 ${so ? "[&_[data-minha='0']]:hidden" : ""}`}>{children}</div>
    </div>
  );
}
