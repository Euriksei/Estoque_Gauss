// Textos revisados da ajuda "?" de cada tela (módulo de servidor: as páginas passam como children do <Ajuda>).
export const AJUDA = {
  registrar: (
    <p>Use esta tela para registrar movimentações que não vieram de uma solicitação: entradas de material, devoluções, envio para o estoque do técnico, descarte e ajustes de inventário. Cada registro fica no Histórico com o seu nome, a data e a hora.</p>
  ),
  // Solicitações: em páginas (o componente Ajuda mostra uma por vez).
  solicitacoes: [
    <>
      <h3 className="font-semibold text-marinho-900">Tipos e criação</h3>
      <p>Pedidos de separação de material para envio ao cliente (<strong>Envio</strong>), para retirada pelo técnico na base (<strong>Retirada</strong>) ou, quando ainda não se sabe qual dos dois, só a separação (<strong>Separação</strong>).</p>
      <ul className="list-disc space-y-1 pl-5">
        <li><strong>Pendentes:</strong> a solicitação aguarda a equipe de estoque aceitar. Quem aceita vira o responsável. Qualquer operador pode assumir ou trocar o responsável clicando no nome dele.</li>
        <li><strong>Em compra:</strong> se faltar algum item no estoque, a solicitação fica nesta etapa e volta sozinha para Pendentes quando tudo tiver estoque. O administrador, o líder de estoque ou o operador pode aceitá-la antes: separe o que tem (os itens sem estoque aparecem com o aviso &apos;sem estoque&apos;) e use <strong>Encerrar parcialmente</strong>.</li>
        <li>Enquanto ninguém aceitou, quem abriu (ou o administrador) pode editar a solicitação.</li>
        <li>O administrador pode editar uma solicitação em produção, informando o motivo; fica registrado no trajeto.</li>
        <li>Antes de gravar, uma tela de confirmação mostra tudo; marque &quot;Conferi o número do chamado&quot; para liberar o envio. Um chamado só pode estar em uma solicitação (a cancelada libera).</li>
        <li>Sem data combinada, marque &quot;Prazo não definido&quot;: o prazo fica em branco e não conta atraso (o SLA da separação continua valendo).</li>
        <li>Toda solicitação de envio precisa do endereço de entrega; se foi criada com &apos;Endereço ainda não definido&apos;, ele é pedido na conclusão.</li>
      </ul>
    </>,
    <>
      <h3 className="font-semibold text-marinho-900">Produção e separação</h3>
      <ul className="list-disc space-y-1 pl-5">
        <li><strong>Em produção:</strong> o responsável separa o material dentro do SLA (até 20 itens: 1 dia útil; acima de 20: 2 dias úteis), marcando cada item no checklist.</li>
        <li><strong>Separação concluída:</strong> com todos os itens marcados, o responsável conclui. O Envio vai para <strong>Aguardando NF</strong>, a Retirada para <strong>Aguardando retirada</strong>, e a solicitação passa para o líder de estoque.</li>
        <li><strong>Encerrar parcialmente:</strong> se só parte dos itens estiver pronta, marque esses itens e clique em <strong>Encerrar parcialmente</strong>. Eles seguem pelas etapas normais e só eles saem do estoque. A solicitação fica em <strong>Encerradas parcialmente</strong> até alguém clicar em <strong>Retomar restante</strong> para enviar o resto.</li>
        <li><strong>Trocar por equivalente:</strong> na produção, o estoque pode trocar um item por outro equivalente (outra case, outro carregador, Pro5 ↔ FMC650). O sistema guarda o que foi pedido e o que foi enviado. Se o item tem kit, o kit troca junto: o que sai aparece riscado (&quot;removido na troca&quot;) e o que entra ganha o selo &quot;kit da troca&quot; e precisa ser marcado no checklist.</li>
        <li><strong>Separação:</strong> o responsável separa e clica em <strong>Separação concluída</strong>; a solicitação vai para <strong>Separados</strong> e nada sai do estoque. Depois o agendamento, o ServiceDesk, o líder ou o administrador clica em <strong>Definir destino</strong>: <strong>Retirada</strong> (técnico e dia) leva para Aguardando retirada; <strong>Envio</strong> (endereço) leva para Aguardando NF. Daí em diante segue como uma Retirada ou um Envio.</li>
      </ul>
    </>,
    <>
      <h3 className="font-semibold text-marinho-900">Etapas finais</h3>
      <ul className="list-disc space-y-1 pl-5">
        <li><strong>Aguardando NF:</strong> baixe a <strong>Declaração de conteúdo</strong> pelo botão da solicitação. O líder marca &apos;NF solicitada&apos; quando já pediu a nota, para separar o que ainda falta pedir. Depois o líder de estoque (ou o administrador) clica em <strong>Enviar para transporte</strong>, informa o código de rastreio e, se já tiver, anexa a nota fiscal e o número da NF (por enquanto a NF é opcional). Só então o material sai do estoque e a solicitação vai para <strong>Em transporte</strong>.</li>
        <li><strong>Em transporte:</strong> serve para acompanhar o que já foi despachado pelo correio. O card mostra a NF, a data de envio e o código de rastreio (com link para o rastreamento dos Correios). Quando chegar, o líder de estoque (ou o administrador) clica em <strong>Concluir transporte</strong>, com uma observação opcional (ex.: &apos;entregue&apos;), e a solicitação vai para Concluídas (ou Encerradas parcialmente, se o envio foi parcial). O estoque já saiu no Enviar para transporte: aqui não dá para voltar etapa, editar nem cancelar.</li>
        <li><strong>Aguardando retirada:</strong> quando o técnico vier buscar, o líder (ou o administrador) clica em <strong>Confirmar retirada</strong> e só então o material sai do estoque.</li>
        <li><strong>Voltar etapa:</strong> o líder, o administrador ou o responsável pode devolver a solicitação para a etapa anterior, com um motivo. Numa Separação com o destino errado, volta para Separados.</li>
        <li><strong>Cancelar:</strong> só o responsável ou o administrador (antes de alguém aceitar, só o administrador). Numa encerrada parcialmente, cancela só o restante.</li>
        <li><strong>Retomar restante:</strong> numa encerrada parcialmente, volta para Em produção com os itens que faltam.</li>
      </ul>
    </>,
  ],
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
