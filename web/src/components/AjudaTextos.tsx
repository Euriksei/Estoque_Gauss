// Textos revisados da ajuda "?" de cada tela (módulo de servidor: as páginas passam como children do <Ajuda>).
export const AJUDA = {
  registrar: (
    <p>Use esta tela para registrar movimentações que não vieram de uma solicitação: entradas de material, devoluções, envio para o estoque do técnico, descarte e ajustes de inventário. Cada registro fica no Histórico com o seu nome, a data e a hora.</p>
  ),
  solicitacoes: (
    <>
      <p>Pedidos de separação de material para envio ao cliente ou para retirada pelo técnico na base.</p>
      <ol className="list-decimal space-y-1 pl-5">
        <li><strong>Pendente:</strong> a solicitação aguarda a equipe de estoque aceitar. Quem aceita vira o responsável. Qualquer operador pode assumir ou trocar o responsável clicando no nome dele.</li>
        <li><strong>Em compra:</strong> se faltar algum item no estoque, a solicitação espera a quantidade entrar. Só o administrador pode aceitá-la antes disso.</li>
        <li><strong>Em produção:</strong> o responsável separa o material dentro do SLA (até 20 itens: 1 dia útil; acima de 20: 2 dias úteis).</li>
        <li><strong>Envio ao cliente:</strong>
          <ul className="mt-1 list-disc space-y-1 pl-5">
            <li>Ao terminar a separação, o responsável clica em <strong>Separação concluída</strong> e a solicitação vai para <strong>Aguardando NF</strong>.</li>
            <li>Em Aguardando NF, baixe a <strong>Declaração de conteúdo</strong> pelo botão da solicitação.</li>
            <li>O líder de estoque (ou o administrador) clica em <strong>Concluir envio</strong>, anexa a nota fiscal, informa o número da NF e o código de rastreio. Só então o material sai do estoque e a solicitação é concluída.</li>
            <li>Em Aguardando NF, o líder marca &apos;NF solicitada&apos; quando já pediu a nota, para separar o que ainda falta pedir.</li>
            <li>Toda solicitação de envio precisa do endereço de entrega; se foi criada com &apos;Endereço ainda não definido&apos;, ele é pedido na conclusão.</li>
            <li>Ao concluir a separação, a solicitação passa para o líder de estoque.</li>
          </ul>
        </li>
        <li><strong>Retirada pelo técnico:</strong> o responsável marca os itens e clica em <strong>Separação concluída</strong>; a solicitação vai para <strong>Aguardando retirada</strong> e passa para o líder de estoque. Quando o técnico vier buscar, o líder (ou o administrador) clica em <strong>Confirmar retirada</strong> e só então o material sai do estoque.</li>
      </ol>
      <p><strong>Encerrar parcialmente:</strong> se só parte dos itens estiver pronta, marque esses itens e clique em <strong>Encerrar parcialmente</strong>. Eles seguem pelas etapas normais e só eles saem do estoque. A solicitação fica em <strong>Encerradas parcialmente</strong> até alguém clicar em <strong>Retomar restante</strong> para enviar o resto.</p>
      <p><strong>Voltar etapa:</strong> o líder, o administrador ou o responsável pode devolver a solicitação para a etapa anterior, com um motivo.</p>
      <p><strong>Cancelar:</strong> só o responsável ou o administrador (antes de alguém aceitar, só o administrador).</p>
    </>
  ),
  chips: (
    <>
    <p>Módulos de telemetria (chip M2M), MDVR e DashCAM (chip Voz e Dados) têm o estoque separado por chip. Os chips avulsos são itens normais de estoque (entrada e descarte em Registrar).</p>
    <ul className="list-disc space-y-1 pl-5">
      <li><strong>Trocar chip:</strong> escolha um módulo e o chip novo que ele vai receber. O chip retirado volta para o estoque de chips avulsos ou, se você confirmar que ele não comunica mais, vai para descarte.</li>
      <li><strong>Trocar chips entre equipamentos:</strong> o equipamento A fica com o chip do B, e o B fica com o chip do A. Use quando dois equipamentos trocarem de chip entre si.</li>
    </ul>
    </>
  ),
  dedicados: (
    <p>Itens reservados para um cliente ficam fora do estoque livre. Aqui você acompanha onde está cada um, do estoque até a entrega. Depois de dedicado, o item só se movimenta por esta tela, e vai sempre o dedicado inteiro da unidade naquele local.</p>
  ),
};
