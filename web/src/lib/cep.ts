"use client";
import { useRef, useState } from "react";

// Endereço pelo CEP (ViaCEP, chamada pelo navegador, sem chave).
export type EnderecoCep = { rua: string; bairro: string; cidade: string; uf: string };

export const digitosCep = (v: string) => v.replace(/\D/g, "").slice(0, 8);
// Máscara 00000-000.
export const mascaraCep = (v: string) => { const d = digitosCep(v); return d.length > 5 ? `${d.slice(0, 5)}-${d.slice(5)}` : d; };

// Aceita com ou sem máscara. Devolve null se o CEP não existir, não tiver 8 dígitos ou não houver rede (timeout de 5 s).
export async function buscarCep(cep: string): Promise<EnderecoCep | null> {
  const d = digitosCep(cep);
  if (d.length !== 8) return null;
  const ctl = new AbortController();
  const t = setTimeout(() => ctl.abort(), 5000);
  try {
    const r = await fetch(`https://viacep.com.br/ws/${d}/json/`, { signal: ctl.signal });
    if (!r.ok) return null;
    const j = await r.json();
    if (!j || j.erro) return null;
    return { rua: j.logradouro ?? "", bairro: j.bairro ?? "", cidade: j.localidade ?? "", uf: (j.uf ?? "").toUpperCase() };
  } catch {
    return null;
  } finally {
    clearTimeout(t);
  }
}

// Junta o que veio do CEP com o que já está no formulário: rua e bairro só se estiverem vazios
// ou se vieram do CEP anterior; cidade e UF sempre. Número e complemento nunca são tocados.
export function mesclarCep(atual: EnderecoCep, novo: EnderecoCep, anterior: EnderecoCep | null): EnderecoCep {
  const pode = (k: "rua" | "bairro") => !atual[k].trim() || (!!anterior && atual[k] === anterior[k]);
  return {
    rua: pode("rua") && novo.rua ? novo.rua : atual.rua,
    bairro: pode("bairro") && novo.bairro ? novo.bairro : atual.bairro,
    cidade: novo.cidade || atual.cidade,
    uf: novo.uf || atual.uf,
  };
}

// Hook dos formulários de endereço. aplicar recebe o endereço do CEP e o anterior (para mesclarCep).
// Uso: onChange do CEP => valor = cep.mudou(e.target.value); onBlur => cep.consultar(valor);
// ref={cep.numeroRef} no campo Número (recebe o foco depois de preencher); cep.dica ao lado do campo.
export function useCep(aplicar: (novo: EnderecoCep, anterior: EnderecoCep | null) => void) {
  const [buscando, setBuscando] = useState(false);
  const [aviso, setAviso] = useState("");
  const anterior = useRef<EnderecoCep | null>(null);
  const consultado = useRef("");
  const numeroRef = useRef<HTMLInputElement>(null);

  async function consultar(cep: string) {
    const d = digitosCep(cep);
    if (d.length !== 8 || d === consultado.current) return;
    consultado.current = d;
    setBuscando(true); setAviso("");
    const r = await buscarCep(d);
    if (consultado.current !== d) return; // o CEP mudou enquanto buscava
    setBuscando(false);
    if (!r) return setAviso("CEP não encontrado, preencha manualmente");
    aplicar(r, anterior.current);
    anterior.current = r;
    setTimeout(() => numeroRef.current?.focus(), 0);
  }

  // Aplica a máscara e busca ao completar 8 dígitos. Devolve o valor mascarado para o estado do formulário.
  function mudou(valor: string) {
    const m = mascaraCep(valor);
    if (digitosCep(m).length === 8) void consultar(m);
    else { consultado.current = ""; setBuscando(false); setAviso(""); }
    return m;
  }

  return { buscando, aviso, dica: buscando ? "Buscando CEP..." : aviso, numeroRef, mudou, consultar };
}

// Mesma junção para os formulários com chaves envio_* (Concluir envio, Editar dados de envio).
export function mesclarEnvio(v: Record<string, string>, novo: EnderecoCep, anterior: EnderecoCep | null): Record<string, string> {
  const m = mesclarCep({ rua: v.envio_rua ?? "", bairro: v.envio_bairro ?? "", cidade: v.envio_cidade ?? "", uf: v.envio_uf ?? "" }, novo, anterior);
  return { ...v, envio_rua: m.rua, envio_bairro: m.bairro, envio_cidade: m.cidade, envio_uf: m.uf };
}
