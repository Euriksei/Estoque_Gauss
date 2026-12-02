"use client";
import { useId, useMemo, useRef, useState } from "react";

// Campo "Buscar item" do Estoque com sugestões do catálogo (inclusive saldo 0), com o saldo ao lado.
// Ignora maiúsculas e acentos e combina qualquer parte do nome; até 8 sugestões, trecho digitado em negrito.
// ↑/↓ navegam, Enter escolhe, Esc fecha. Escolher filtra direto por aquele item (campo "item" com o id).
const sem = (c: string) => c.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
const normal = (t: string) => [...t].map((c) => sem(c).charAt(0) || c).join("");

export function BuscaItemEstoque({ itens, q, item }: { itens: { id: number; nome: string; saldo: number }[]; q: string; item: string }) {
  const [texto, setTexto] = useState(q);
  const [escolhido, setEscolhido] = useState(item);
  const [aberto, setAberto] = useState(false);
  const [sel, setSel] = useState(-1);
  const input = useRef<HTMLInputElement>(null);
  const idLista = useId();

  const termo = normal(texto.trim());
  const sugestoes = useMemo(() => !termo ? [] : itens
    .map((i) => ({ ...i, pos: normal(i.nome).indexOf(termo) }))
    .filter((i) => i.pos >= 0)
    .sort((a, b) => a.pos - b.pos || a.nome.localeCompare(b.nome, "pt-BR"))
    .slice(0, 8), [itens, termo]);

  function escolher(i: { id: number; nome: string }) {
    setTexto(i.nome); setEscolhido(String(i.id)); setAberto(false);
    // Envia o formulário com o item escolhido (o valor do campo escondido muda antes do submit).
    setTimeout(() => input.current?.form?.requestSubmit(), 0);
  }

  return (
    <div className="relative">
      <input ref={input} name="q" value={texto} placeholder="Buscar item" className="campo w-60" autoComplete="off"
        role="combobox" aria-expanded={aberto && sugestoes.length > 0} aria-controls={idLista} aria-autocomplete="list"
        aria-activedescendant={sel >= 0 ? `${idLista}-${sel}` : undefined}
        onChange={(e) => { setTexto(e.target.value); setEscolhido(""); setAberto(true); setSel(-1); }}
        onFocus={() => setAberto(true)} onBlur={() => setTimeout(() => setAberto(false), 120)}
        onKeyDown={(e) => {
          if (!aberto || sugestoes.length === 0) return;
          if (e.key === "ArrowDown") { e.preventDefault(); setSel((sel + 1) % sugestoes.length); }
          else if (e.key === "ArrowUp") { e.preventDefault(); setSel((sel - 1 + sugestoes.length) % sugestoes.length); }
          else if (e.key === "Enter" && sel >= 0) { e.preventDefault(); escolher(sugestoes[sel]); }
          else if (e.key === "Escape") { e.preventDefault(); setAberto(false); }
        }} />
      <input type="hidden" name="item" value={escolhido} />
      {aberto && sugestoes.length > 0 && (
        <ul id={idLista} role="listbox" className="animate-pop absolute left-0 z-30 mt-1 w-80 max-w-[calc(100vw-2rem)] overflow-hidden rounded-lg border border-slate-200 bg-white py-1 text-sm shadow-lg motion-reduce:animate-none">
          {sugestoes.map((i, k) => (
            <li key={i.id} id={`${idLista}-${k}`} role="option" aria-selected={k === sel}
              onMouseDown={(e) => { e.preventDefault(); escolher(i); }} onMouseEnter={() => setSel(k)}
              className={`flex cursor-pointer items-center justify-between gap-3 px-3 py-1.5 ${k === sel ? "bg-slate-100" : ""}`}>
              <span className="truncate">{i.nome.slice(0, i.pos)}<strong>{i.nome.slice(i.pos, i.pos + termo.length)}</strong>{i.nome.slice(i.pos + termo.length)}</span>
              <span className={`shrink-0 text-xs ${i.saldo === 0 ? "text-slate-400" : "font-medium text-slate-700"}`}>{i.saldo}</span>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
