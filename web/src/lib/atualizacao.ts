"use client";
import { useEffect, useRef } from "react";
import { supabaseBrowser } from "@/lib/supabase/client";

// Atualização automática: assina postgres_changes (Supabase Realtime) nas tabelas e chama onMudanca
// com debounce (~800 ms). O evento é só gatilho: os dados vêm do refresh (o payload não é usado).
// Reserva, se o Realtime falhar: ao voltar o foco da aba (visibilitychange) e a cada 60 s com a aba visível.
export function useAtualizacaoAutomatica(tabelas: string[], onMudanca: () => void, { debounce = 800, intervalo = 60_000 } = {}) {
  const cb = useRef(onMudanca);
  cb.current = onMudanca;
  const chave = tabelas.join(",");
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const agendar = () => { clearTimeout(timer); timer = setTimeout(() => cb.current(), debounce); };

    const sb = supabaseBrowser();
    let canal: ReturnType<typeof sb.channel> | null = null;
    try {
      canal = sb.channel(`auto:${chave}:${Math.random().toString(36).slice(2)}`);
      for (const t of chave.split(",").filter(Boolean)) {
        canal.on("postgres_changes", { event: "*", schema: "public", table: t }, agendar);
      }
      canal.subscribe();
    } catch { /* sem Realtime: fica a reserva abaixo */ }

    const aoVoltar = () => { if (document.visibilityState === "visible") agendar(); };
    document.addEventListener("visibilitychange", aoVoltar);
    const relogio = setInterval(() => { if (document.visibilityState === "visible") cb.current(); }, intervalo);

    return () => {
      clearTimeout(timer);
      clearInterval(relogio);
      document.removeEventListener("visibilitychange", aoVoltar);
      if (canal) void sb.removeChannel(canal);
    };
  }, [chave, debounce, intervalo]);
}
