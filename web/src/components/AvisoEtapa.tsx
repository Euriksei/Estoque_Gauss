"use client";
import { useEffect } from "react";
import { EVENTO_ETAPA, lerAvisoGuardado } from "@/lib/etapa";
import { useSucesso } from "@/lib/useSucesso";

// Aviso na lista depois de uma ação que muda a etapa (ex.: "Solicitação #12 foi para Aguardando NF"). Some em ~4 s.
export function AvisoEtapa() {
  const [texto, mostrar, classe] = useSucesso();
  useEffect(() => {
    const guardado = lerAvisoGuardado();
    if (guardado) mostrar(guardado);
    const ouvir = (e: Event) => mostrar((e as CustomEvent<string>).detail);
    window.addEventListener(EVENTO_ETAPA, ouvir);
    return () => window.removeEventListener(EVENTO_ETAPA, ouvir);
  }, [mostrar]);
  if (!texto) return null;
  return (
    <div className="pointer-events-none fixed inset-x-0 top-4 z-[60] flex justify-center px-4">
      <div role="status" className={`rounded-lg bg-emerald-700 px-4 py-2 text-sm font-medium text-white shadow-lg ${classe}`}>{texto}</div>
    </div>
  );
}
