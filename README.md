# Estoque Gauss

Sistema web para controlar a **entrada e a saída de equipamentos e insumos** da empresa, por quantidade, com níveis de acesso por perfil. Hoje o estoque é um só, **Nova Lima**. O estoque de São Bernardo foi desativado. Todo movimento fica registrado e auditável.

## O que o sistema faz

- **Saldo por item e chip.** O saldo nunca é digitado: ele é calculado a partir das movimentações e nunca pode ficar negativo.
- **Registrar** movimentações fora de solicitações:
  - entrada por compra;
  - devolução de cliente;
  - saída para cliente;
  - envio para o estoque do técnico;
  - consumo interno ou teste;
  - descarte e ajuste de inventário, os dois com justificativa.
- **Solicitações** do agendamento, de dois tipos: **Envio de dispositivo** ou **Separação para retirada** pelo técnico na base. Elas passam por Pendente, Em compra (se faltar item), Em preparação (com SLA) e Encerrada. Cada solicitação tem responsável, número do chamado (HW) e busca.
- **Modo de envio**: **Correios** ou **Retirada pelo técnico**. Os registros antigos com Sedex, Retirada ou Transportadora continuam legíveis no Histórico.
- **Kits**: os itens com kit trazem os periféricos.
  - Em geral, "Kit completo" vem marcado. Para enviar o kit incompleto, desmarque e marque só o que vai.
  - No **tablet** não existe kit completo. É obrigatório escolher o **Suporte** (Suporte Tablet, Ventosa ou Nenhum) e a **Case** (4 pinos, 10 pinos, Tipo C ou Nenhuma).
  - A case de 4 pinos traz o plug de 4 pinos e o Carregador 4 Vias. A de 10 pinos traz o plug de 10 pinos e o Carregador 10 Vias (Roboflex). A Tipo C não traz nada.
- **Chips**: módulos de telemetria (chip **M2M**) e MDVR 3404/5404 e DashCAM (chip **Voz e Dados**) têm o saldo separado por chip: S/ Chip, Vivo, Claro e Arqia. O chip é obrigatório em toda movimentação desses itens.
- **Itens dedicados a um cliente**: o item fica reservado para uma unidade de cliente, fora do estoque livre, e é acompanhado na tela **Dedicados**.
- **Histórico** com filtro por data e **trajeto completo** de cada operação: quem abriu, aceitou, trocou o responsável, movimentou e finalizou, com dia e hora.
- **Ajuda "?"** nas telas Registrar, Solicitações e Chips.
- **Alerta de estoque mínimo** na tela Estoque.
- **Auditoria**: nada é apagado. As correções são estornos, feitos só pelo administrador, e ficam registradas.

## Perfis de acesso

| Ação | Administrador | Operador de estoque | Técnico | Consulta | Agendamento |
|---|:-:|:-:|:-:|:-:|:-:|
| Ver estoque, solicitações, dedicados e histórico | ✓ | ✓ | | ✓ | ✓ |
| Registrar movimentações (Registrar e Chips) | ✓ | ✓ | | | |
| Criar solicitação | ✓ | | | | ✓ |
| Aceitar (vira responsável) e encerrar solicitação | ✓ | ✓ | | | |
| Trocar o responsável de uma solicitação | ✓ | | | | |
| Cancelar solicitação | ✓ | ✓ | | | ✓ (só a que criou, antes de ser aceita) |
| Cadastros (itens, kits, clientes, técnicos, mínimos) e usuários | ✓ | | | | |
| Estornar movimentação | ✓ | | | | |

Essas regras são garantidas no banco de dados, não só nas telas.

### O que cada acesso faz, em palavras

- **Administrador**: tudo. Ele também troca o responsável de uma solicitação, estorna, cadastra e libera o acesso das pessoas.
- **Operador de estoque**: registra as movimentações e cuida das solicitações. Quem aceita uma solicitação vira o **responsável** por ela. Na tela Solicitações, as que são dele aparecem destacadas com "Você é o responsável", e o atalho **Só as minhas** filtra só essas.
- **Agendamento**: cria as solicitações e acompanha o andamento. Pode cancelar as que criou enquanto ninguém aceitou.
- **Consulta**: só olha, sem nenhum botão de ação.
- **Técnico**: por enquanto **não tem telas**. Ao entrar, vê o aviso "Seu perfil não tem telas no sistema". O técnico continua existindo como cadastro, para receber material no carro e retirar solicitações.

