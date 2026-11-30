// Mudança de etapa de uma solicitação: o modal aberto fecha (com a animação de saída) e a lista mostra um aviso curto.
// Componentes de ação chamam avisarEtapa(texto); CardVisualizacao e AvisoEtapa escutam o evento.
export const EVENTO_ETAPA = "solicitacao:etapa";
export const DURACAO_SAIDA = 200; // um pouco acima da animação de saída do modal (180 ms)
export function avisarEtapa(texto: string) {
  if (typeof window !== "undefined") window.dispatchEvent(new CustomEvent(EVENTO_ETAPA, { detail: texto }));
}
// Avisa, espera o modal fechar e só então atualiza a lista (o card pode mudar de seção).
export function avisarEAtualizar(texto: string, atualizar: () => void) {
  avisarEtapa(texto);
  setTimeout(atualizar, DURACAO_SAIDA);
}
