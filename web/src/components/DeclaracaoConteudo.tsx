"use client";
import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { rpcSeguro } from "@/lib/supabase/client";
import { mesclarEnvio, useCep } from "@/lib/cep";

export type Empresa = { nome: string; endereco: string; cidade: string; uf: string; cep: string; cnpj: string };
export type LinhaDC = { nome: string; quantidade: number; valorUnit: number | null; pesoKg: number | null };
export type DestinoDC = {
  nome: string; ac: string | null; rua: string | null; numero: string | null; complemento: string | null; bairro: string | null;
  cidade: string | null; uf: string | null; cep: string | null; documento: string | null; indefinido: boolean;
};

const MESES = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"];
const brl = (v: number) => v.toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const kg = (v: number) => v.toLocaleString("pt-BR", { minimumFractionDigits: 0, maximumFractionDigits: 3 });
const num = (t: string) => { const n = Number(t.replace(/\./g, "").replace(",", ".")); return Number.isFinite(n) ? n : 0; };

// Declaração de conteúdo (layout do modelo do usuário): já preenchida com a empresa (remetente), o destino da solicitação
// e os itens (com os periféricos do kit). Uma declaração só: a tabela cresce e, passando de uma página, continua na
// seguinte repetindo o cabeçalho dos itens; declaração, assinatura e etiquetas vêm no fim sem quebrar no meio.
// A barra de cima (no-print) permite ajustar valores, peso, CPF/CNPJ e cidade/data só para esta impressão.
export function DeclaracaoConteudo({ id, hw, empresa, destino, linhas, podeEditarEnvio, voltar }: {
  id: number; hw: string | null; empresa: Empresa; destino: DestinoDC; linhas: LinhaDC[]; podeEditarEnvio: boolean; voltar: string;
}) {
  const router = useRouter();
  const hoje = new Date();
  const [valores, setValores] = useState(linhas.map((l) => (l.valorUnit != null ? brl(l.valorUnit) : "")));
  const [pesos, setPesos] = useState(linhas.map((l) => (l.pesoKg != null ? kg(l.pesoKg) : "")));
  const [doc, setDoc] = useState(destino.documento ?? "");
  const [cidade, setCidade] = useState(empresa.cidade);
  const [data, setData] = useState(hoje.toLocaleDateString("sv-SE", { timeZone: "America/Sao_Paulo" }));
  const [editarEnvio, setEditarEnvio] = useState(false);

  useEffect(() => {
    const antes = document.title;
    document.title = `DC_${hw ?? "sem-chamado"}_#${id}`; // nome sugerido do PDF
    return () => { document.title = antes; };
  }, [hw, id]);

  const semValor = linhas.filter((_, k) => !valores[k].trim()).map((l) => l.nome);
  const semPeso = linhas.some((_, k) => !pesos[k].trim());
  const empresaIncompleta = !empresa.nome || !empresa.endereco || !empresa.cidade || !empresa.uf || !empresa.cep || !empresa.cnpj;
  const semEndereco = destino.indefinido || !destino.rua || !destino.cidade || !destino.uf || !destino.cep;
  const [ano, mes, dia] = data.split("-");
  const totQtd = linhas.reduce((t, l) => t + l.quantidade, 0);
  const totVal = linhas.reduce((t, l, k) => t + l.quantidade * num(valores[k]), 0);
  const peso = linhas.reduce((t, l, k) => t + l.quantidade * num(pesos[k]), 0);
  const enderecoDest = [[destino.rua, destino.numero].filter(Boolean).join(", "), destino.complemento, destino.bairro].filter(Boolean).join(" - ");
  const nomeDest = destino.ac ? `${destino.nome} - A/C: ${destino.ac}` : destino.nome;

  return (
    <div className="dc-raiz space-y-4">
      <style>{CSS}</style>
      <div className="no-print card space-y-3 text-sm">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h1 className="text-lg font-bold text-marinho-900">Declaração de conteúdo · #{id}{hw && ` · ${hw}`}</h1>
          <div className="flex gap-2">
            <button type="button" className="btn-sec" onClick={() => router.push(voltar)}>Voltar</button>
            <button type="button" className="btn" onClick={() => window.print()} disabled={semEndereco}>Baixar PDF</button>
          </div>
        </div>
        {semEndereco && (
          <p className="rounded bg-amber-50 px-3 py-2 text-amber-800">O endereço de entrega é obrigatório para a declaração.
            {podeEditarEnvio ? <> <button type="button" className="underline" onClick={() => setEditarEnvio(true)}>Editar dados de envio</button></> : " Peça ao responsável para completar os dados de envio."}</p>
        )}
        {semValor.length > 0 && <p className="rounded bg-amber-50 px-3 py-2 text-amber-800">Itens sem valor cadastrado: {semValor.join(", ")} (preencha aqui ou em Cadastros)</p>}
        {empresaIncompleta && <p className="rounded bg-amber-50 px-3 py-2 text-amber-800">Dados da empresa incompletos (Cadastros, Dados da empresa).</p>}
        {semPeso && <p className="rounded bg-amber-50 px-3 py-2 text-amber-800">Peso não cadastrado em algum item (preencha aqui ou em Cadastros).</p>}
        {podeEditarEnvio && !editarEnvio && !semEndereco && <button type="button" className="text-xs text-marinho-700 underline" onClick={() => setEditarEnvio(true)}>Editar dados de envio</button>}
        {editarEnvio && <EditarEnvio id={id} destino={destino} fechar={() => setEditarEnvio(false)} />}

        <details open className="rounded border border-slate-200 p-2">
          <summary className="cursor-pointer font-medium">Ajustar só para esta impressão</summary>
          <div className="mt-2 grid gap-2 sm:grid-cols-3">
            <label className="text-xs">CPF/CNPJ do destinatário<input className="campo" value={doc} onChange={(e) => setDoc(e.target.value)} /></label>
            <label className="text-xs">Cidade<input className="campo" value={cidade} onChange={(e) => setCidade(e.target.value)} /></label>
            <label className="text-xs">Data<input type="date" className="campo" value={data} onChange={(e) => setData(e.target.value)} /></label>
          </div>
          <table className="mt-2 w-full text-xs">
            <thead><tr><th className="th">Item</th><th className="th text-right">Qtd.</th><th className="th">Valor unit. (R$)</th><th className="th">Peso unit. (kg)</th></tr></thead>
            <tbody>
              {linhas.map((l, k) => (
                <tr key={k}>
                  <td className="td">{l.nome}</td>
                  <td className="td text-right">{l.quantidade}</td>
                  <td className="td"><input className="campo py-1" inputMode="decimal" value={valores[k]} placeholder="0,00" onChange={(e) => setValores(valores.map((v, j) => (j === k ? e.target.value : v)))} /></td>
                  <td className="td"><input className="campo py-1" inputMode="decimal" value={pesos[k]} placeholder="0,000" onChange={(e) => setPesos(pesos.map((v, j) => (j === k ? e.target.value : v)))} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        </details>
      </div>

      <div className="dc-print">
            <div className="doc">
              <table>
                <tbody>
                  <tr><td colSpan={4} className="title">DECLARAÇÃO DE CONTEÚDO</td></tr>
                  <tr><td colSpan={2} className="sec-h">R E M E T E N T E</td><td colSpan={2} className="sec-h">D E S T I N A T Á R I O</td></tr>
                  <tr><td className="lbl">NOME:</td><td>{empresa.nome}</td><td className="lbl">NOME:</td><td>{nomeDest}</td></tr>
                  <tr><td className="lbl">ENDEREÇO:</td><td>{empresa.endereco}</td><td className="lbl">ENDEREÇO:</td><td>{enderecoDest}</td></tr>
                  <tr><td className="lbl">CIDADE:</td><td>{empresa.cidade}</td><td className="lbl">CIDADE:</td><td>{destino.cidade}</td></tr>
                  <tr><td className="lbl">UF:</td><td>{empresa.uf}</td><td className="lbl">UF:</td><td>{destino.uf}</td></tr>
                  <tr><td className="lbl">CEP:</td><td>{empresa.cep}</td><td className="lbl">CEP:</td><td>{destino.cep}</td></tr>
                  <tr><td className="lbl">CPF/CNPJ:</td><td>{empresa.cnpj}</td><td className="lbl">CPF/CNPJ:</td><td>{doc}</td></tr>
                </tbody>
              </table>
              <table className="itens" style={{ marginTop: 8 }}>
                <thead>
                  <tr><td colSpan={4} className="sec-h">I D E N T I F I C A Ç Ã O &nbsp; D O S &nbsp; B E N S</td></tr>
                  <tr><td style={{ width: "8%", fontWeight: "bold" }}>ITEM</td><td style={{ fontWeight: "bold" }}>CONTEÚDO</td>
                    <td style={{ width: "14%", fontWeight: "bold" }} className="num">QUANT.</td><td style={{ width: "20%", fontWeight: "bold" }} className="num">VALOR (R$)</td></tr>
                </thead>
                <tbody>
                  {linhas.map((l, k) => (
                    <tr key={k}>
                      <td>{k + 1}</td>
                      <td>{l.nome}</td>
                      <td className="num">{l.quantidade}</td>
                      <td className="num">{valores[k].trim() ? brl(l.quantidade * num(valores[k])) : ""}</td>
                    </tr>
                  ))}
                  {linhas.length === 0 && <tr><td colSpan={4}>Sem itens.</td></tr>}
                  <tr><td colSpan={2} className="tot">TOTAIS</td><td className="num tot">{totQtd}</td><td className="num tot">{brl(totVal)}</td></tr>
                  <tr><td colSpan={2} className="tot">PESO TOTAL (kg)</td><td colSpan={2} className="num">{kg(peso)} Kg</td></tr>
                </tbody>
              </table>
              <div className="fim">
              <table style={{ marginTop: 8 }}>
                <tbody>
                  <tr><td className="sec-h">D E C L A R A Ç Ã O</td></tr>
                  <tr><td className="decl">Declaro que não me enquadro no conceito de contribuinte previsto no art. 4º da Lei Complementar nº 87/1996, uma vez que não realizo, com habitualidade ou em volume que caracterize intuito comercial, operações de circulação de mercadoria, ainda que se iniciem no exterior, ou estou dispensado da emissão da nota fiscal por força da legislação tributária vigente, responsabilizando-me, nos termos da lei e a quem de direito, por informações inverídicas. Declaro ainda que não estou postando conteúdo inflamável, explosivo, causador de combustão espontânea, tóxico, corrosivo, gás ou qualquer outro conteúdo que constitua perigo, conforme o art. 13 da Lei Postal nº 6.538/78.</td></tr>
                  <tr><td className="decl" style={{ paddingTop: 10 }}>{cidade}, {Number(dia)} de {MESES[Number(mes) - 1] ?? ""} de {ano}</td></tr>
                  <tr><td className="sign" style={{ textAlign: "right", verticalAlign: "bottom" }}>Assinatura do Declarante/Remetente ______________________________</td></tr>
                  <tr><td className="obs"><b>OBSERVAÇÃO:</b> Constitui crime contra a ordem tributária suprimir ou reduzir tributo, ou contribuição social e qualquer acessório (Lei 8.137/90 Art. 1º, V).</td></tr>
                </tbody>
              </table>
              <div className="etiq">
                <table><tbody>
                  <tr><td className="tt">DESTINATÁRIO</td></tr>
                  <tr><td><span className="el">NOME:</span> {nomeDest}</td></tr>
                  <tr><td><span className="el">ENDEREÇO:</span> {enderecoDest}</td></tr>
                  <tr><td><span className="el">CIDADE:</span> {destino.cidade} {destino.uf}</td></tr>
                  <tr><td><span className="el">CEP:</span> {destino.cep}</td></tr>
                </tbody></table>
              </div>
              <div className="etiq">
                <table><tbody>
                  <tr><td className="tt">REMETENTE</td></tr>
                  <tr><td><span className="el">NOME:</span> {empresa.nome}</td></tr>
                  <tr><td><span className="el">ENDEREÇO:</span> {empresa.endereco}</td></tr>
                  <tr><td><span className="el">CIDADE:</span> {empresa.cidade} {empresa.uf}</td></tr>
                  <tr><td><span className="el">CEP:</span> {empresa.cep}</td></tr>
                </tbody></table>
              </div>
              </div>
            </div>
      </div>
    </div>
  );
}

// Edita os dados de envio da solicitação (atualizar_dados_envio): endereço e CPF/CNPJ do destinatário.
function EditarEnvio({ id, destino, fechar }: { id: number; destino: DestinoDC; fechar: () => void }) {
  const router = useRouter();
  const [v, setV] = useState<Record<string, string>>({
    envio_remetente: destino.ac ?? "", envio_cep: destino.cep ?? "", envio_rua: destino.rua ?? "", envio_numero: destino.numero ?? "",
    envio_complemento: destino.complemento ?? "", envio_bairro: destino.bairro ?? "", envio_cidade: destino.cidade ?? "", envio_uf: destino.uf ?? "",
    destinatario_documento: destino.documento ?? "",
  });
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState("");
  const cep = useCep((novo, anterior) => setV((x) => mesclarEnvio(x, novo, anterior)));
  const campos: [string, string, string][] = [["envio_remetente", "Remetente (quem recebe)", "sm:col-span-2"], ["envio_cep", "CEP", ""], ["envio_uf", "UF", ""],
    ["envio_rua", "Rua", "sm:col-span-2"], ["envio_numero", "Número", ""], ["envio_complemento", "Complemento", ""],
    ["envio_bairro", "Bairro", "sm:col-span-2"], ["envio_cidade", "Cidade", "sm:col-span-2"], ["destinatario_documento", "CPF/CNPJ do destinatário", "sm:col-span-2"]];
  return (
    <form className="grid gap-2 rounded border border-slate-200 p-2 sm:grid-cols-4" onSubmit={async (e) => {
      e.preventDefault();
      if (ocupado) return;
      setOcupado(true); setErro("");
      const { error } = await rpcSeguro("atualizar_dados_envio", { p_solicitacao: id, p: v });
      setOcupado(false);
      if (error) return setErro(error.message);
      fechar();
      router.refresh();
    }}>
      {campos.map(([k, n, c]) => (
        <label key={k} className={`text-xs ${c}`}>{n}
          {k === "envio_cep" && !!cep.dica && <span className={`ml-2 text-xs ${cep.buscando ? "text-slate-500" : "text-amber-700"}`} aria-live="polite">{cep.dica}</span>}
          <input className="campo" value={v[k]} maxLength={k === "envio_uf" ? 2 : undefined}
            ref={k === "envio_numero" ? cep.numeroRef : undefined} inputMode={k === "envio_cep" ? "numeric" : undefined}
            onBlur={k === "envio_cep" ? () => void cep.consultar(v.envio_cep) : undefined}
            onChange={(e) => setV({ ...v, [k]: k === "envio_uf" ? e.target.value.toUpperCase() : k === "envio_cep" ? cep.mudou(e.target.value) : e.target.value })} />
        </label>
      ))}
      <div className="flex items-center gap-2 sm:col-span-4">
        <button className="btn" disabled={ocupado}>{ocupado ? "Salvando..." : "Salvar dados de envio"}</button>
        <button type="button" className="btn-sec" onClick={fechar}>Fechar</button>
        {erro && <span className="text-xs text-marca-700">{erro}</span>}
      </div>
    </form>
  );
}

// Layout do documento (modelo do usuário: .doc, .etiq e @media print). Na impressão, só o documento aparece.
const CSS = `
.dc-print{background:#fff;padding:8px 0}
.doc{width:190mm;max-width:100%;margin:0 auto 24px;font-family:Arial,Helvetica,sans-serif;font-size:11px;color:#000;background:#fff}
.doc table{width:100%;border-collapse:collapse;border:1.2px solid #1f4e79}
.doc td{border:1px solid #1f4e79;padding:3px 5px;vertical-align:top;word-break:break-word}
.doc .title{text-align:center;font-weight:bold;font-size:14px;padding:8px}
.doc .sec-h{text-align:center;font-weight:bold;letter-spacing:2px;background:#e8eef6;padding:4px}
.doc .lbl{font-weight:bold;color:#1f4e79;font-size:9px;white-space:nowrap;width:16%}
.doc .tot{background:#d9d9d9;font-weight:bold;text-align:right}
.doc .decl{text-align:justify;font-size:10px;line-height:1.4;padding:8px}
.doc .sign{height:42px}
.doc .obs{font-size:9px;padding:5px}
.doc .num{text-align:right}
.doc .etiq{margin-top:26px;width:100%}
.doc .etiq table{border:1.5px solid #1f4e79}
.doc .etiq td{padding:5px 7px;font-size:12px}
.doc .etiq .tt{text-align:center;font-weight:bold;font-size:14px;background:#e8eef6}
.doc .etiq .el{font-weight:bold;color:#1f4e79;font-size:10px}
.doc .itens thead{display:table-header-group}
.doc .itens tr{page-break-inside:avoid;break-inside:avoid}
@media print{
  @page{size:A4;margin:10mm}
  body{background:#fff!important}
  body *{visibility:hidden}
  .dc-print,.dc-print *{visibility:visible}
  .dc-print{position:absolute;left:0;top:0;width:100%;padding:0}
  .no-print{display:none!important}
  .doc{margin:0 auto}
  .doc .itens thead{display:table-header-group}
  .doc .fim{page-break-inside:avoid;break-inside:avoid}
}
`;
