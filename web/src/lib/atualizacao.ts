"use client";
import { useEffect, useRef } from "react";
import { supabaseBrowser } from "@/lib/supabase/client";

// Atualização automática: assina postgres_changes (Supabase Realtime) nas tabelas e chama onMudanca
// com debounce (~800 ms). O evento é só gatilho: os dados vêm do refresh (o payload não é usado).
// Sem cascata: vários eventos juntos viram um refresh só (debounce); com a aba escondida, o evento só marca
// "pendente" e o refresh acontece ao voltar. Reserva, se o Realtime não estiver conectado: a cada 60 s com a aba
// visível e ao voltar para a aba (ou ao voltar depois de mais de 60 s fora).
export function useAtualizacaoAutomatica(tabelas: string[], onMudanca: () => void, { debounce = 800, intervalo = 60_000 } = {}) {
  const cb = useRef(onMudanca);
  cb.current = onMudanca;
  const chave = tabelas.join(",");
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    let vivo = false; // canal do Realtime conectado
    let pendente = false; // mudou enquanto a aba estava escondida
    let escondidaEm = 0;
    const visivel = () => document.visibilityState === "visible";
    const agendar = () => {
      if (!visivel()) { pendente = true; return; }
      clearTimeout(timer); timer = setTimeout(() => cb.current(), debounce);
    };

    const sb = supabaseBrowser();
    let canal: ReturnType<typeof sb.channel> | null = null;
    try {
      canal = sb.channel(`auto:${chave}:${Math.random().toString(36).slice(2)}`);
      for (const t of chave.split(",").filter(Boolean)) {
        canal.on("postgres_changes", { event: "*", schema: "public", table: t }, agendar);
      }
      canal.subscribe((status) => { vivo = status === "SUBSCRIBED"; });
    } catch { /* sem Realtime: fica a reserva abaixo */ }

    const aoVoltar = () => {
      if (!visivel()) { escondidaEm = Date.now(); return; }
      if (pendente || !vivo || Date.now() - escondidaEm > intervalo) { pendente = false; agendar(); }
    };
    document.addEventListener("visibilitychange", aoVoltar);
    const relogio = setInterval(() => { if (visivel() && !vivo) cb.current(); }, intervalo);

    return () => {
      clearTimeout(timer);
      clearInterval(relogio);
      document.removeEventListener("visibilitychange", aoVoltar);
      if (canal) void sb.removeChannel(canal);
    };
  }, [chave, debounce, intervalo]);
}
