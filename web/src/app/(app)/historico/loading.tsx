// Esqueleto enquanto a tela carrega (a navegação troca na hora e os dados chegam depois).
export default function Carregando() {
  return (
    <div className="animate-pulse space-y-4 motion-reduce:animate-none" aria-busy="true" aria-label="Carregando">
      <div className="flex items-center justify-between"><div className="h-7 w-36 rounded bg-slate-200" /><div className="h-7 w-28 rounded-full bg-slate-200" /></div>
      <div className="flex flex-wrap gap-2">{Array.from({ length: 5 }, (_, i) => <div key={i} className="h-9 w-36 rounded-lg bg-slate-200" />)}</div>
      {Array.from({ length: 6 }, (_, i) => (
        <div key={i} className="space-y-2 rounded-xl border border-slate-200 bg-white p-4">
          <div className="flex justify-between"><div className="h-4 w-1/2 rounded bg-slate-200" /><div className="h-4 w-20 rounded bg-slate-200" /></div>
          <div className="h-3 w-3/4 rounded bg-slate-100" />
        </div>
      ))}
    </div>
  );
}