Quem se cadastra entra **sem acesso**, até um administrador escolher o perfil e marcar "Ativo" em Usuários. O cadastro não precisa de confirmação por e-mail.

### Senha

- **Esqueci minha senha**: na tela de login, clique em "Esqueci minha senha" e informe o e-mail. Chega um link para criar uma nova senha. O serviço de e-mail grátis envia poucos e-mails por hora. Se aparecer o aviso de limite, espere alguns minutos.
- **Trocar senha**: logado, clique na **engrenagem** no topo e escolha **Mudar senha**.

### Termos usados no sistema

- **Livre**: saldo que pode sair para qualquer cliente. **Dedicado**: saldo reservado para um cliente/unidade, fora do livre.
- **Responsável**: quem aceitou a solicitação. Só o administrador pode trocar.
- **SLA**: prazo de preparação. Até 20 itens, contando o kit, é 1 dia útil. Acima de 20, são 2 dias úteis.
- **Em compra**: a solicitação tem item sem saldo. Ela só pode ser aceita depois que o item entrar no estoque.
- **Estoque do técnico**: o carro do técnico. Tem saldo próprio.

## Telas

| Tela | Para que serve | Quem vê |
|---|---|---|
| Estoque | saldo livre por item, com as colunas de chip. A coluna do item e o cabeçalho ficam fixos ao rolar. Tem filtros, alerta de mínimo e, abaixo, o **Estoque dedicado** por cliente/unidade | todos, menos o técnico |
| Registrar | movimentações fora de solicitações | administrador e operador |
| Solicitações | envio de dispositivo e separação para retirada. Seções retráteis: Pendentes, Em produção, Concluídas e Canceladas. Busca por chamado, nº ou cliente | todos, menos o técnico (criar: agendamento e administrador) |
| Dedicados | onde está cada item dedicado. **Enviar tudo ao cliente** | todos, menos o técnico |
| Chips | trocar chip e trocar chips entre equipamentos | administrador e operador |
| Histórico | todas as movimentações por data, com o trajeto de cada operação. Estorno pelo administrador | todos, menos o técnico |
| Cadastros | itens, kits, clientes, técnicos e estoque mínimo | administrador |
| Usuários | liberar pessoas e escolher o perfil | administrador |

## Como usar no dia a dia

1. **Entrar**: use o e-mail e a senha. Quem ainda não tem conta usa "Primeiro acesso" e espera um administrador liberar.
2. **Estoque**: veja o saldo livre por item e chip. Filtre por categoria ou busque um item. Os itens abaixo do mínimo aparecem em destaque. O dedicado aparece separado, em **Estoque dedicado**.
3. **Registrar**:
   - Escolha o tipo e a data, que nunca pode ser futura.
   - Adicione os itens. Cada item é um card que fica **verde** quando está completo e **amarelo** quando falta saldo. O chip é obrigatório nos módulos, MDVR e DashCAM.
   - Na saída e na devolução, informe o cliente/unidade e o modo: **Correios**, com rastreio, ou **Retirada pelo técnico**.
   - No **envio para estoque técnico**, o material entra no carro do técnico na hora.
   - **Cancelar** limpa o formulário sem gravar.
