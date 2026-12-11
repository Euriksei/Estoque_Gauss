"use client";
import { useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro, supabaseBrowser } from "@/lib/supabase/client";
import { avisarEAtualizar } from "@/lib/etapa";
import { mesclarEnvio, useCep } from "@/lib/cep";

const BUCKET = "notas-fiscais";
const MAX = 10 * 1024 * 1024;
const TIPOS_OK = ["application/pdf", "image/jpeg", "image/png", "image/webp"];
const tamanho = (b: number) => (b < 1024 * 1024 ? `${Math.max(1, Math.round(b / 1024))} KB` : `${(b / 1024 / 1024).toFixed(1)} MB`);

// Aguardando NF (envio): o líder de estoque ou o admin anexa a NF, informa número e rastreio (e o endereço, se faltar)
// e conclui o envio (concluir_envio): o material é debitado e a solicitação vai para Em transporte.
export function ConcluirEnvio({ id, enderecoIndefinido }: { id: number; enderecoIndefinido: boolean }) {
  const router = useRouter();
  const [aberto, setAberto] = useState(false);
  const [arquivo, setArquivo] = useState<File | null>(null);
  const [arrastando, setArrastando] = useState(false);
  const [numero, setNumero] = useState("");
  const [rastreio, setRastreio] = useState("");
  const [end, setEnd] = useState<Record<string, string>>({});
  const [etapa, setEtapa] = useState<"" | "enviando" | "concluindo">("");
  const [erro, setErro] = useState("");
  const input = useRef<HTMLInputElement>(null);
  const cep = useCep((novo, anterior) => setEnd((v) => mesclarEnvio(v, novo, anterior)));
  // O que ainda falta para concluir (o botão fica desabilitado e a dica aparece ao lado).
  const faltaEnd = enderecoIndefinido && (["envio_remetente", "envio_cep", "envio_rua", "envio_numero", "envio_cidade", "envio_uf"] as const).some((k) => !(end[k] ?? "").trim());
  const falta = !arquivo ? "Anexe a NF para concluir" : !numero.trim() ? "Informe o número da NF" : !rastreio.trim() ? "Informe o código de rastreio" : faltaEnd ? "Preencha o endereço de entrega" : "";

  function escolher(f: File | undefined | null) {
    if (!f) return;
    if (!TIPOS_OK.includes(f.type)) return setErro("Envie a NF em PDF ou imagem (JPG, PNG, WEBP).");
    if (f.size > MAX) return setErro("O arquivo passa de 10 MB.");
    setErro(""); setArquivo(f);
  }

  async function concluir(e: React.FormEvent) {
    e.preventDefault();
    if (etapa) return;
    if (!arquivo) return setErro("Anexe a NF (PDF ou imagem, até 10 MB).");
    if (!numero.trim()) return setErro("Informe o número da NF.");
    if (!rastreio.trim()) return setErro("Informe o código de rastreio.");
    if (falta) return setErro(falta);
    setErro(""); setEtapa("enviando");
    const nomeSeguro = arquivo.name.normalize("NFD").replace(/[^\w.-]+/g, "_");
    const caminho = `solicitacao/${id}/${Date.now()}_${nomeSeguro}`;
    try {
      const up = await supabaseBrowser().storage.from(BUCKET).upload(caminho, arquivo, { contentType: arquivo.type, upsert: false });
      if (up.error) { setEtapa(""); return setErro(`Não foi possível enviar o arquivo: ${up.error.message}`); }
    } catch {
      setEtapa(""); return setErro("Sem conexão com o servidor. Confira a internet e tente de novo.");
    }
    setEtapa("concluindo");
    const { error } = await rpcSeguro("concluir_envio", {
      p_solicitacao: id, p_nf_numero: numero.trim(), p_nf_arquivo: caminho, p_rastreio: rastreio.trim(),
      p_endereco: enderecoIndefinido ? end : null,
    });
    setEtapa("");
    if (error) return setErro(error.message);
    setAberto(false);
    avisarEAtualizar(`Solicitação #${id} foi para Em transporte (envio concluído)`, () => router.refresh());
  }

  if (!aberto) return <button type="button" className="btn" onClick={() => setAberto(true)}>Enviar para transporte</button>;
  return (
    <form onSubmit={concluir} noValidate className="w-full space-y-3 rounded-lg border border-slate-200 bg-white p-4 text-left text-sm">
      <div className="flex items-center justify-between">
        <strong className="text-marinho-900">Enviar para transporte</strong>
        <button type="button" className="text-slate-500 hover:text-slate-800" aria-label="Fechar" onClick={() => setAberto(false)}>✕</button>
      </div>
      <div
        onDragOver={(e) => { e.preventDefault(); setArrastando(true); }} onDragLeave={() => setArrastando(false)}
        onDrop={(e) => { e.preventDefault(); setArrastando(false); escolher(e.dataTransfer.files?.[0]); }}
        className={`flex flex-col items-center gap-2 rounded-lg border-2 border-dashed p-5 text-center ${arrastando ? "border-marinho-700 bg-slate-50" : "border-slate-300"}`}>
        {arquivo
          ? <p><strong>{arquivo.name}</strong> <span className="text-slate-500">({tamanho(arquivo.size)})</span></p>
          : <p className="text-slate-600">Arraste a NF aqui (PDF ou imagem, até 10 MB)</p>}
        <button type="button" className="btn-sec" onClick={() => input.current?.click()}>{arquivo ? "Trocar arquivo" : "Escolher arquivo"}</button>
        <input ref={input} type="file" accept="application/pdf,image/*" className="hidden" onChange={(e) => escolher(e.target.files?.[0])} />
      </div>
      <div className="grid gap-3 sm:grid-cols-2">
        <label>Número da NF<input className="campo mt-1" value={numero} onChange={(e) => setNumero(e.target.value)} /></label>
        <label>Código de rastreio<input className="campo mt-1" value={rastreio} onChange={(e) => setRastreio(e.target.value)} /></label>
      </div>
      {enderecoIndefinido && (
        <fieldset className="grid gap-2 rounded border border-amber-300 bg-amber-50 p-2 sm:grid-cols-4">
          <legend className="px-1 text-xs font-medium text-amber-800">Endereço de entrega (obrigatório)</legend>
          {([["envio_cep", "CEP", ""], ["envio_remetente", "Remetente", "sm:col-span-2"], ["envio_uf", "UF", ""],
            ["envio_rua", "Rua", "sm:col-span-2"], ["envio_numero", "Número", ""], ["envio_complemento", "Complemento (opcional)", ""],
            ["envio_bairro", "Bairro (opcional)", "sm:col-span-2"], ["envio_cidade", "Cidade", "sm:col-span-2"]] as const).map(([k, n, c]) => (
            <label key={k} className={`text-xs ${c}`}>{n}
              {k === "envio_cep" && !!cep.dica && <span className={`ml-2 text-xs ${cep.buscando ? "text-slate-500" : "text-amber-700"}`} aria-live="polite">{cep.dica}</span>}
              <input className="campo" maxLength={k === "envio_uf" ? 2 : undefined} value={end[k] ?? ""}
                ref={k === "envio_numero" ? cep.numeroRef : undefined} inputMode={k === "envio_cep" ? "numeric" : undefined} placeholder={k === "envio_cep" ? "00000-000" : undefined}
                onBlur={k === "envio_cep" ? () => void cep.consultar(end.envio_cep ?? "") : undefined}
                onChange={(e) => setEnd({ ...end, [k]: k === "envio_uf" ? e.target.value.toUpperCase() : k === "envio_cep" ? cep.mudou(e.target.value) : e.target.value })} />
            </label>
          ))}
        </fieldset>
      )}
      {erro && <p className="text-marca-700">{erro}</p>}
      <div className="flex flex-wrap items-center justify-end gap-2">
        {falta && !etapa && <span className="text-xs text-slate-500">{falta}</span>}
        <button type="button" className="btn-sec" disabled={!!etapa} onClick={() => setAberto(false)}>Voltar</button>
        <button className="btn" disabled={!!etapa || !!falta} title={falta || undefined}>{etapa === "enviando" ? "Enviando arquivo..." : etapa === "concluindo" ? "Enviando..." : "Enviar para transporte"}</button>
      </div>
    </form>
  );
}

// Link para abrir a NF anexada (signed URL de 60 s, gerada no clique).
export function AbrirNf({ caminho, numero }: { caminho: string; numero?: string | null }) {
  const [erro, setErro] = useState("");
  return (
    <span className="inline-flex flex-wrap items-center gap-2" onClick={(e) => e.stopPropagation()}>
      {numero && <strong>NF {numero}</strong>}
      <button type="button" className="text-marinho-700 underline" onClick={async () => {
        setErro("");
        try {
          const { data, error } = await supabaseBrowser().storage.from(BUCKET).createSignedUrl(caminho, 60);
          if (error || !data) return setErro(error?.message ?? "Não foi possível abrir a NF.");
          window.open(data.signedUrl, "_blank", "noopener");
        } catch { setErro("Sem conexão com o servidor."); }
      }}>Abrir arquivo</button>
      {erro && <span className="text-xs text-marca-700">{erro}</span>}
    </span>
  );
}
