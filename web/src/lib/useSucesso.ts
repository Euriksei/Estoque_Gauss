"use client";
import { useCallback, useEffect, useRef, useState } from "react";

// Mensagem de sucesso que some sozinha (~4 s). Cada novo sucesso reinicia o tempo; o timer é limpo ao desmontar.
// Mensagens de erro não usam isto: ficam até a pessoa corrigir ou fechar.
export function useSucesso(ms = 4000) {
  const [texto, setTexto] = useState("");
  const [saindo, setSaindo] = useState(false);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const timerSaida = useRef<ReturnType<typeof setTimeout> | null>(null);
  const limpar = () => { if (timer.current) clearTimeout(timer.current); if (timerSaida.current) clearTimeout(timerSaida.current); };
  useEffect(() => limpar, []);
  const mostrar = useCallback((t: string) => {
    limpar();
    setTexto(t); setSaindo(false);
    timerSaida.current = setTimeout(() => setSaindo(true), Math.max(0, ms - 180)); // fade de saída antes de sumir
    timer.current = setTimeout(() => { setTexto(""); setSaindo(false); }, ms);
  }, [ms]);
  // classe: anima a entrada (pop) e a saída (fade-out); use no elemento da mensagem.
  const classe = saindo ? "animate-fade-out motion-reduce:animate-none" : "animate-pop motion-reduce:animate-none";
  return [texto, mostrar, classe] as const;
}
