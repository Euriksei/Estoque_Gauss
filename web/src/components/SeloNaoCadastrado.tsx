// Cliente avulso (não cadastrado): o nome vem do registro, com um selo cinza.
export function ClienteAvulso({ nome }: { nome: string }) {
  return <>{nome} <span className="ml-1 rounded-full bg-slate-200 px-2 py-0.5 text-[11px] font-medium text-slate-600">não cadastrado</span></>;
}
