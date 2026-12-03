// Esqueleto enquanto a tela carrega (a navegação troca na hora e os dados chegam depois).
export default function Carregando() {
  return (
    <div className="animate-pulse space-y-4 motion-reduce:animate-none" aria-busy="true" aria-label="Carregando">
      <div className="flex items-center justify-between"><div className="h-7 w-32 rounded bg-slate-200" /><div className="h-7 w-28 rounded-full bg-slate-200" /></div>
      <div className="h-10 w-full max-w-md rounded-lg bg-slate-200" />
      <div className="overflow-hidden rounded-xl border border-slate-200 bg-white">
        {Array.from({ length: 10 }, (_, i) => <div key={i} className="flex gap-4 border-b border-slate-100 px-4 py-3"><div className="h-4 w-1/3 rounded bg-slate-200" /><div className="h-4 w-16 rounded bg-slate-100" /><div className="ml-auto h-4 w-12 rounded bg-slate-200" /></div>)}
      </div>
    </div>
  );
}
