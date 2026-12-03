// Esqueleto enquanto a tela carrega (a navegação troca na hora e os dados chegam depois).
export default function Carregando() {
  return (
    <div className="animate-pulse space-y-4 motion-reduce:animate-none" aria-busy="true" aria-label="Carregando">
      <div className="h-7 w-40 rounded bg-slate-200" />
      <div className="flex gap-2">{Array.from({ length: 4 }, (_, i) => <div key={i} className="h-9 w-32 rounded-lg bg-slate-200" />)}</div>
      <div className="space-y-3 rounded-xl border border-slate-200 bg-white p-4">
        <div className="grid gap-3 sm:grid-cols-2">{Array.from({ length: 4 }, (_, i) => <div key={i} className="h-10 rounded-lg bg-slate-100" />)}</div>
        <div className="h-32 rounded-lg bg-slate-100" />
        <div className="h-9 w-28 rounded-lg bg-slate-200" />
      </div>
    </div>
  );
}
