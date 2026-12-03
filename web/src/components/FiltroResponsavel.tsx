"use client";

// Select "Responsável" dos filtros (GET): aplica na hora ao escolher. "sem" = sem responsável.
export function FiltroResponsavel({ valor, opcoes, className = "campo w-auto" }: { valor: string; opcoes: { id: string; nome: string }[]; className?: string }) {
  return (
    <select name="resp" defaultValue={valor} className={className} aria-label="Responsável"
      onChange={(e) => e.currentTarget.form?.requestSubmit()}>
      <option value="">Todos os responsáveis</option>
      <option value="sem">Sem responsável</option>
      {opcoes.map((o) => <option key={o.id} value={o.id}>{o.nome}</option>)}
    </select>
  );
}
