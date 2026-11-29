// Textos revisados da ajuda "?" de cada tela (módulo de servidor: as páginas passam como children do <Ajuda>).
export const AJUDA = {
  registrar: (
    <p>Use esta tela para registrar movimentações que não vieram de uma solicitação: entradas de material, devoluções, envio para o estoque do técnico, descarte e ajustes de inventário. Cada registro fica no Histórico com o seu nome, a data e a hora.</p>
  ),
  solicitacoes: (
    <>
      <p>Pedidos de separação de material, para envio ao cliente ou para retirada pelo técnico na base.</p>
      <ol className="list-decimal space-y-1 pl-5">
        <li><strong>Pendente:</strong> a solicitação aguarda a equipe de estoque aceitar. Quem aceita vira o responsável.</li>
        <li><strong>Em preparação:</strong> com os itens em estoque, o material é separado dentro do SLA: até 20 itens, 1 dia útil; acima de 20 itens, 2 dias úteis.</li>
        <li><strong>Em compra:</strong> se faltar algum item, a solicitação aguarda até a quantidade entrar no estoque. Depois disso ela pode ser aceita normalmente.</li>
        <li><strong>Encerramento:</strong>
          <ul className="mt-1 list-disc space-y-1 pl-5">
            <li><strong>Envio:</strong> o responsável envia o material, informa o código de rastreio e encerra a solicitação. Toda solicitação de envio precisa ter o endereço de entrega.</li>
            <li><strong>Retirada pelo técnico:</strong> a solicitação só é encerrada quando o técnico retira o material.</li>
          </ul>
        </li>
      </ol>
    </>
  ),
  chips: (
    <ul className="list-disc space-y-1 pl-5">
      <li><strong>Trocar chip:</strong> escolha um módulo e o chip novo que ele vai receber. O chip retirado volta para o estoque de chips avulsos ou, se você confirmar que ele não comunica mais, vai para descarte.</li>
      <li><strong>Trocar chips entre equipamentos:</strong> o equipamento A fica com o chip do B, e o B fica com o chip do A. Use quando dois equipamentos trocarem de chip entre si.</li>
    </ul>
  ),
};
