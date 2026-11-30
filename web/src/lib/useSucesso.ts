"use client";
import { useCallback, useEffect, useRef, useState } from "react";

// Mensagem de sucesso que some sozinha (~4 s). Cada novo sucesso reinicia o tempo; o timer é limpo ao desmontar.
// Mensagens de erro não usam isto: ficam até a pessoa corrigir ou fechar.
export function useSucesso(ms = 4000) {
  const [texto, setTexto] = useState("");
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  useEffect(() => () => { if (timer.current) clearTimeout(timer.current); }, []);
  const mostrar = useCallback((t: string) => {
    if (timer.current) clearTimeout(timer.current);
    setTexto(t);
    timer.current = setTimeout(() => setTexto(""), ms);
  }, [ms]);
  return [texto, mostrar] as const;
}
