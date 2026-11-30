// Mensagem de erro: fica na tela até a pessoa corrigir (novo envio) ou fechar no X.
export function MsgErro({ texto, fechar }: { texto: string; fechar: () => void }) {
  return (
    <p role="alert" className="flex items-start gap-2 text-sm text-marca-700">
      <span className="grow">{texto}</span>
      <button type="button" onClick={fechar} aria-label="Fechar mensagem" className="px-1 leading-none text-marca-700 hover:text-marca-600">✕</button>
    </p>
  );
}