4. **Solicitações**: clique em **Nova solicitação** e preencha nesta ordem:
   1. o tipo;
   2. o cliente/unidade e a **Finalidade** (Mobilização ou Manutenção);
   3. o **link do chamado** do Jira;
   4. os **itens**: use **+ Adicionar item**. Cada item é um card verde quando completo e amarelo quando está sem estoque;
   5. **Envio de dispositivo**: preencha os **Dados de envio**, ou marque **Endereço ainda não definido**. **Separação para retirada**: escolha o técnico, ou **Técnico sem cadastro** com o nome;
   6. o **prazo**;
   7. a observação.

   **Enviar** mostra o **resumo** com o SLA ao lado, e **Confirmar** grava a solicitação.

   **Andamento:**
   - **Pendente**: espera a equipe de estoque aceitar. Quem aceita vira o responsável.
   - **Em compra**: falta item. O botão Aceitar fica bloqueado até o saldo chegar, e então libera sozinho.
   - **Em produção**: o material é separado dentro do SLA.
   - **Encerramento do envio**: **Enviar e encerrar**, com o **código de rastreio** obrigatório. Se o endereço estava "não definido", ele é pedido nessa hora.
   - **Encerramento da retirada**: **Registrar retirada** quando o técnico pega o material. Com técnico cadastrado, o material entra no carro dele. Sem cadastro, sai para o cliente com o nome do técnico.

   **No card:**
   - o número do chamado aparece em destaque (**# HW-0123**), com os botões para abrir e para copiar;
   - o selo mostra se é **Envio** ou **Retirada**;
   - a busca no topo acha a solicitação pelo chamado ("123", "HW-0123"), pelo nº ou pelo cliente.

   **Mais antigas:** as Concluídas e as Canceladas mostram as últimas 30. As mais antigas ficam no Histórico.
5. **Dedicados**: acompanhe cada item reservado, do estoque até a entrega. **Enviar tudo ao cliente** registra a saída do dedicado inteiro do cliente.
6. **Chips**: os dois blocos ficam fechados até você clicar.
   - **Trocar chip**: escolha o módulo, o chip atual e o chip que ele vai receber. O chip retirado volta para os chips avulsos ou, se não comunica mais, vai para descarte com o motivo.
   - **Trocar chips entre equipamentos**: escolha o Equipamento A e o Equipamento B. A tela mostra o chip de cada um e a prévia "Depois da troca": A fica com o chip de B, e B fica com o chip de A.
7. **Histórico**:
   - Filtre por data (Hoje, 7 dias, 30 dias, Este mês ou Personalizado), por busca, por tipo e por usuário. A lista é agrupada por dia e carrega de 50 em 50.
   - **Ver trajeto** abre a linha do tempo da operação: aberta, em compra, aceita, troca de responsável, movimentos, finalizada ou cancelada, com quem fez, o dia e a hora. Quando quem finalizou não é o responsável, isso aparece em destaque.
   - O administrador pode estornar uma movimentação, informando o motivo.

### Para o administrador

- **Usuários**: quem se cadastra entra inativo. Escolha o perfil e marque "Ativo". O campo de estoque está escondido por enquanto, porque só existe Nova Lima.
- **Cadastros**: clientes e unidades, técnicos (CLT ou PJ, com ou sem login), itens e estoque mínimo. Em **Kit dos itens**, defina os periféricos de cada item: quantidade, opcional e grupo de escolha única. Os tablets têm a escolha obrigatória de suporte e case.
- **Responsável**: em qualquer solicitação pendente, em compra ou em produção, use **Trocar responsável**. A troca fica registrada no trajeto.
- **Ver como**: na engrenagem, escolha **Ver como** e um perfil. O app recarrega com os menus e as permissões reais desse perfil, e uma faixa amarela mostra o modo. **Voltar a administrador** sai dele.
- O **primeiro cadastro** do sistema vira administrador automaticamente.

## Estrutura do repositório

```
docs/        modelo de dados e catálogo de itens (77 itens em 14 categorias)
supabase/    banco de dados completo (um arquivo só, com os dados iniciais) e testes
web/         aplicativo web (Next.js 14 + Tailwind + Supabase)
testes-tela/ testes automáticos de tela (navegador), com banco e API locais de teste
```

O app lê pelas tabelas e views (protegidas por perfil) e **grava só pelas funções do banco** (por exemplo `registrar_movimentacao`, `criar_solicitacao`, `aceitar_solicitacao`, `atender_solicitacao`, `cancelar_solicitacao`, `definir_responsavel`, `trocar_chip`, `estornar_movimentacao`). Elas checam perfil e local, travam o local contra uso simultâneo e desfazem tudo se algum saldo ficar negativo.

Mais detalhes do modelo estão em [`docs/modelo-de-dados.md`](docs/modelo-de-dados.md).

## Instalação (para quem vai rodar ou mexer no sistema)

Você precisa de Node.js 18 ou mais novo, Git e um projeto no [Supabase](https://supabase.com).

### 1. Banco de dados

No Supabase, abra o **SQL Editor**, copie **todo o conteúdo** do arquivo `supabase/banco_completo.sql` (não o nome do arquivo) e rode uma vez. Ele cria tabelas, segurança, funções e o catálogo inicial de itens. **Se o seu banco já existe**, rode em vez disso os arquivos de atualização que ainda não rodou, **nesta ordem**: `supabase/atualizar_solicitacao_producao.sql`, `supabase/atualizar_chips.sql`, `supabase/atualizar_regras_solicitacao.sql`, `supabase/atualizar_catalogo.sql`, `supabase/atualizar_permissoes_funcoes.sql`, `supabase/atualizar_regras_dedicado_datas.sql`, `supabase/atualizar_fluxo_pedidos.sql`, `supabase/atualizar_ver_como.sql` , `supabase/atualizar_finalidade.sql` , `supabase/atualizar_envio_tecnico.sql` , `supabase/atualizar_2026_11_25.sql` , `supabase/atualizar_kits.sql` , `supabase/atualizar_itens_admin.sql` , `supabase/atualizar_clientes_admin.sql` , `supabase/atualizar_planilha_oficial.sql` , `supabase/atualizar_solicitacoes_v2.sql` , `supabase/atualizar_solicitacoes_compra.sql` , `supabase/atualizar_responsavel.sql` , `supabase/atualizar_ajustes4.sql` , `supabase/atualizar_historico.sql` , `supabase/atualizar_ajustes5.sql` , `supabase/atualizar_ajustes6.sql` , `supabase/atualizar_usuario_estoque_auto.sql` , `supabase/atualizar_ajustes7.sql` , `supabase/atualizar_senha_temporaria.sql` , `supabase/atualizar_ajustes8.sql` , `supabase/atualizar_checklist_separacao.sql` , `supabase/atualizar_ajustes9.sql` , `supabase/atualizar_ajustes10.sql` , `supabase/atualizar_ajustes11.sql` , `supabase/atualizar_ajustes12.sql` , `supabase/atualizar_ajustes13.sql` , `supabase/atualizar_ajustes14.sql`, `supabase/atualizar_ajustes15.sql`, `supabase/atualizar_ajustes16.sql`, `supabase/atualizar_ajustes17.sql`, `supabase/atualizar_ajustes18.sql`, `supabase/atualizar_ajustes19.sql` e `supabase/atualizar_ajustes20.sql` (cada um uma vez, sempre nesta ordem; quem cria o banco do zero com o `banco_completo.sql` atual não precisa deles).

Quem já tinha rodado as migrações antigas **não deve rodar este arquivo de novo**: o banco dele já está completo. Mudanças futuras virão como arquivos novos de atualização.

Deve terminar com "Success". Para testes, em Authentication, Providers, Email você pode desligar "Confirm email".

### 2. Aplicativo

```
cd web
npm install
```

Crie o arquivo `web/.env.local` com os dados do seu projeto (Settings, API no Supabase):

```
NEXT_PUBLIC_SUPABASE_URL=https://SEU-PROJETO.supabase.co
NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=sua-chave-publica
```

Use só a chave **pública** (publishable). Nunca coloque a chave secreta (service role) no app nem no repositório. O `.env.local` já está no `.gitignore`.

```
npm run dev
```

Abra http://localhost:3000, clique em "Primeiro acesso" e crie sua conta. Ela será o primeiro administrador.

### 3. E-mail de recuperação de senha

Para o link de "Esqueci minha senha" funcionar, configure no Supabase:

1. **Authentication, URL Configuration**: em *Site URL*, o endereço do sistema (ex.: `https://estoque.suaempresa.com.br`). Em *Redirect URLs*, adicione `https://estoque.suaempresa.com.br/**` e, para testes, `http://localhost:3000/**`.
2. **Authentication, Email Templates, Reset Password**: troque o link do modelo por:

```html
<a href="{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&type=recovery&next=/redefinir-senha">Criar nova senha</a>
```

O link usa o *Site URL*; para testar em `localhost`, coloque temporariamente `http://localhost:3000` no *Site URL*. O servidor de e-mail padrão do Supabase envia poucos e-mails por hora; em produção, configure um SMTP próprio em *Authentication, SMTP Settings*.

### 4. Comandos úteis

| Comando (dentro de `web/`) | Para quê |
|---|---|
| `npm run dev` | rodar em modo de desenvolvimento |
| `npm run build` | gerar a versão de produção |
| `npm run start` | rodar a versão de produção (depois do build) |
| `npm run typecheck` | checar os tipos do TypeScript |

## Testes do banco

`supabase/tests/` tem um cenário que exercita permissões, transferência em duas etapas e registrada direto, envio para estoque técnico, estoque do técnico, itens dedicados, devolução com modo de envio, chips (incluindo troca entre equipamentos), solicitações do agendamento e do administrador e a exclusão/desativação de itens, clientes e unidades. Ele roda num PostgreSQL 15 ou mais novo comum: rode `00_stub_auth.sql` (simula o login do Supabase), `banco_completo.sql` e por fim `01_cenarios.sql`, com `PGCLIENTENCODING=UTF8` (no Windows, sem isso os acentos são gravados errado). Os erros que aparecem no resultado são esperados, cada um marcado "deve falhar".

## Testes de tela

`testes-tela/` tem testes automáticos que abrem o app num navegador e percorrem as telas de cada perfil (entrada com e sem chicote, saída mista, estoque do técnico, solicitações, dedicados, filtros, agendamento e consulta). Eles sobem um banco e uma API **locais de teste**, sem tocar no seu Supabase. Para rodar: `testes-tela/rodar.sh` (precisa de PostgreSQL 15+ e Node; veja o cabeçalho do script). Cada verificação aparece com ✔ ou ✘.

## Problemas comuns

| Sintoma | Causa e solução |
|---|---|
| `npm install` diz que não acha o `package.json` | Você não está na pasta `web`. Rode `cd web` antes. |
| `'next' não é reconhecido` | As dependências não foram instaladas. Rode `npm install` em `web/`. |
| "Your project's URL and Key are required" | Falta o `web/.env.local` ou o nome da variável está errado. Reinicie o `npm run dev` depois de criá-lo. |
| O SQL Editor dá erro de sintaxe em `supabase/banco_completo...` | Foi colado o nome do arquivo. Cole o conteúdo dele. |
| Entro e volto para o login, ou aparece "Aguardando liberação" | A conta ainda não foi liberada, ou não tem linha na tabela de usuários. Peça a um administrador para liberar (o primeiro cadastro vira administrador sozinho). |
| "Saldo insuficiente" | O local não tem a quantidade (livre ou dedicado, conforme a reserva escolhida). Confira o saldo na tela Estoque. |
| "Sem permissão para movimentar este local" | O seu perfil ou os estoques liberados para você não incluem esse local. Peça a um administrador. |

## Segurança

- As regras de acesso são aplicadas no banco (segurança por linha do Supabase) e valem mesmo que alguém chame a API diretamente.
- Quem se cadastra entra sem acesso e inativo, até um administrador liberar.
- Nada de chaves secretas no repositório: só a chave pública vai no app.

## Checklist

Atualizado a cada sessão de trabalho. Marque `[x]` quando concluir e anote a data.

### Feito

- [x] Saldo por local, movimentações, transferências em duas etapas e auditoria com estorno
- [x] Técnicos (CLT/PJ), estoque do técnico e confirmação de recebimento
- [x] Itens dedicados a cliente e tela Dedicados
- [x] Chicote junto com o módulo e chip dos módulos (tela Chips)
- [x] Solicitações com "Em produção" (prazo de 1 dia) e regras por perfil
- [x] Tela de "esqueci minha senha" e troca de senha logado
- [x] Catálogo de itens corrigido (lista enviada em 2026-11-23, 77 itens em 14 categorias): "DVR DashCAM" vira "DashCAM", "DVR Intelbras 3404" e "5404" viram "MDVR Intelbras 3404" e "MDVR Intelbras 5404" (continuam separados) — 2026-11-23
- [x] Tela Estoque mostra cada módulo numa linha, com as colunas Sem chip, Vivo, Claro, Arqia e o total, para todos os perfis que veem estoque — 2026-11-23
- [x] Registrar: tela de movimentação avulsa (ex.: pedido feito de boca). O operador só registra saída do estoque físico dele (ex.: base Nova Lima → só Nova Lima), e o formulário já mostra o saldo disponível por chip e bloqueia quantidade maior que o saldo (ex.: FMC 650 Vivo) — 2026-11-23
- [x] Segurança: funções internas do banco fechadas para usuário logado (`atualizar_permissoes_funcoes.sql`) — 2026-11-23
- [x] Nenhuma data futura em entrada, saída, transferência, solicitação ou chip (o prazo de chegada pode ser futuro) — 2026-11-23
- [x] Meio de envio: juntar "Correios" e "Sedex" numa opção só — 2026-11-23
- [x] Dedicado só nasce por devolução de cliente, recebimento de transferência ou ajuste de inventário (sai da entrada por compra) — 2026-11-23
- [x] Dedicado se movimenta inteiro: todo o saldo dedicado daquela unidade naquele estoque, ou nada — 2026-11-23
- [x] Estoque: saldo dedicado fora da contagem geral, com contagem própria — 2026-11-23
- [x] Cadastros: formulários de "novo" começam fechados e abrem ao clicar em criar/adicionar — 2026-11-23
- [x] Topo: trocar o botão "Senha" por um ícone de engrenagem (Configurações), com "Mudar senha" dentro — 2026-11-23
- [x] Transferências viram pedido: admin/operador pedem, só a origem aceita, prepara e envia, o destino confirma; campo para o chamado (Jira) — 2026-11-23
- [x] Solicitações só pelo agendamento: origem → cliente/unidade, sem campo de dedicado; a origem escolhe o meio ao enviar; botões "Enviar dedicado" e "Retirar dedicado" — 2026-11-23
- [x] Solicitações "Enviar dedicado" e "Retirar dedicado": link do chamado obrigatório (tela e banco) — 2026-11-23
- [x] Atualizações rodadas no Supabase (catálogo, permissões, dedicado/datas, fluxo de pedidos), com backup antes — 2026-11-23
- [x] Admin: em Configurações (engrenagem), "Ver como" outro perfil (operador, técnico, consulta, agendamento) com os mesmos acessos de verdade, escolhendo o estoque fixo (Nova Lima ou SBC), e botão para voltar a administrador — 2026-11-23 (rodado no Supabase)
- [x] Solicitações: campo obrigatório "Finalidade" (Mobilização ou Manutenção), rodado no Supabase — 2026-11-23
- [x] Logo da tela de login e ícone da aba — 2026-11-23
- [x] Clientes do GaussFleet importados no Supabase: 51 clientes / 95 unidades (`supabase/importar_clientes_gaussfleet.sql`, lista em `docs/clientes-gaussfleet.csv`) — 2026-11-25
- [x] Registrar: tipo "Envio para estoque técnico" (técnico e modo de envio obrigatórios; o saldo entra no carro na hora), rodado no Supabase — 2026-11-25
- [x] Registrar: botão "Cancelar" que limpa o formulário sem gravar — 2026-11-25
- [x] Fornecedor removido do sistema (entrada por compra e cadastro de itens), rodado no Supabase — 2026-11-25
- [x] Transferências: botão "Registrar transferência" (envio direto sem pedido, destino confirma), rodado no Supabase — 2026-11-25
- [x] Devolução de cliente: meio de recebimento obrigatório (e técnico, se for por técnico), sem campo dedicado, rodado no Supabase — 2026-11-25
- [x] Kits ("Com kit"): cada periférico em linha própria com caixa e quantidade; opcionais e escolha de case do tablet (plug segue a case); MDVR 3404/5404 renomeados; antenas, chicotes MDVR/DashCAM e acessórios de tablet novos (`atualizar_kits.sql`), rodado no Supabase — 2026-11-25
- [x] Descarte: justificativa obrigatória, rodado no Supabase — 2026-11-25
- [x] Chips: módulos usam M2M; MDVR e DashCAM usam Voz e Dados e passam a ter saldo por chip; troca de chips entre equipamentos (ex.: 5 FMC 650 Vivo ↔ 5 Pro5 Claro), rodado no Supabase — 2026-11-25
- [x] Administrador também cria solicitações, rodado no Supabase — 2026-11-25
- [x] Cadastros: admin adiciona, edita e exclui itens (excluir só sem histórico; com histórico, desativa), rodado no Supabase — 2026-11-25
- [x] Cadastros: admin edita clientes e unidades (renomear, mover unidade de cliente, excluir só sem histórico; com histórico, desativa), rodado no Supabase — 2026-11-25
- [x] Cadastros: lista de clientes com busca, recolhida e alinhada — 2026-11-25
- [x] Testes do banco (01_cenarios.sql) atualizados para as regras atuais, com casos novos — 2026-11-25
- [x] Testes do banco: kits (conteúdo, quem edita, saída com periféricos) — 2026-11-25
- [x] Catálogo e saldo livre de Nova Lima iguais à planilha oficial (Controle_Mensal_Equipamentos_Estoque), por AJUSTE "Inventário oficial", rodado no Supabase — 2026-11-27
- [x] Kit de tablet: escolhe suporte (Tablet ou Ventosa) e case; case 4 pinos leva plug 4 + carregador 4 vias, case 10 pinos leva plug 10 + carregador 10 vias, Tipo C não leva nada — 2026-11-27
- [x] Solicitações v2: tipos Envio de dispositivo e Separação para retirada (só estoque livre), dados de envio retráteis ou "Endereço ainda não definido", técnico que retira (ou sem cadastro), prazo, chamado antes dos itens, itens em cards com "+ Adicionar item", seletor de chip (bug), resumo com SLA (até 20 itens = 1 dia útil, acima = 2) que fecha a aba ao confirmar, rodado no Supabase — 2026-11-27
- [x] Kit do tablet sem "Kit completo": escolha obrigatória de suporte e case (ou nenhum) — 2026-11-27
- [x] Login: mensagens claras (e-mail não confirmado, limite de e-mails); confirmação de e-mail desligada no Supabase — 2026-11-27
- [x] Solicitações: Enviar valida por código (bug do resumo), card do item verde quando válido, chip obrigatório, observação no fim; item sem estoque vai para "Em compra" e só pode ser aceito quando o saldo chegar, rodado no Supabase — 2026-11-27
- [x] Cards de solicitação e transferência: recolhidos com resumo (Ver detalhes), selo ENVIO/RETIRADA, número HW do chamado, prazo só com data; responsável = quem aceita, admin pode trocar, rodado no Supabase — 2026-11-27
- [x] Ajustes 4: cabeçalho só com o cliente, seções retráteis, Finalizado/Cancelado por, Histórico em cards, Estoque com coluna do item e cabeçalho fixos, transferência removida (técnico sem telas), rodado no Supabase — 2026-11-27
- [x] Histórico: filtro por data no servidor (Hoje, 7 dias, 30 dias, Este mês, Personalizado), busca, tipo e usuário, lista por dia com "Carregar mais", painel "Ver trajeto" com linha do tempo da operação (aberta, aceita, responsável, movimentos, finalizada/cancelada), rodado no Supabase — 2026-11-27
- [x] Ajustes 5: cards verdes no Registrar, modos de envio só Correios e Retirada pelo técnico, estoque único Nova Lima (SBC desativado, seletor escondido), encerrar envio com rastreio obrigatório (e endereço, se estava indefinido), Chips recolhidos e troca A⇄B visual, ajuda "?" nas telas, rodado no Supabase — 2026-11-29
- [x] Usuários sem o campo Estoque (por enquanto); destaque "Você é o responsável" e filtro "Só as minhas"; botões travados com "Salvando..." contra duplo clique, erros de rede na tela, concluídas/canceladas limitadas às últimas 30 — 2026-11-29
- [x] README atualizado para o sistema atual (Nova Lima, Solicitações v2, responsável, Histórico com trajeto, sem Transferências) — 2026-11-29
- [x] Ajustes 6: "Técnico não cadastrado" (nome opcional) no Registrar e na Solicitação, "Cliente novo (não cadastrado)" só com o nome, Registrar e trocas de chip limpam a tela depois de gravar, rodado no Supabase — 2026-11-30
- [x] Kit com saldo disponível em cada opção; operador e agendamento recebem Nova Lima automaticamente ao serem ativados (enquanto houver só 1 estoque), rodado no Supabase — 2026-11-30
- [x] Ajustes 7: só o responsável encerra (botão Assumir), admin e operador trocam o responsável clicando no nome, card abre em modo visualização (fecha ao clicar fora), só o admin aceita solicitação em compra, rodado no Supabase — 2026-11-30
- [x] Senha temporária pelo admin em Usuários (Gerar, Copiar) com troca obrigatória no próximo acesso, rodado no Supabase — 2026-11-30
- [x] Ajustes 8: modal maior e limpo, cancelar só responsável/admin, perfil Líder de estoque (Maurer), etapa Aguardando NF (Separação concluída, Concluir envio com NF anexada, rastreio e débito), Declaração de conteúdo com Baixar PDF, dados da empresa e valor/peso dos itens, rodado no Supabase — 2026-11-30
- [x] Checklist de separação: o responsável marca cada item (Marcar todos), progresso X/Y, e Separação concluída/Registrar retirada só liberam com tudo marcado, rodado no Supabase — 2026-11-30
- [x] Ajustes 9: ao concluir a separação o líder vira responsável, Voltar etapa (com motivo), retirada com etapa Aguardando retirada e Confirmar retirada pelo líder/admin (débito só aí), modal fecha e volta para a lista ao mudar de etapa, rodado no Supabase — 2026-11-30
- [x] Ajustes 10: marcação NF solicitada em Aguardando NF (grupos NF a solicitar / NF solicitada), responsável em Aguardando NF só líder, Concluir envio desabilitado até anexar a NF, endereço preenchido pelo CEP (ViaCEP), rodado no Supabase — 2026-11-30
- [x] Ajustes 11: Encerrar parcialmente (só os itens marcados seguem e são debitados), seção Encerradas parcialmente com Retomar restante, entregas com NF própria no histórico, rodado no Supabase — 2026-12-01
- [x] Ajustes 12: tipos Envio/Retirada/Separação (Separação vai para Separados e o agendamento/ServiceDesk define o destino), Em compra como seção própria (admin, líder e operador aceitam), perfil ServiceDesk, Técnico fora das opções, item com saldo 0 aparece, Configurações do admin com os dados da empresa, DC sem peso e com valor opcional, rodado no Supabase — 2026-12-02
- [x] Ajustes 13: etapas de Solicitações em faixa de chips coloridos (uma aberta por vez ou Todas), número de versão (v1.13.0), atualização automática (Realtime + reserva de 60 s e botão ↻), sugestões na busca do Estoque, rodado no Supabase — 2026-12-02
- [x] Ajustes 13b e 14: ajuda em páginas (Continuar/Anterior), botão recarregar e faixa de etapas mais bonitos, campo Obs. do estoque na separação (operador/líder/admin), versão v1.14.0, rodado no Supabase — 2026-12-02
- [x] Ajustes 15 e 16: correção do checklist (replica identity do solicitacao_item para o Realtime), editar solicitação antes do aceite (quem abriu, admin, agendamento, ServiceDesk), v1.15.0, rodado no Supabase — 2026-12-02
- [x] Ajustes 17: Prazo não definido, tela de confirmação antes de enviar/editar (conferir o chamado), chamado único fora das canceladas, desempenho (RLS com select, índices, saldo livre calculado uma vez, cache por request, loading com skeleton, Realtime sem cascata), v1.16.0, rodado no Supabase — 2026-12-03
- [x] Ajustes 18: Trocar por equivalente (grupos Cases de tablet, Carregadores, Pro5/FMC650; troca parcial, guarda o pedido e o enviado, Itens equivalentes em Configurações), busca e filtro por responsável em Solicitações e Histórico, v1.17.0, rodado no Supabase — 2026-12-03
- [x] Ajustes 19: troca por equivalente leva o kit junto (sai/entra só a diferença, removidos ficam riscados no histórico, voltar restaura), admin edita solicitação em produção com motivo obrigatório (entregues travados), v1.18.0, rodado no Supabase — 2026-12-07
- [x] Contagem de 10/12/2026 (`supabase/atualizar_contagem_2026_12_10.sql`, rodado no Supabase em 2026-12-10): zera todos os saldos (livre, dedicados, carros de técnico, SBC) e põe o livre de Nova Lima igual à contagem (Leitores RFID com 500 fictícios), por AJUSTE "Contagem 10/12/2026" sem apagar o histórico — 2026-12-10
- [x] Chicote FMC130 e FMC150 unificados em "Chicote FMC130 / FMC150" (`supabase/atualizar_chicote_fmc130_150.sql`, rodado no Supabase em 2026-12-10): kits, saldo (AJUSTE), solicitações não atendidas passam para o unificado; o FMC130 fica inativo, histórico intacto — 2026-12-10
- [x] Ajustes 20: etapa "Em transporte" depois de Aguardando NF (só Envio; debita ao concluir o envio; só admin e líder de estoque concluem o transporte, com observação; rastreio com link dos Correios), v1.19.0, rodado no Supabase — 2026-12-10
- [x] Ajustes 21: NF opcional por enquanto no "Enviar para transporte" (rastreio continua obrigatório), v1.19.1, rodado no Supabase — 2026-12-11

### A fazer


- [ ] Testes de tela (em andamento, não commitados em `testes-tela/`): terminar o 5 (interface e perfis), ajustar o 6 (chips) e o 7 (saldo disponível), criar o de kits e rodar todos; `rodar.sh` no Windows já foi ajustado mas não validado
- [ ] Testar logado no navegador: Com kit, troca de chips entre equipamentos, registrar transferência, devolução, envio para estoque técnico e cadastros de itens e clientes
- [ ] Banco: barrar cliente/unidade inativos nas funções (hoje só as telas escondem)
- [ ] (Depois) Revisar nomes e agrupamento dos clientes importados do GaussFleet
- [ ] (Depois) Chamado obrigatório também em "Enviar ao cliente" e nos pedidos de transferência
- [ ] Testar no Supabase a troca de chip pela mesma operadora (PR #4), já aplicada em 2026-11-23
- [ ] Ajustes de aparência (front-end)
- [ ] Relatórios e exportação
- [ ] Publicação (por exemplo, na Vercel) com as mesmas variáveis do `.env.local`
