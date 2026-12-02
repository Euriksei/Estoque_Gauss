// Mudança de etapa de uma solicitação: o modal aberto fecha (com a animação de saída) e a lista mostra um aviso curto.
// Componentes de ação chamam avisarEtapa(texto); CardVisualizacao e AvisoEtapa escutam o evento.
export const EVENTO_ETAPA = "solicitacao:etapa";
export const DURACAO_SAIDA = 200; // um pouco acima da animação de saída do modal (180 ms)
export function avisarEtapa(texto: string) {
  if (typeof window !== "undefined") window.dispatchEvent(new CustomEvent(EVENTO_ETAPA, { detail: texto }));
}
// Avisa, espera o modal fechar e só então atualiza a lista (o card pode mudar de seção).
const CHAVE_AVISO = "solicitacoes:aviso";
// Aviso para a próxima tela (ex.: salvou a edição e voltou para a lista).
export function avisarDepois(texto: string) { try { sessionStorage.setItem(CHAVE_AVISO, texto); } catch { /* sem storage */ } }
export function lerAvisoGuardado() { try { const t = sessionStorage.getItem(CHAVE_AVISO); if (t) sessionStorage.removeItem(CHAVE_AVISO); return t; } catch { return null; } }
export function avisarEAtualizar(texto: string, atualizar: () => void) {
  avisarEtapa(texto);
  setTimeout(atualizar, DURACAO_SAIDA);
}
