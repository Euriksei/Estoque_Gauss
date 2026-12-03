// Esqueleto enquanto a tela carrega (a navegação troca na hora e os dados chegam depois).
export default function Carregando() {
  return (
    <div className="animate-pulse space-y-4 motion-reduce:animate-none" aria-busy="true" aria-label="Carregando">
      <div className="flex items-center justify-between"><div className="h-7 w-44 rounded bg-slate-200" /><div className="h-7 w-28 rounded-full bg-slate-200" /></div>
      <div className="flex gap-3"><div className="h-8 w-32 rounded-full bg-slate-200" /><div className="h-8 w-72 rounded-lg bg-slate-200" /></div>
      <div className="flex gap-2 overflow-hidden">{Array.from({ length: 7 }, (_, i) => <div key={i} className="h-9 w-32 shrink-0 rounded-xl bg-slate-200" />)}</div>
      {Array.from({ length: 4 }, (_, i) => (
        <div key={i} className="space-y-3 rounded-xl border border-l-4 border-slate-200 bg-white p-4">
          <div className="flex gap-2"><div className="h-7 w-24 rounded-md bg-slate-200" /><div className="h-7 w-28 rounded-full bg-slate-200" /><div className="h-7 w-48 rounded bg-slate-200" /></div>
          <div className="h-3 w-2/3 rounded bg-slate-100" />
        </div>
      ))}
    </div>
  );
}
