-- ESTOQUE GAUSS: banco de dados completo (tabelas, segurança, funções e dados iniciais) em um arquivo só.
--
-- Para um banco NOVO: cole o conteúdo todo no SQL Editor do Supabase e rode uma vez.
-- Quem já rodou as migrações antigas NÃO deve rodar este arquivo de novo (o banco já está completo).
--
-- Ele contém, em ordem: esquema e segurança, primeiro administrador, técnicos e modo de envio,
-- dedicados e confirmação de recebimento, chicotes dos rastreadores, saldo sem condição novo/usado,
-- solicitações e perfil agendamento, solicitação para dedicado, e por fim o catálogo inicial (seed).

-- ================================================================ 0001_schema
-- Sistema de Estoque: esquema PostgreSQL (migração 0001: tabelas e views, Supabase)
-- Ver modelo-de-dados.md para a explicação de cada tabela.

create type perfil_acesso    as enum ('admin', 'operador', 'tecnico', 'consulta');
create type tipo_local       as enum ('estoque', 'tecnico');          -- estoque fixo (SBC, Nova Lima) ou carro do técnico
-- A coluna "condicao" guarda o CHIP do módulo (rastreadores Ruptela, Teltonika e GalileoSky):
-- 'novo' = sem chip (e é o único valor dos demais itens); as outras são o chip instalado.
create type condicao_item    as enum ('novo', 'usado', 'claro', 'vivo', 'arqia');
create type tipo_movimento   as enum ('ENTRADA_COMPRA', 'DEVOLUCAO_CLIENTE', 'SAIDA_CLIENTE',
                                      'TRANSFERENCIA', 'CONSUMO_INTERNO', 'DESCARTE', 'AJUSTE', 'TROCA_CHIP');
create type status_movimento as enum ('registrado', 'em_transito', 'recebido', 'cancelado');
create type finalidade       as enum ('mobilizacao', 'manutencao');
create type modo_envio       as enum ('correios', 'sedex', 'retirada', 'tecnico', 'transportadora');
create type status_solicitacao as enum ('aberta', 'em_producao', 'atendida', 'cancelada');

create table usuario (
  id         uuid primary key references auth.users(id) on delete cascade,
  nome       text not null,
  email      text not null unique,
  perfil     perfil_acesso not null default 'consulta',
  ativo      boolean not null default true,
  criado_em  timestamptz not null default now()
);

-- Estoques fixos (SBC, Nova Lima) e um "estoque/carro" por técnico
create table local (
  id          serial primary key,
  nome        text not null unique,
  tipo        tipo_local not null default 'estoque',
  tecnico_id  uuid unique references usuario(id),      -- preenchido só quando tipo = 'tecnico'
  base_id     integer references local(id),           -- estoque de origem do técnico (SBC ou Nova Lima)
  ativo       boolean not null default true,
  check ((tipo = 'tecnico') = (tecnico_id is not null))
);

-- Quais estoques cada usuário enxerga/movimenta (técnico enxerga só o próprio, via local.tecnico_id)
create table usuario_local (
  usuario_id uuid    not null references usuario(id),
  local_id   integer not null references local(id),
  primary key (usuario_id, local_id)
);

create table categoria (
  id   serial primary key,
  nome text not null unique
);

create table fornecedor (
  id   serial primary key,
  nome text not null unique
);

create table produto (
  id                serial primary key,
  nome              text not null unique,
  categoria_id      integer references categoria(id),
  fabricante        text,                       -- Ruptela, Teltonika, GalileoSky... (rastreadores)
  fornecedor_id     integer references fornecedor(id),
  prazo_medio_dias  integer,
  estoque_minimo    integer not null default 0,
  ativo             boolean not null default true,
  usa_chip          boolean not null default false,  -- módulo que vem com chip (ou sem, para instalar um avulso)
  chip_tipo         text                              -- chip avulso: claro, vivo ou arqia
);

-- Itens que costumam sair juntos: ao enviar 1 Módulo Galileo, sugere 1 Chicote Galileo.
-- É uma sugestão pré-preenchida (o operador pode editar), não uma trava.
create table item_associado (
  produto_id   integer not null references produto(id),
  associado_id integer not null references produto(id),
  quantidade   integer not null default 1,        -- por unidade do produto principal
  primary key (produto_id, associado_id),
  check (produto_id <> associado_id)
);

create table cliente (
  id   serial primary key,
  nome text not null unique
);

create table unidade_cliente (
  id          serial primary key,
  cliente_id  integer not null references cliente(id),
  nome        text not null,
  responsavel text,
  unique (cliente_id, nome)
);

create table movimentacao (
  id               bigserial primary key,
  tipo             tipo_movimento not null,
  status           status_movimento not null default 'registrado',
  data             date not null,                  -- data da movimentação (na transferência, a data de envio)
  local_origem_id  integer references local(id),
  local_destino_id integer references local(id),
  unidade_id       integer references unidade_cliente(id),   -- saída / devolução
  fornecedor_id    integer references fornecedor(id),         -- entrada por compra
  numero_nf        text,                                       -- só na entrada por compra
  finalidade       finalidade,                                 -- saída para cliente
  chamado_url      text,                                       -- link do Jira (ex.: HW-5698), opcional
  observacao       text,
  -- só na transferência
  modo_envio       modo_envio,
  codigo_rastreio  text,
  prazo_chegada    date,
  recebido_em      timestamptz,
  recebido_por     uuid references usuario(id),
  criado_por       uuid not null references usuario(id),
  estorno_de       bigint references movimentacao(id),
  criado_em        timestamptz not null default now(),
  check (tipo <> 'AJUSTE' or observacao is not null),
  check (tipo <> 'TRANSFERENCIA' or (local_origem_id is not null and local_destino_id is not null
                                     and local_origem_id <> local_destino_id)),
  check (tipo not in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') or unidade_id is not null),
  check (tipo <> 'TRANSFERENCIA' or status in ('em_transito','recebido','cancelado'))
);
create index on movimentacao (data);
create index on movimentacao (status) where status = 'em_transito';

create table movimentacao_item (
  id                   bigserial primary key,
  movimentacao_id      bigint  not null references movimentacao(id),
  produto_id           integer not null references produto(id),
  condicao             condicao_item not null,
  quantidade           integer not null check (quantidade <> 0),
  -- Cliente dedicado: item reservado para uma unidade, fora do estoque livre, que só pode sair para ela.
  --  * reservado_unidade_id: a reserva de onde o item SAI (ou onde ENTRA, em compra/devolução/ajuste).
  --    Numa transferência, é o saldo reservado do local de origem que será enviado.
  --  * reservar_para_unidade_id: só em transferência. Tira do estoque LIVRE da origem e deixa o item
  --    reservado para essa unidade no destino (ex.: caixa dedicada enviada ao técnico).
  reservado_unidade_id     integer references unidade_cliente(id),
  reservar_para_unidade_id integer references unidade_cliente(id),
  check (reservar_para_unidade_id is null or reservado_unidade_id is null)
);
create index on movimentacao_item (produto_id, condicao);

-- Técnico pede material; o operador atende gerando uma transferência
create table solicitacao (
  id               bigserial primary key,
  tecnico_id       uuid not null references usuario(id),
  status           status_solicitacao not null default 'aberta',
  chamado_url      text,
  observacao       text,
  movimentacao_id  bigint references movimentacao(id),     -- transferência que atendeu o pedido
  prazo_producao   timestamptz,                            -- preenchido ao aceitar: 1 dia para finalizar
  criado_em        timestamptz not null default now()
);

create table solicitacao_item (
  solicitacao_id bigint  not null references solicitacao(id),
  produto_id     integer not null references produto(id),
  quantidade     integer not null check (quantidade > 0),
  primary key (solicitacao_id, produto_id)
);

create table pedido_compra (
  id               serial primary key,
  produto_id       integer not null references produto(id),
  fornecedor_id    integer references fornecedor(id),
  quantidade       integer not null,
  data_pedido      date,
  previsao_entrega date,
  status           text not null default 'solicitado'
);

create table auditoria (
  id          bigserial primary key,
  usuario_id  uuid references usuario(id),
  tabela      text not null,
  registro_id text not null,
  acao        text not null,
  antes       jsonb,
  depois      jsonb,
  em          timestamptz not null default now()
);


-- Funções de permissão usadas pelas views; as regras completas ficam na migração 0002.
create function public.fn_perfil() returns perfil_acesso
language sql stable security definer set search_path = public as $$
  select perfil from usuario where id = auth.uid() and ativo
$$;

create function public.fn_pode_ver_local(p_local integer) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    case fn_perfil()
      when 'admin'    then true
      when 'consulta' then true
      when 'operador' then exists (select 1 from usuario_local ul where ul.usuario_id = auth.uid() and ul.local_id = p_local)
      when 'tecnico'  then exists (select 1 from local l where l.id = p_local and l.tecnico_id = auth.uid())
    end, false)
$$;

-- Efeito de cada movimentação no saldo de cada local.
--  * entrada por compra, devolução e ajuste: somam no destino ao registrar
--  * saída, consumo e descarte: subtraem da origem ao registrar
--  * transferência: subtrai da origem ao enviar (em_transito) e soma no destino só ao confirmar o recebimento (recebido)
create view efeito_estoque with (security_invoker = true) as
select m.local_destino_id as local_id, i.produto_id, i.condicao,
       coalesce(i.reservar_para_unidade_id, i.reservado_unidade_id) as reservado_unidade_id, i.quantidade as delta
  from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
 where m.local_destino_id is not null
   and ((m.tipo in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE','AJUSTE') and m.status = 'registrado')
     or (m.tipo = 'TRANSFERENCIA' and m.status = 'recebido'))
union all
select m.local_origem_id, i.produto_id, i.condicao, i.reservado_unidade_id, -i.quantidade
  from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
 where m.local_origem_id is not null
   and ((m.tipo in ('SAIDA_CLIENTE','CONSUMO_INTERNO','DESCARTE') and m.status = 'registrado')
     or (m.tipo = 'TRANSFERENCIA' and m.status in ('em_transito','recebido')));

-- Saldo por local, item, condição e reserva (reservado_unidade_id nulo = estoque livre)
create view saldo with (security_invoker = true) as
select local_id, produto_id, condicao, reservado_unidade_id, sum(delta) as quantidade
  from efeito_estoque
 where public.fn_pode_ver_local(local_id)
 group by 1,2,3,4;

-- O que está a caminho, para o lado que vai receber acompanhar
create view transferencias_em_transito with (security_invoker = true) as
select m.id, m.local_origem_id, m.local_destino_id, m.data as data_envio, m.modo_envio,
       m.codigo_rastreio, m.prazo_chegada, i.produto_id, i.condicao, i.quantidade,
       coalesce(i.reservar_para_unidade_id, i.reservado_unidade_id) as reservado_unidade_id
  from movimentacao m join movimentacao_item i on i.movimentacao_id = m.id
 where m.tipo = 'TRANSFERENCIA' and m.status = 'em_transito';

-- Em cliente: saídas menos devoluções por unidade
create view itens_com_cliente with (security_invoker = true) as
select m.unidade_id, i.produto_id,
       sum(case when m.tipo = 'SAIDA_CLIENTE' then i.quantidade else -i.quantidade end) as quantidade
  from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
 where m.tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') and m.status = 'registrado'
 group by 1,2;

-- Acompanhamento dos itens dedicados (reservados para uma unidade de cliente):
-- onde está cada quantidade agora: guardada num estoque/carro, a caminho ou já entregue ao cliente.
create view dedicados_posicao with (security_invoker = true) as
select reservado_unidade_id as unidade_id, produto_id, condicao, 'em_local'::text as situacao,
       local_id, null::bigint as movimentacao_id, quantidade
  from saldo where reservado_unidade_id is not null and quantidade <> 0
union all
select coalesce(i.reservar_para_unidade_id, i.reservado_unidade_id), i.produto_id, i.condicao, 'em_transito', m.local_destino_id, m.id, i.quantidade
  from movimentacao m join movimentacao_item i on i.movimentacao_id = m.id
 where m.tipo = 'TRANSFERENCIA' and m.status = 'em_transito'
   and coalesce(i.reservar_para_unidade_id, i.reservado_unidade_id) is not null
union all
select i.reservado_unidade_id, i.produto_id, i.condicao, 'entregue', null, null, sum(i.quantidade)
  from movimentacao m join movimentacao_item i on i.movimentacao_id = m.id
 where m.tipo = 'SAIDA_CLIENTE' and m.status = 'registrado' and i.reservado_unidade_id is not null
 group by 1,2,3;

-- Histórico completo de um item dedicado: toda movimentação que o tocou, em ordem.
create view dedicados_historico with (security_invoker = true) as
select coalesce(i.reservar_para_unidade_id, i.reservado_unidade_id) as unidade_id, i.produto_id, i.condicao, m.id as movimentacao_id,
       m.tipo, m.status, m.data, m.local_origem_id, m.local_destino_id, m.criado_por, i.quantidade
  from movimentacao m join movimentacao_item i on i.movimentacao_id = m.id
 where coalesce(i.reservar_para_unidade_id, i.reservado_unidade_id) is not null;

-- Regras que ficam na aplicação/banco (a detalhar na implementação):
--  * saldo nunca pode ficar negativo em nenhum local;
--  * saída que usa item reservado só pode ir para a unidade reservada;
--  * só o dono do local de origem cria a transferência; só o do destino confirma o recebimento;
--  * técnico enxerga só o próprio local (local.tecnico_id = auth.uid()); registra baixa de saída para cliente
--    e confirma recebimento de transferência apenas nesse local.

-- ================================================================ 0002_seguranca_e_funcoes
-- Migração 0002: acesso por perfil (RLS), cadastro automático de usuário, auditoria e
-- as funções que fazem todas as escritas de estoque (o app nunca grava direto nas tabelas de movimentação).

-- ---------------------------------------------------------------- usuários novos
-- Quem se cadastra entra como "consulta" e inativo até um administrador liberar o perfil.
create function public.fn_novo_usuario() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into usuario (id, nome, email, perfil, ativo)
  values (new.id, coalesce(new.raw_user_meta_data->>'nome', split_part(new.email, '@', 1)),
          new.email, 'consulta', false);
  return new;
end $$;

create trigger trg_novo_usuario after insert on auth.users
  for each row execute function public.fn_novo_usuario();

-- ---------------------------------------------------------------- permissões
create function public.fn_pode_operar_local(p_local integer) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    case fn_perfil()
      when 'admin'    then true
      when 'operador' then exists (select 1 from usuario_local ul where ul.usuario_id = auth.uid() and ul.local_id = p_local)
      when 'tecnico'  then exists (select 1 from local l where l.id = p_local and l.tecnico_id = auth.uid())
    end, false)
$$;

-- ---------------------------------------------------------------- RLS
alter table usuario            enable row level security;
alter table local              enable row level security;
alter table usuario_local      enable row level security;
alter table categoria          enable row level security;
alter table fornecedor         enable row level security;
alter table produto            enable row level security;
alter table item_associado     enable row level security;
alter table cliente            enable row level security;
alter table unidade_cliente    enable row level security;
alter table movimentacao       enable row level security;
alter table movimentacao_item  enable row level security;
alter table solicitacao        enable row level security;
alter table solicitacao_item   enable row level security;
alter table pedido_compra      enable row level security;
alter table auditoria          enable row level security;

-- Usuários: cada um vê a si mesmo; administrador, operador e consulta veem todos; só o administrador altera.
create policy usuario_ler on usuario for select using (
  id = auth.uid() or fn_perfil() in ('admin','operador','consulta'));
create policy usuario_admin on usuario for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');

create policy usuario_local_ler on usuario_local for select using (
  usuario_id = auth.uid() or fn_perfil() in ('admin','consulta'));
create policy usuario_local_admin on usuario_local for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');

-- Locais, catálogo e clientes: qualquer usuário ativo lê; só o administrador altera.
-- (Os nomes dos locais são visíveis a todos; as QUANTIDADES só aparecem para quem pode ver o local.)
create policy local_ler on local for select using (fn_perfil() is not null);
create policy local_admin on local for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');

create policy categoria_ler on categoria for select using (fn_perfil() is not null);
create policy categoria_admin on categoria for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');
create policy fornecedor_ler on fornecedor for select using (fn_perfil() is not null);
create policy fornecedor_admin on fornecedor for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');
create policy produto_ler on produto for select using (fn_perfil() is not null);
create policy produto_admin on produto for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');
create policy item_associado_ler on item_associado for select using (fn_perfil() is not null);
create policy item_associado_admin on item_associado for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');
create policy cliente_ler on cliente for select using (fn_perfil() is not null);
create policy cliente_admin on cliente for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');
create policy unidade_ler on unidade_cliente for select using (fn_perfil() is not null);
create policy unidade_admin on unidade_cliente for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');

-- Movimentações: só leitura direta; vê quem pode ver o local de origem ou de destino.
create policy mov_ler on movimentacao for select using (
  (local_origem_id  is not null and fn_pode_ver_local(local_origem_id))
  or (local_destino_id is not null and fn_pode_ver_local(local_destino_id)));
create policy mov_item_ler on movimentacao_item for select using (
  exists (select 1 from movimentacao m where m.id = movimentacao_id));

-- Solicitações: o técnico vê as próprias; administrador, operador e consulta veem todas.
create policy sol_ler on solicitacao for select using (
  tecnico_id = auth.uid() or fn_perfil() in ('admin','operador','consulta'));
create policy sol_item_ler on solicitacao_item for select using (
  exists (select 1 from solicitacao s where s.id = solicitacao_id));

-- Pedidos de compra: técnico não vê; administrador e operador gerenciam.
create policy pedido_ler on pedido_compra for select using (fn_perfil() in ('admin','operador','consulta'));
create policy pedido_escrever on pedido_compra for all
  using (fn_perfil() in ('admin','operador')) with check (fn_perfil() in ('admin','operador'));

create policy auditoria_ler on auditoria for select using (fn_perfil() = 'admin');

-- ---------------------------------------------------------------- auditoria dos cadastros
create function public.fn_auditar() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), tg_table_name,
          coalesce((to_jsonb(new)->>'id'), (to_jsonb(old)->>'id')),
          tg_op,
          case when tg_op in ('UPDATE','DELETE') then to_jsonb(old) end,
          case when tg_op in ('INSERT','UPDATE') then to_jsonb(new) end);
  return coalesce(new, old);
end $$;

create trigger aud_usuario        after insert or update or delete on usuario        for each row execute function fn_auditar();
create trigger aud_local          after insert or update or delete on local          for each row execute function fn_auditar();
create trigger aud_produto        after insert or update or delete on produto        for each row execute function fn_auditar();
create trigger aud_cliente        after insert or update or delete on cliente        for each row execute function fn_auditar();
create trigger aud_unidade        after insert or update or delete on unidade_cliente for each row execute function fn_auditar();
create trigger aud_pedido_compra  after insert or update or delete on pedido_compra  for each row execute function fn_auditar();

-- ---------------------------------------------------------------- saldo nunca negativo
-- Chamada depois de cada escrita, dentro da mesma transação: se algum saldo ficou negativo, desfaz tudo.
create function public.fn_verificar_saldo(p_locais integer[]) returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in
    select e.local_id, e.produto_id, e.condicao, e.reservado_unidade_id, sum(e.delta) as q
      from efeito_estoque e
     where e.local_id = any (p_locais)
     group by 1,2,3,4
    having sum(e.delta) < 0
     limit 1
  loop
    raise exception 'Saldo insuficiente: % (%), local %, quantidade faltando %',
      (select nome from produto where id = r.produto_id), r.condicao,
      (select nome from local where id = r.local_id), -r.q
      using errcode = 'P0001';
  end loop;
end $$;

-- Trava por local para duas pessoas não gastarem o mesmo saldo ao mesmo tempo.
create function public.fn_travar_locais(p_locais integer[]) returns void
language plpgsql security definer set search_path = public as $$
declare l integer;
begin
  for l in select distinct x from unnest(p_locais) x where x is not null order by x loop
    perform pg_advisory_xact_lock(l);
  end loop;
end $$;

create function public.fn_gravar_itens(p_mov bigint, p_itens jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare it jsonb;
begin
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Informe ao menos um item';
  end if;
  for it in select * from jsonb_array_elements(p_itens) loop
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade, reservado_unidade_id,
                                   reservar_para_unidade_id)
    values (p_mov,
            (it->>'produto_id')::int,
            coalesce(it->>'condicao', 'novo')::condicao_item,
            (it->>'quantidade')::int,
            nullif(it->>'reservado_unidade_id','')::int,
            nullif(it->>'reservar_para_unidade_id','')::int);
  end loop;
end $$;

-- ---------------------------------------------------------------- registrar movimentação simples
-- p: {tipo, data, local_id, unidade_id, fornecedor_id, numero_nf, finalidade, chamado_url, observacao,
--     itens:[{produto_id, condicao, quantidade, reservado_unidade_id}]}
create function public.registrar_movimentacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo tipo_movimento := (p->>'tipo')::tipo_movimento;
  v_local integer := (p->>'local_id')::int;
  v_perfil perfil_acesso := fn_perfil();
  v_id bigint;
  v_entrada boolean := v_tipo in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE');
  v_ajuste_pos boolean;
begin
  if v_perfil is null then raise exception 'Usuário sem acesso' using errcode = '42501'; end if;
  if v_tipo = 'TRANSFERENCIA' then raise exception 'Use criar_transferencia' ; end if;
  if v_local is null then raise exception 'Informe o local'; end if;
  if not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  -- O técnico só dá baixa de saída para cliente no próprio estoque/carro.
  if v_perfil = 'tecnico' and v_tipo <> 'SAIDA_CLIENTE' then
    raise exception 'Técnico só pode registrar saída para cliente' using errcode = '42501';
  end if;
  if v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') and nullif(p->>'unidade_id','') is null then
    raise exception 'Informe o cliente/unidade';
  end if;
  if v_tipo = 'AJUSTE' and nullif(p->>'observacao','') is null then
    raise exception 'Ajuste exige justificativa';
  end if;

  perform fn_travar_locais(array[v_local]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, unidade_id, fornecedor_id,
                            numero_nf, finalidade, chamado_url, observacao, criado_por)
  values (v_tipo, 'registrado', coalesce((p->>'data')::date, current_date),
          case when v_entrada then null else v_local end,
          case when v_entrada then v_local else null end,
          nullif(p->>'unidade_id','')::int, nullif(p->>'fornecedor_id','')::int,
          nullif(p->>'numero_nf',''), nullif(p->>'finalidade','')::finalidade,
          nullif(p->>'chamado_url',''), nullif(p->>'observacao',''), auth.uid())
  returning id into v_id;

  -- Ajuste: quantidade positiva soma no local, negativa subtrai.
  if v_tipo = 'AJUSTE' then
    update movimentacao set local_destino_id = v_local, local_origem_id = null where id = v_id;
  end if;

  perform fn_gravar_itens(v_id, p->'itens');

  if exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
    raise exception 'reservar_para_unidade_id só vale em transferência';
  end if;

  -- Entradas e saídas aceitam só quantidade positiva; ajuste aceita sinal.
  if v_tipo <> 'AJUSTE' and exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  -- Reserva só faz sentido para o cliente dedicado: a saída deve ser para a mesma unidade.
  if v_tipo = 'SAIDA_CLIENTE' and exists (
       select 1 from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
        where i.movimentacao_id = v_id and i.reservado_unidade_id is not null
          and i.reservado_unidade_id is distinct from m.unidade_id) then
    raise exception 'Item reservado só pode sair para a unidade reservada';
  end if;

  perform fn_verificar_saldo(array[v_local]);
  return v_id;
end $$;

-- ---------------------------------------------------------------- transferência em duas etapas
-- p: {origem_id, destino_id, data, modo_envio, codigo_rastreio, prazo_chegada, observacao,
--     itens:[{produto_id, condicao, quantidade, reservado_unidade_id, reservar_para_unidade_id}]}
create function public.criar_transferencia(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_origem  integer := (p->>'origem_id')::int;
  v_destino integer := (p->>'destino_id')::int;
  v_id bigint;
begin
  if fn_perfil() is null or fn_perfil() = 'consulta' then
    raise exception 'Sem permissão' using errcode = '42501';
  end if;
  if v_origem is null or v_destino is null or v_origem = v_destino then
    raise exception 'Informe origem e destino diferentes';
  end if;
  -- Só o dono do local de origem inicia o envio.
  if not fn_pode_operar_local(v_origem) then
    raise exception 'Sem permissão para enviar deste local' using errcode = '42501';
  end if;
  if fn_perfil() = 'tecnico' then
    raise exception 'Técnico não cria transferência; use solicitação' using errcode = '42501';
  end if;

  perform fn_travar_locais(array[v_origem, v_destino]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, modo_envio, codigo_rastreio,
                            prazo_chegada, observacao, criado_por)
  values ('TRANSFERENCIA', 'em_transito', coalesce((p->>'data')::date, current_date), v_origem, v_destino,
          nullif(p->>'modo_envio','')::modo_envio, nullif(p->>'codigo_rastreio',''),
          nullif(p->>'prazo_chegada','')::date, nullif(p->>'observacao',''), auth.uid())
  returning id into v_id;

  perform fn_gravar_itens(v_id, p->'itens');
  if exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  perform fn_verificar_saldo(array[v_origem]);
  return v_id;
end $$;

-- Quem recebe confirma; só então o saldo entra no estoque dele (o técnico confirma o que chega ao carro).
create function public.confirmar_recebimento(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare m movimentacao;
begin
  select * into m from movimentacao where id = p_id for update;
  if not found or m.tipo <> 'TRANSFERENCIA' then raise exception 'Transferência não encontrada'; end if;
  if m.status <> 'em_transito' then raise exception 'Esta transferência não está em trânsito'; end if;
  if not fn_pode_operar_local(m.local_destino_id) then
    raise exception 'Só quem recebe pode confirmar' using errcode = '42501';
  end if;
  update movimentacao set status = 'recebido', recebido_em = now(), recebido_por = auth.uid() where id = p_id;
  insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
  values (auth.uid(), 'movimentacao', p_id::text, 'RECEBIMENTO', jsonb_build_object('status', 'recebido'));
end $$;

-- Cancela um envio ainda em trânsito (o saldo volta para a origem). Quem enviou ou o administrador.
create function public.cancelar_transferencia(p_id bigint, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare m movimentacao;
begin
  select * into m from movimentacao where id = p_id for update;
  if not found or m.tipo <> 'TRANSFERENCIA' then raise exception 'Transferência não encontrada'; end if;
  if m.status <> 'em_transito' then raise exception 'Só dá para cancelar o que está em trânsito'; end if;
  if not fn_pode_operar_local(m.local_origem_id) then
    raise exception 'Só quem enviou pode cancelar' using errcode = '42501';
  end if;
  update movimentacao set status = 'cancelado',
         observacao = concat_ws(E'\n', observacao, 'Cancelada: ' || coalesce(p_motivo, '')) where id = p_id;
  insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
  values (auth.uid(), 'movimentacao', p_id::text, 'CANCELAMENTO', jsonb_build_object('motivo', p_motivo));
end $$;

-- Estorno de movimentação registrada: só administrador. Marca como cancelada (nada é apagado) e
-- confere que nenhum saldo fica negativo por causa disso.
create function public.estornar_movimentacao(p_id bigint, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare m movimentacao;
begin
  if fn_perfil() <> 'admin' then raise exception 'Só administrador estorna' using errcode = '42501'; end if;
  if nullif(p_motivo,'') is null then raise exception 'Informe o motivo'; end if;
  select * into m from movimentacao where id = p_id for update;
  if not found then raise exception 'Movimentação não encontrada'; end if;
  if m.tipo = 'TRANSFERENCIA' and m.status = 'em_transito' then
    raise exception 'Use cancelar_transferencia para o que está em trânsito';
  end if;
  if m.status not in ('registrado','recebido') then raise exception 'Movimentação já cancelada'; end if;
  perform fn_travar_locais(array[m.local_origem_id, m.local_destino_id]);
  update movimentacao set status = 'cancelado',
         observacao = concat_ws(E'\n', observacao, 'Estornada: ' || p_motivo) where id = p_id;
  perform fn_verificar_saldo(array[m.local_origem_id, m.local_destino_id]);
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'movimentacao', p_id::text, 'ESTORNO', jsonb_build_object('status', m.status),
          jsonb_build_object('motivo', p_motivo));
end $$;

-- ---------------------------------------------------------------- solicitações do técnico
-- p: {chamado_url, observacao, itens:[{produto_id, quantidade}]}
create function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint; it jsonb;
begin
  if fn_perfil() not in ('admin','operador','tecnico') then
    raise exception 'Sem permissão' using errcode = '42501';
  end if;
  if p->'itens' is null or jsonb_array_length(p->'itens') = 0 then raise exception 'Informe ao menos um item'; end if;
  insert into solicitacao (tecnico_id, chamado_url, observacao)
  values (auth.uid(), nullif(p->>'chamado_url',''), nullif(p->>'observacao','')) returning id into v_id;
  for it in select * from jsonb_array_elements(p->'itens') loop
    insert into solicitacao_item (solicitacao_id, produto_id, quantidade)
    values (v_id, (it->>'produto_id')::int, (it->>'quantidade')::int);
  end loop;
  return v_id;
end $$;

-- O operador atende gerando a transferência do estoque base para o carro do técnico.
-- p tem os mesmos campos de criar_transferencia (origem_id, modo_envio, itens...); o destino é o carro do técnico.
create function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_destino integer; v_mov bigint;
begin
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status <> 'aberta' then raise exception 'Solicitação já encerrada'; end if;
  select id into v_destino from local where tecnico_id = s.tecnico_id;
  if v_destino is null then raise exception 'Técnico sem estoque/carro cadastrado'; end if;
  v_mov := criar_transferencia(p || jsonb_build_object('destino_id', v_destino));
  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

create function public.cancelar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = p_id for update;
  if not found or s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação não está em andamento'; end if;
  if s.status::text = 'em_producao' and fn_perfil()::text not in ('admin','operador') then
    raise exception 'Depois de aceita, só administrador e operador cancelam' using errcode = '42501';
  end if;
  if s.tecnico_id <> auth.uid() and fn_perfil() not in ('admin','operador') then
    raise exception 'Sem permissão' using errcode = '42501';
  end if;
  update solicitacao set status = 'cancelada' where id = p_id;
end $$;

-- ---------------------------------------------------------------- grants
-- O app só escreve em movimentações/solicitações pelas funções acima.
revoke all on all tables in schema public from anon, authenticated;
grant select on all tables in schema public to authenticated;
grant insert, update, delete on usuario, usuario_local, local, categoria, fornecedor, produto, item_associado,
      cliente, unidade_cliente, pedido_compra to authenticated;   -- limitado pelas políticas acima
grant usage on all sequences in schema public to authenticated;

revoke execute on all functions in schema public from public, anon;
grant execute on function
  fn_perfil(), fn_pode_ver_local(integer), fn_pode_operar_local(integer),
  registrar_movimentacao(jsonb), criar_transferencia(jsonb), confirmar_recebimento(bigint),
  cancelar_transferencia(bigint, text), estornar_movimentacao(bigint, text),
  criar_solicitacao(jsonb), atender_solicitacao(bigint, jsonb), cancelar_solicitacao(bigint)
  to authenticated;

-- ================================================================ 0003_primeiro_administrador
-- Migração 0003: o primeiro cadastro do sistema vira administrador ativo; os seguintes entram inativos
-- como "consulta" até um administrador liberar. Também cria a linha de usuário para contas que já existiam
-- no login do Supabase sem registro na tabela (backfill).

create or replace function public.fn_novo_usuario() returns trigger
language plpgsql security definer set search_path = public as $$
declare primeiro boolean;
begin
  -- Trava para dois cadastros simultâneos não virarem ambos administradores.
  perform pg_advisory_xact_lock(hashtext('primeiro_administrador'));
  select not exists (select 1 from usuario) into primeiro;
  insert into usuario (id, nome, email, perfil, ativo)
  values (new.id, coalesce(new.raw_user_meta_data->>'nome', split_part(new.email, '@', 1)), new.email,
          case when primeiro then 'admin'::perfil_acesso else 'consulta'::perfil_acesso end,
          primeiro)
  on conflict (id) do nothing;
  return new;
end $$;

-- Contas que existem no login mas não na tabela: a mais antiga vira administrador se ainda não houver nenhum.
insert into usuario (id, nome, email, perfil, ativo)
select u.id, coalesce(u.raw_user_meta_data->>'nome', split_part(u.email, '@', 1)), u.email,
       case when not exists (select 1 from usuario where perfil = 'admin') and
                 u.id = (select id from auth.users order by created_at limit 1)
            then 'admin'::perfil_acesso else 'consulta'::perfil_acesso end,
       not exists (select 1 from usuario where perfil = 'admin') and
                 u.id = (select id from auth.users order by created_at limit 1)
from auth.users u
where not exists (select 1 from usuario x where x.id = u.id);

-- ================================================================ 0004_tecnicos_e_modo_de_envio
-- Migração 0004: técnicos cadastrados (PJ ou CLT) e modo de envio na saída para cliente.
--
-- Antes, o estoque de um técnico era ligado direto a um usuário do login. Agora o técnico é um cadastro
-- próprio (com vínculo PJ ou CLT). Ele pode ter login (usuario_id) ou não, e cada técnico tem seu estoque.
-- Na saída para cliente passam a valer o modo de envio e, quando o envio é feito por técnico, qual técnico.

create type vinculo_tecnico as enum ('pj', 'clt');

create table tecnico (
  id          serial primary key,
  nome        text not null,
  vinculo     vinculo_tecnico not null,
  usuario_id  uuid unique references usuario(id),   -- preenchido quando o técnico acessa o sistema
  ativo       boolean not null default true,
  criado_em   timestamptz not null default now()
);

-- Técnicos que já tinham estoque ligado a um usuário viram cadastro (vínculo CLT por padrão: ajuste em Cadastros).
insert into tecnico (nome, vinculo, usuario_id)
select u.nome, 'clt', u.id from local l join usuario u on u.id = l.tecnico_id;

alter table local add column tecnico_ref integer unique references tecnico(id);
update local l set tecnico_ref = t.id from tecnico t where t.usuario_id = l.tecnico_id;

-- Troca local.tecnico_id (usuário) por local.tecnico_id (cadastro de técnico). O check antigo cai junto com a coluna.
alter table local drop column tecnico_id;
alter table local rename column tecnico_ref to tecnico_id;
alter table local add constraint local_tecnico_ck check ((tipo = 'tecnico') = (tecnico_id is not null));

-- Quem entregou a saída para o cliente, modo de envio e rastreio já existem em movimentacao (modo_envio, codigo_rastreio).
alter table movimentacao add column tecnico_id integer references tecnico(id);

-- ---------------------------------------------------------------- segurança
alter table tecnico enable row level security;
create policy tecnico_ler on tecnico for select using (fn_perfil() is not null);
create policy tecnico_admin on tecnico for all using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');
create trigger aud_tecnico after insert or update or delete on tecnico for each row execute function fn_auditar();
grant select, insert, update, delete on tecnico to authenticated;
grant usage on sequence tecnico_id_seq to authenticated;

-- O técnico enxerga e opera só o estoque ligado ao cadastro dele (que aponta para o login dele).
create or replace function public.fn_pode_ver_local(p_local integer) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    case fn_perfil()
      when 'admin'    then true
      when 'consulta' then true
      when 'operador' then exists (select 1 from usuario_local ul where ul.usuario_id = auth.uid() and ul.local_id = p_local)
      when 'tecnico'  then exists (select 1 from local l join tecnico t on t.id = l.tecnico_id
                                    where l.id = p_local and t.usuario_id = auth.uid())
    end, false)
$$;

create or replace function public.fn_pode_operar_local(p_local integer) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    case fn_perfil()
      when 'admin'    then true
      when 'operador' then exists (select 1 from usuario_local ul where ul.usuario_id = auth.uid() and ul.local_id = p_local)
      when 'tecnico'  then exists (select 1 from local l join tecnico t on t.id = l.tecnico_id
                                    where l.id = p_local and t.usuario_id = auth.uid())
    end, false)
$$;

-- ---------------------------------------------------------------- registrar movimentação
-- p: {tipo, data, local_id, unidade_id, fornecedor_id, numero_nf, finalidade, chamado_url, observacao,
--     modo_envio, codigo_rastreio, tecnico_id, itens:[{produto_id, condicao, quantidade, reservado_unidade_id}]}
-- Na saída para cliente o modo de envio é obrigatório; se for "tecnico", informe qual técnico leva.
-- Quando o próprio técnico dá a baixa, o modo é "tecnico" e o técnico é ele mesmo.
create or replace function public.registrar_movimentacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo tipo_movimento := (p->>'tipo')::tipo_movimento;
  v_local integer := (p->>'local_id')::int;
  v_perfil perfil_acesso := fn_perfil();
  v_id bigint;
  v_entrada boolean := v_tipo in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE');
  v_modo modo_envio := nullif(p->>'modo_envio','')::modo_envio;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
begin
  if v_perfil is null then raise exception 'Usuário sem acesso' using errcode = '42501'; end if;
  if v_tipo = 'TRANSFERENCIA' then raise exception 'Use criar_transferencia' ; end if;
  if v_local is null then raise exception 'Informe o local'; end if;
  if not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if v_perfil = 'tecnico' and v_tipo <> 'SAIDA_CLIENTE' then
    raise exception 'Técnico só pode registrar saída para cliente' using errcode = '42501';
  end if;
  if v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') and nullif(p->>'unidade_id','') is null then
    raise exception 'Informe o cliente/unidade';
  end if;
  if v_tipo = 'AJUSTE' and nullif(p->>'observacao','') is null then
    raise exception 'Ajuste exige justificativa';
  end if;

  if v_tipo = 'SAIDA_CLIENTE' then
    if v_perfil = 'tecnico' then
      v_modo := 'tecnico';
      select t.id into v_tec from tecnico t where t.usuario_id = auth.uid();
    end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'tecnico' and v_tec is null then raise exception 'Informe o técnico que leva o material'; end if;
    if v_modo <> 'tecnico' then v_tec := null; end if;
  else
    v_modo := null; v_tec := null;
  end if;

  perform fn_travar_locais(array[v_local]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, unidade_id, fornecedor_id,
                            numero_nf, finalidade, chamado_url, observacao, modo_envio, codigo_rastreio, tecnico_id,
                            criado_por)
  values (v_tipo, 'registrado', coalesce((p->>'data')::date, current_date),
          case when v_entrada then null else v_local end,
          case when v_entrada then v_local else null end,
          nullif(p->>'unidade_id','')::int, nullif(p->>'fornecedor_id','')::int,
          nullif(p->>'numero_nf',''), nullif(p->>'finalidade','')::finalidade,
          nullif(p->>'chamado_url',''), nullif(p->>'observacao',''), v_modo,
          case when v_tipo = 'SAIDA_CLIENTE' then nullif(p->>'codigo_rastreio','') end, v_tec,
          auth.uid())
  returning id into v_id;

  if v_tipo = 'AJUSTE' then
    update movimentacao set local_destino_id = v_local, local_origem_id = null where id = v_id;
  end if;

  perform fn_gravar_itens(v_id, p->'itens');

  if exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
    raise exception 'reservar_para_unidade_id só vale em transferência';
  end if;

  if v_tipo <> 'AJUSTE' and exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  if v_tipo = 'SAIDA_CLIENTE' and exists (
       select 1 from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
        where i.movimentacao_id = v_id and i.reservado_unidade_id is not null
          and i.reservado_unidade_id is distinct from m.unidade_id) then
    raise exception 'Item reservado só pode sair para a unidade reservada';
  end if;

  perform fn_verificar_saldo(array[v_local]);
  return v_id;
end $$;

-- O operador atende o pedido do técnico enviando para o estoque do técnico que fez o pedido.
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_destino integer; v_mov bigint;
begin
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status <> 'aberta' then raise exception 'Solicitação já encerrada'; end if;
  select l.id into v_destino from local l join tecnico t on t.id = l.tecnico_id where t.usuario_id = s.tecnico_id;
  if v_destino is null then raise exception 'Técnico sem estoque cadastrado'; end if;
  v_mov := criar_transferencia(p || jsonb_build_object('destino_id', v_destino));
  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ================================================================ 0005_dedicados_e_confirmacao
-- Migração 0005: itens dedicados entram por compra, ajuste e transferência; operadores confirmam recebimento.
--
-- 1) registrar_movimentacao passa a aceitar "reservar_para_unidade_id" em ENTRADA_COMPRA e AJUSTE: o item entra
--    já reservado para a unidade do cliente (fora do estoque livre). Depois de dedicado, a movimentação dele
--    (transferir ou enviar ao cliente) é feita pela tela Dedicados, usando "reservado_unidade_id".
-- 2) confirmar_recebimento: quando o destino é o estoque de um técnico, o operador do estoque de origem e o
--    operador da base desse técnico também confirmam (útil para técnico sem login). Entre SBC e Nova Lima
--    continua valendo: só quem opera o destino confirma. Administrador sempre confirma.

create or replace function public.registrar_movimentacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo tipo_movimento := (p->>'tipo')::tipo_movimento;
  v_local integer := (p->>'local_id')::int;
  v_perfil perfil_acesso := fn_perfil();
  v_id bigint;
  v_entrada boolean := v_tipo in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE');
  v_modo modo_envio := nullif(p->>'modo_envio','')::modo_envio;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
begin
  if v_perfil is null then raise exception 'Usuário sem acesso' using errcode = '42501'; end if;
  if v_tipo = 'TRANSFERENCIA' then raise exception 'Use criar_transferencia' ; end if;
  if v_local is null then raise exception 'Informe o local'; end if;
  if not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if v_perfil = 'tecnico' and v_tipo <> 'SAIDA_CLIENTE' then
    raise exception 'Técnico só pode registrar saída para cliente' using errcode = '42501';
  end if;
  if v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') and nullif(p->>'unidade_id','') is null then
    raise exception 'Informe o cliente/unidade';
  end if;
  if v_tipo = 'AJUSTE' and nullif(p->>'observacao','') is null then
    raise exception 'Ajuste exige justificativa';
  end if;

  if v_tipo = 'SAIDA_CLIENTE' then
    if v_perfil = 'tecnico' then
      v_modo := 'tecnico';
      select t.id into v_tec from tecnico t where t.usuario_id = auth.uid();
    end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'tecnico' and v_tec is null then raise exception 'Informe o técnico que leva o material'; end if;
    if v_modo <> 'tecnico' then v_tec := null; end if;
  else
    v_modo := null; v_tec := null;
  end if;

  perform fn_travar_locais(array[v_local]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, unidade_id, fornecedor_id,
                            numero_nf, finalidade, chamado_url, observacao, modo_envio, codigo_rastreio, tecnico_id,
                            criado_por)
  values (v_tipo, 'registrado', coalesce((p->>'data')::date, current_date),
          case when v_entrada then null else v_local end,
          case when v_entrada then v_local else null end,
          nullif(p->>'unidade_id','')::int, nullif(p->>'fornecedor_id','')::int,
          nullif(p->>'numero_nf',''), nullif(p->>'finalidade','')::finalidade,
          nullif(p->>'chamado_url',''), nullif(p->>'observacao',''), v_modo,
          case when v_tipo = 'SAIDA_CLIENTE' then nullif(p->>'codigo_rastreio','') end, v_tec,
          auth.uid())
  returning id into v_id;

  if v_tipo = 'AJUSTE' then
    update movimentacao set local_destino_id = v_local, local_origem_id = null where id = v_id;
  end if;

  perform fn_gravar_itens(v_id, p->'itens');

  -- Item dedicado nasce por compra, ajuste ou transferência. Nos demais tipos não se cria dedicado.
  if v_tipo not in ('ENTRADA_COMPRA','AJUSTE')
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
    raise exception 'Item dedicado só pode ser criado por compra, ajuste ou transferência';
  end if;

  if v_tipo <> 'AJUSTE' and exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  if v_tipo = 'SAIDA_CLIENTE' and exists (
       select 1 from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
        where i.movimentacao_id = v_id and i.reservado_unidade_id is not null
          and i.reservado_unidade_id is distinct from m.unidade_id) then
    raise exception 'Item reservado só pode sair para a unidade reservada';
  end if;

  perform fn_verificar_saldo(array[v_local]);
  return v_id;
end $$;


create or replace function public.confirmar_recebimento(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare m movimentacao; v_ok boolean;
begin
  select * into m from movimentacao where id = p_id for update;
  if not found or m.tipo <> 'TRANSFERENCIA' then raise exception 'Transferência não encontrada'; end if;
  if m.status <> 'em_transito' then raise exception 'Esta transferência não está em trânsito'; end if;
  v_ok := fn_pode_operar_local(m.local_destino_id)
       or (fn_perfil() = 'operador' and exists (
             select 1 from local d where d.id = m.local_destino_id and d.tipo = 'tecnico'
                and (fn_pode_operar_local(m.local_origem_id) or (d.base_id is not null and fn_pode_operar_local(d.base_id)))));
  if not coalesce(v_ok, false) then
    raise exception 'Sem permissão para confirmar este recebimento' using errcode = '42501';
  end if;
  update movimentacao set status = 'recebido', recebido_em = now(), recebido_por = auth.uid() where id = p_id;
  insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
  values (auth.uid(), 'movimentacao', p_id::text, 'RECEBIMENTO', jsonb_build_object('status', 'recebido'));
end $$;

-- ================================================================ 0006_chicote_fmc130_fmc150
-- Migração 0006: módulos FMC 130 e FMC 150 levam o chicote correspondente (sugestão editável).
-- Se já rodou o seed.sql, este arquivo basta; ele não duplica nada.
insert into item_associado (produto_id, associado_id, quantidade)
select p.id, a.id, 1 from produto p join produto a on a.nome = 'Chicote ' || replace(p.nome, ' ', '')
 where p.nome in ('FMC 130', 'FMC 150')
on conflict do nothing;

-- ================================================================ 0007_chicote_para_todos_os_rastreadores
-- Migração 0007: regra do chicote para todos os rastreadores Ruptela, GalileoSky e Teltonika.
-- Todo rastreador Ruptela, GalileoSky e Teltonika leva o chicote correspondente (sugestão editável).
-- Cria os chicotes que ainda não existiam (ECO 5, ECO-LIGHT +S, HCV5, FMB920) e liga cada módulo ao seu.
insert into produto (nome, categoria_id)
select v.nome, (select id from categoria where nome = 'Cabos, chicotes e conexões')
  from (values ('Chicote ECO 5'), ('Chicote ECO-LIGHT +S'), ('Chicote HCV5'), ('Chicote FMB920')) as v(nome)
on conflict (nome) do nothing;

insert into item_associado (produto_id, associado_id, quantidade)
select p.id, a.id, 1
  from (values
    ('ECO 5', 'Chicote ECO 5'), ('ECO-LIGHT +S', 'Chicote ECO-LIGHT +S'), ('HCV5', 'Chicote HCV5'),
    ('GF Pro4', 'Chicote Pro4'), ('PRO5 Lite', 'Chicote Pro5'), ('TRACE 5', 'Chicote Trace5'),
    ('FMB920', 'Chicote FMB920'), ('FMC 130', 'Chicote FMC130'), ('FMC 150', 'Chicote FMC150'), ('FMC 650', 'Chicote FMC650'),
    ('Galileo 7x / 10HUB', 'Chicote Galileo'), ('GalileoSky WIFI', 'Chicote Galileo')
  ) as v(modulo, chicote)
  join produto p on p.nome = v.modulo
  join produto a on a.nome = v.chicote
on conflict do nothing;

-- ================================================================ 0008_sem_condicao_novo_usado
-- Migração 0008: o sistema deixa de separar itens novos e usados. O saldo é uma contagem única por item.
-- O que já estava registrado como "usado" passa a contar como "novo" (some na soma). A coluna continua
-- existindo, sempre "novo", para não mexer nas views e funções.
update movimentacao_item set condicao = 'novo' where condicao <> 'novo';

create or replace function public.fn_gravar_itens(p_mov bigint, p_itens jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare it jsonb;
begin
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Informe ao menos um item';
  end if;
  for it in select * from jsonb_array_elements(p_itens) loop
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade, reservado_unidade_id,
                                   reservar_para_unidade_id)
    values (p_mov,
            (it->>'produto_id')::int,
            'novo',
            (it->>'quantidade')::int,
            nullif(it->>'reservado_unidade_id','')::int,
            nullif(it->>'reservar_para_unidade_id','')::int);
  end loop;
end $$;

-- ================================================================ 0009_solicitacoes_e_agendamento
-- Migração 0009: perfil "agendamento" e solicitações com origem e destino definidos.
--
-- * Perfil novo "agendamento": vê tudo como a consulta e pode fazer solicitações de transferência.
-- * Solicitação passa a guardar de onde sai (origem) e para onde vai (destino).
--   - Técnico: pede só para o próprio estoque e só do estoque base dele (a origem não é escolhida).
--   - Administrador, operador e agendamento: escolhem origem e destino.
--   - Quem atende (administrador ou operador da origem) só confirma o envio; origem e destino já vêm do pedido.

alter type perfil_acesso add value if not exists 'agendamento';

alter table solicitacao add column if not exists origem_id  integer references local(id);
alter table solicitacao add column if not exists destino_id integer references local(id);

-- Pedidos antigos: o destino é o estoque do técnico e a origem é a base dele.
update solicitacao s set destino_id = l.id, origem_id = l.base_id
  from tecnico t join local l on l.tecnico_id = t.id
 where t.usuario_id = s.tecnico_id and s.destino_id is null;

-- Quem vê o quê (comparação por texto: o valor novo do tipo só pode ser usado depois de confirmado).
create or replace function public.fn_pode_ver_local(p_local integer) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    case fn_perfil()::text
      when 'admin'       then true
      when 'consulta'    then true
      when 'agendamento' then true
      when 'operador'    then exists (select 1 from usuario_local ul where ul.usuario_id = auth.uid() and ul.local_id = p_local)
      when 'tecnico'     then exists (select 1 from local l join tecnico t on t.id = l.tecnico_id
                                       where l.id = p_local and t.usuario_id = auth.uid())
    end, false)
$$;

drop policy if exists usuario_ler on usuario;
create policy usuario_ler on usuario for select using (
  id = auth.uid() or fn_perfil()::text in ('admin','operador','consulta','agendamento'));
drop policy if exists sol_ler on solicitacao;
create policy sol_ler on solicitacao for select using (
  tecnico_id = auth.uid() or fn_perfil()::text in ('admin','operador','consulta','agendamento'));

-- p: {itens:[{produto_id, quantidade}], chamado_url, observacao, origem_id, destino_id}
-- (técnico: origem e destino são definidos pelo sistema, a partir do estoque dele)
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint; it jsonb; v_perfil text := fn_perfil()::text; v_dest integer; v_orig integer;
begin
  if v_perfil is null or v_perfil not in ('admin','operador','tecnico','agendamento') then
    raise exception 'Sem permissão' using errcode = '42501';
  end if;
  if p->'itens' is null or jsonb_array_length(p->'itens') = 0 then raise exception 'Informe ao menos um item'; end if;

  if v_perfil = 'tecnico' then
    select l.id, l.base_id into v_dest, v_orig
      from local l join tecnico t on t.id = l.tecnico_id where t.usuario_id = auth.uid();
    if v_dest is null then raise exception 'Seu login não está ligado a um estoque de técnico. Fale com um administrador'; end if;
    if v_orig is null then raise exception 'Seu estoque não tem um estoque base definido. Fale com um administrador'; end if;
  else
    v_dest := nullif(p->>'destino_id','')::int;
    v_orig := nullif(p->>'origem_id','')::int;
    if v_dest is null or v_orig is null then raise exception 'Informe de onde sai e para onde vai'; end if;
    if v_dest = v_orig then raise exception 'Origem e destino devem ser diferentes'; end if;
  end if;

  insert into solicitacao (tecnico_id, origem_id, destino_id, chamado_url, observacao)
  values (auth.uid(), v_orig, v_dest, nullif(p->>'chamado_url',''), nullif(p->>'observacao','')) returning id into v_id;
  for it in select * from jsonb_array_elements(p->'itens') loop
    insert into solicitacao_item (solicitacao_id, produto_id, quantidade)
    values (v_id, (it->>'produto_id')::int, (it->>'quantidade')::int);
  end loop;
  return v_id;
end $$;

-- Atender = enviar do estoque de origem do pedido para o destino do pedido. Só administrador e operador.
-- p: {modo_envio, codigo_rastreio, prazo_chegada, observacao, itens}
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_mov bigint;
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status <> 'aberta' then raise exception 'Solicitação já encerrada'; end if;
  if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
  v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id));
  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ================================================================ 0010_solicitacao_dedicada
-- Migração 0010: solicitação para estoque dedicado.
-- Cada item do pedido pode ser pedido já dedicado a uma unidade de cliente ("Dedicado para"). Ao atender, a
-- transferência leva esses itens com a mesma reserva. O atendimento usa os itens do próprio pedido.

alter table solicitacao_item add column if not exists reservar_para_unidade_id integer references unidade_cliente(id);
alter table solicitacao_item drop constraint if exists solicitacao_item_pkey;
create unique index if not exists solicitacao_item_unico
  on solicitacao_item (solicitacao_id, produto_id, coalesce(reservar_para_unidade_id, 0));

-- p: {itens:[{produto_id, quantidade, reservar_para_unidade_id}], chamado_url, observacao, origem_id, destino_id}
-- (técnico: origem e destino são definidos pelo sistema, a partir do estoque dele)
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint; it jsonb; v_perfil text := fn_perfil()::text; v_dest integer; v_orig integer;
begin
  if v_perfil is null or v_perfil not in ('admin','operador','tecnico','agendamento') then
    raise exception 'Sem permissão' using errcode = '42501';
  end if;
  if p->'itens' is null or jsonb_array_length(p->'itens') = 0 then raise exception 'Informe ao menos um item'; end if;

  if v_perfil = 'tecnico' then
    select l.id, l.base_id into v_dest, v_orig
      from local l join tecnico t on t.id = l.tecnico_id where t.usuario_id = auth.uid();
    if v_dest is null then raise exception 'Seu login não está ligado a um estoque de técnico. Fale com um administrador'; end if;
    if v_orig is null then raise exception 'Seu estoque não tem um estoque base definido. Fale com um administrador'; end if;
  else
    v_dest := nullif(p->>'destino_id','')::int;
    v_orig := nullif(p->>'origem_id','')::int;
    if v_dest is null or v_orig is null then raise exception 'Informe de onde sai e para onde vai'; end if;
    if v_dest = v_orig then raise exception 'Origem e destino devem ser diferentes'; end if;
  end if;

  insert into solicitacao (tecnico_id, origem_id, destino_id, chamado_url, observacao)
  values (auth.uid(), v_orig, v_dest, nullif(p->>'chamado_url',''), nullif(p->>'observacao','')) returning id into v_id;
  for it in select * from jsonb_array_elements(p->'itens') loop
    insert into solicitacao_item (solicitacao_id, produto_id, quantidade, reservar_para_unidade_id)
    values (v_id, (it->>'produto_id')::int, (it->>'quantidade')::int, nullif(it->>'reservar_para_unidade_id','')::int);
  end loop;
  return v_id;
end $$;

-- Atender = enviar do estoque de origem do pedido para o destino do pedido. Só administrador e operador.
-- p: {modo_envio, codigo_rastreio, prazo_chegada, observacao}; os itens vêm do próprio pedido
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_mov bigint; v_itens jsonb;
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
  select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                      'reservar_para_unidade_id', reservar_para_unidade_id,
                                      -- p.chips: {"<produto_id>|<unidade dedicada ou vazio>": "claro"}; sem escolha = módulo sem chip
                                      'condicao', coalesce(p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')), 'novo')))
    into v_itens from solicitacao_item where solicitacao_id = p_id;
  v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));
  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- Aceitar = o operador/administrador assume o pedido: vai para "em produção" com 1 dia de prazo para finalizar.
create or replace function public.aceitar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador aceitam solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aberta' then raise exception 'Só dá para aceitar solicitação aberta'; end if;
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day' where id = p_id;
end $$;
revoke execute on function public.aceitar_solicitacao(bigint) from public, anon;
grant execute on function public.aceitar_solicitacao(bigint) to authenticated;

-- ================================================================ 0011_chips
-- Chips dos módulos de telemetria. O saldo do módulo é separado pelo chip instalado (coluna "condicao":
-- 'novo' = sem chip). Chips avulsos são itens normais (produto.chip_tipo). "Trocar chip" converte módulos e
-- mexe nos chips avulsos; um chip que não funcionou pode ser descartado.

create or replace function public.fn_rotulo_chip(c text) returns text language sql immutable as $$
  select case c when 'novo' then 'sem chip' when 'claro' then 'Claro' when 'vivo' then 'Vivo'
                when 'arqia' then 'Arqia' else c end
$$;

create or replace view efeito_estoque with (security_invoker = true) as
select m.local_destino_id as local_id, i.produto_id, i.condicao,
       coalesce(i.reservar_para_unidade_id, i.reservado_unidade_id) as reservado_unidade_id, i.quantidade as delta
  from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
 where m.local_destino_id is not null
   and ((m.tipo::text in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE','AJUSTE','TROCA_CHIP') and m.status = 'registrado')
     or (m.tipo = 'TRANSFERENCIA' and m.status = 'recebido'))
union all
select m.local_origem_id, i.produto_id, i.condicao, i.reservado_unidade_id, -i.quantidade
  from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
 where m.local_origem_id is not null
   and ((m.tipo in ('SAIDA_CLIENTE','CONSUMO_INTERNO','DESCARTE') and m.status = 'registrado')
     or (m.tipo = 'TRANSFERENCIA' and m.status in ('em_transito','recebido')));

create or replace function public.fn_verificar_saldo(p_locais integer[]) returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in
    select e.local_id, e.produto_id, e.condicao, e.reservado_unidade_id, sum(e.delta) as q
      from efeito_estoque e
     where e.local_id = any (p_locais)
     group by 1,2,3,4
    having sum(e.delta) < 0
     limit 1
  loop
    raise exception 'Saldo insuficiente: %, local %, quantidade faltando %',
      (select nome from produto where id = r.produto_id) ||
      case when exists (select 1 from produto where id = r.produto_id and usa_chip)
           then ' (' || fn_rotulo_chip(r.condicao::text) || ')' else '' end,
      (select nome from local where id = r.local_id), -r.q
      using errcode = 'P0001';
  end loop;
end $$;

create or replace function public.fn_gravar_itens(p_mov bigint, p_itens jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare it jsonb; v_pid integer; v_chip text;
begin
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Informe ao menos um item';
  end if;
  for it in select * from jsonb_array_elements(p_itens) loop
    v_pid := (it->>'produto_id')::int;
    -- só módulos com chip guardam o chip; os demais itens ficam sempre em 'novo'
    v_chip := case when exists (select 1 from produto where id = v_pid and usa_chip)
                   then coalesce(nullif(it->>'condicao',''), 'novo') else 'novo' end;
    if v_chip not in ('novo','claro','vivo','arqia') then raise exception 'Chip inválido: %', v_chip; end if;
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade, reservado_unidade_id,
                                   reservar_para_unidade_id)
    values (p_mov, v_pid, v_chip::condicao_item, (it->>'quantidade')::int,
            nullif(it->>'reservado_unidade_id','')::int,
            nullif(it->>'reservar_para_unidade_id','')::int);
  end loop;
end $$;

-- Trocar chip: converte módulos de "de" para "para" (sem chip, Claro, Vivo, Arqia).
-- Instalar chip avulso baixa o chip avulso; o chip retirado volta ao estoque avulso ou é descartado.
-- p: {local_id, produto_id, quantidade, de, para, chip_retirado ('estoque'|'descartar'), observacao, data}
create or replace function public.trocar_chip(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_local integer := (p->>'local_id')::int; v_prod integer := (p->>'produto_id')::int;
  v_qtd integer := (p->>'quantidade')::int;
  v_de text := coalesce(nullif(p->>'de',''), 'novo'); v_para text := coalesce(nullif(p->>'para',''), 'novo');
  v_dest text := coalesce(nullif(p->>'chip_retirado',''), 'estoque');
  v_id bigint; v_chip_de integer; v_chip_para integer; v_obs text := nullif(p->>'observacao','');
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam chip' using errcode = '42501';
  end if;
  if v_local is null or not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if not exists (select 1 from produto where id = v_prod and usa_chip) then raise exception 'Este item não usa chip'; end if;
  if v_qtd is null or v_qtd <= 0 then raise exception 'Quantidade deve ser maior que zero'; end if;
  if v_de not in ('novo','claro','vivo','arqia') or v_para not in ('novo','claro','vivo','arqia') then
    raise exception 'Chip inválido';
  end if;
  -- Mesmo chip de antes só faz sentido para substituir um chip ruim: o antigo é descartado e sai outro avulso.
  if v_de = v_para and (v_de = 'novo' or coalesce(nullif(p->>'chip_retirado',''), 'estoque') <> 'descartar') then
    raise exception 'Para trocar por outro chip da mesma operadora, escolha descartar o chip retirado';
  end if;
  if v_dest not in ('estoque','descartar') then raise exception 'chip_retirado deve ser estoque ou descartar'; end if;
  if v_dest = 'descartar' and v_de <> 'novo' and v_obs is null then
    raise exception 'Descartar chip exige o motivo (ex.: módulo não comunicou)';
  end if;
  if v_de <> 'novo' then select id into v_chip_de from produto where chip_tipo = v_de and ativo order by id limit 1;
    if v_chip_de is null then raise exception 'Não há item de chip avulso cadastrado para %', fn_rotulo_chip(v_de); end if; end if;
  if v_para <> 'novo' then select id into v_chip_para from produto where chip_tipo = v_para and ativo order by id limit 1;
    if v_chip_para is null then raise exception 'Não há item de chip avulso cadastrado para %', fn_rotulo_chip(v_para); end if; end if;

  perform fn_travar_locais(array[v_local]);
  insert into movimentacao (tipo, status, data, local_destino_id, observacao, criado_por)
  values ('TROCA_CHIP', 'registrado', coalesce((p->>'data')::date, current_date), v_local,
          concat_ws(E'\n', case when v_de = v_para then 'Chip ' || fn_rotulo_chip(v_de) || ' substituído por outro' else fn_rotulo_chip(v_de) || ' → ' || fn_rotulo_chip(v_para) end ||
                    case when v_de <> 'novo' and v_dest = 'descartar' then ' (chip retirado descartado)' else '' end, v_obs), auth.uid())
  returning id into v_id;
  if v_de <> v_para then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values
      (v_id, v_prod, v_de::condicao_item, -v_qtd), (v_id, v_prod, v_para::condicao_item, v_qtd);
  end if;
  if v_chip_de is not null and v_dest = 'estoque' then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values (v_id, v_chip_de, 'novo', v_qtd);
  end if;
  if v_chip_para is not null then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values (v_id, v_chip_para, 'novo', -v_qtd);
  end if;
  perform fn_verificar_saldo(array[v_local]);
  return v_id;
end $$;
revoke execute on function public.trocar_chip(jsonb) from public, anon;
grant execute on function public.trocar_chip(jsonb) to authenticated;

-- ================================================================ 0012_regras_de_solicitacao
-- Agendamento: só faz solicitação "do estoque dele para um técnico" (saída para cliente), informando o cliente.
--   O estoque dele é o liberado em Usuários (um só). Pode tirar do estoque livre ou do dedicado de um cliente
--   (o alerta de cliente diferente é mostrado na tela, na hora de enviar).
-- Administrador e operador: "estoque → técnico" (cliente opcional) e "estoque → estoque", de qualquer origem.
-- Dar andamento (aceitar/atender): o operador só nas solicitações cuja origem é um estoque que ele opera; o administrador em todas.
alter table solicitacao add column if not exists unidade_id integer references unidade_cliente(id);   -- cliente da saída
alter table solicitacao_item add column if not exists reservado_unidade_id integer references unidade_cliente(id);  -- sai do dedicado deste cliente
drop index if exists solicitacao_item_unico;
create unique index solicitacao_item_unico
  on solicitacao_item (solicitacao_id, produto_id, coalesce(reservar_para_unidade_id, 0), coalesce(reservado_unidade_id, 0));

-- p: {itens:[{produto_id, quantidade, reservar_para_unidade_id, reservado_unidade_id}], chamado_url, observacao, origem_id, destino_id, unidade_id}
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint; it jsonb; v_perfil text := fn_perfil()::text; v_dest integer; v_orig integer;
        v_un integer := nullif(p->>'unidade_id','')::int; v_n integer;
begin
  if v_perfil is null or v_perfil not in ('admin','operador','tecnico','agendamento') then
    raise exception 'Sem permissão' using errcode = '42501';
  end if;
  if p->'itens' is null or jsonb_array_length(p->'itens') = 0 then raise exception 'Informe ao menos um item'; end if;

  if v_perfil = 'tecnico' then
    select l.id, l.base_id into v_dest, v_orig
      from local l join tecnico t on t.id = l.tecnico_id where t.usuario_id = auth.uid();
    if v_dest is null then raise exception 'Seu login não está ligado a um estoque de técnico. Fale com um administrador'; end if;
    if v_orig is null then raise exception 'Seu estoque não tem um estoque base definido. Fale com um administrador'; end if;
    v_un := null;
  elsif v_perfil = 'agendamento' then
    select count(*), min(ul.local_id) into v_n, v_orig
      from usuario_local ul join local l on l.id = ul.local_id where ul.usuario_id = auth.uid() and l.tipo = 'estoque';
    if v_n <> 1 then raise exception 'Seu acesso ainda não tem um estoque definido. Fale com um administrador'; end if;
    v_dest := nullif(p->>'destino_id','')::int;
    if v_dest is null or not exists (select 1 from local where id = v_dest and tipo = 'tecnico') then
      raise exception 'O agendamento solicita do seu estoque para um técnico';
    end if;
    if v_un is null then raise exception 'Informe o cliente'; end if;
    if exists (select 1 from jsonb_array_elements(p->'itens') x where nullif(x->>'reservar_para_unidade_id','') is not null) then
      raise exception 'O agendamento só pode tirar de estoque livre ou dedicado, não criar dedicado';
    end if;
  else
    v_dest := nullif(p->>'destino_id','')::int;
    v_orig := nullif(p->>'origem_id','')::int;
    if v_dest is null or v_orig is null then raise exception 'Informe de onde sai e para onde vai'; end if;
    if v_dest = v_orig then raise exception 'Origem e destino devem ser diferentes'; end if;
    if not exists (select 1 from local where id = v_dest and tipo = 'tecnico') then v_un := null; end if;  -- cliente só em "estoque → técnico"
  end if;
  if exists (select 1 from jsonb_array_elements(p->'itens') x
              where nullif(x->>'reservar_para_unidade_id','') is not null and nullif(x->>'reservado_unidade_id','') is not null) then
    raise exception 'Um item não pode sair de um dedicado e ser dedicado ao mesmo tempo';
  end if;

  insert into solicitacao (tecnico_id, origem_id, destino_id, unidade_id, chamado_url, observacao)
  values (auth.uid(), v_orig, v_dest, v_un, nullif(p->>'chamado_url',''), nullif(p->>'observacao','')) returning id into v_id;
  for it in select * from jsonb_array_elements(p->'itens') loop
    insert into solicitacao_item (solicitacao_id, produto_id, quantidade, reservar_para_unidade_id, reservado_unidade_id)
    values (v_id, (it->>'produto_id')::int, (it->>'quantidade')::int,
            nullif(it->>'reservar_para_unidade_id','')::int, nullif(it->>'reservado_unidade_id','')::int);
  end loop;
  return v_id;
end $$;

create or replace function public.aceitar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador aceitam solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aberta' then raise exception 'Só dá para aceitar solicitação aberta'; end if;
  if fn_perfil()::text = 'operador' and not fn_pode_operar_local(s.origem_id) then
    raise exception 'Só quem opera o estoque de origem (%) dá andamento a esta solicitação', (select nome from local where id = s.origem_id) using errcode = '42501';
  end if;
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day' where id = p_id;
end $$;

create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_mov bigint; v_itens jsonb;
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
  select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                      'reservar_para_unidade_id', reservar_para_unidade_id,
                                      'reservado_unidade_id', reservado_unidade_id,
                                      -- p.chips: {"<produto_id>|<unidade dedicada ou vazio>": "claro"}; sem escolha = módulo sem chip
                                      'condicao', coalesce(p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')), 'novo')))
    into v_itens from solicitacao_item where solicitacao_id = p_id;
  v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));
  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ================================================================ dados iniciais (seed)
-- Carga inicial: locais, categorias, fornecedores e os 90 itens do catálogo (modelagem/catalogo-itens.csv).
insert into local (nome, tipo) values ('São Bernardo (SBC)', 'estoque'), ('Nova Lima', 'estoque');
insert into categoria (nome) values
  ('Rastreamento e telemetria'),
  ('Câmeras'),
  ('MDVR e monitores'),
  ('Cabos, chicotes e conexões'),
  ('Tablets e acessórios'),
  ('RFID e identificação'),
  ('Alimentação e conversores'),
  ('Sensores e sinalização'),
  ('Automação e controle'),
  ('Comunicação e conectividade'),
  ('Armazenamento de dados'),
  ('Caixas e gabinetes'),
  ('Controle de abastecimento e comboio'),
  ('Navegação e orientação veicular'),
  ('Integração veicular');
insert into fornecedor (nome) values
  ('Ruptela'),
  ('Teltonika'),
  ('SGBras'),
  ('Omnicomm'),
  ('Suntech'),
  ('Intelbrás'),
  ('Mercado Livre'),
  ('Securitek'),
  ('Roboflex'),
  ('Drexia'),
  ('M11N Baterias'),
  ('Anderson Conversores'),
  ('MCE Técnica'),
  ('AutoSender'),
  ('PrimeField'),
  ('Finder Tech'),
  ('CTA');
insert into produto (nome, categoria_id, fabricante, fornecedor_id, prazo_medio_dias, estoque_minimo)
select v.nome, c.id, nullif(v.fabricante,''), f.id, nullif(v.prazo,'')::int, coalesce(nullif(v.minimo,'')::int, 0)
from (values
  ('ECO 5', 'Rastreamento e telemetria', 'Ruptela', 'Ruptela', '', '0'),
  ('ECO-LIGHT +S', 'Rastreamento e telemetria', 'Ruptela', 'Ruptela', '', '0'),
  ('FMB920', 'Rastreamento e telemetria', 'Teltonika', 'Teltonika', '', '0'),
  ('FMC 130', 'Rastreamento e telemetria', 'Teltonika', 'Teltonika', '25', '150'),
  ('FMC 150', 'Rastreamento e telemetria', 'Teltonika', 'Teltonika', '25', '200'),
  ('FMC 650', 'Rastreamento e telemetria', 'Teltonika', 'Teltonika', '25', '250'),
  ('Galileo 7x / 10HUB', 'Rastreamento e telemetria', 'GalileoSky', 'SGBras', '15', '100'),
  ('GalileoSky WIFI', 'Rastreamento e telemetria', 'GalileoSky', '', '', '0'),
  ('GF Pro4', 'Rastreamento e telemetria', 'Ruptela', 'Ruptela', '', '0'),
  ('HCV5', 'Rastreamento e telemetria', 'Ruptela', 'Ruptela', '', '0'),
  ('Omnicomm Optim', 'Rastreamento e telemetria', 'Omnicomm', 'Omnicomm', '', '20'),
  ('Omnicomm Profi', 'Rastreamento e telemetria', 'Omnicomm', 'Omnicomm', '', '0'),
  ('PRO5 Lite', 'Rastreamento e telemetria', 'Ruptela', 'Ruptela', '30', '0'),
  ('TRACE 5', 'Rastreamento e telemetria', 'Ruptela', 'Ruptela', '30', '0'),
  ('SUNTECH Plug Play', 'Rastreamento e telemetria', 'Suntech', 'Suntech', '15', '0'),
  ('Camera Contexto (3Fios)', 'Câmeras', '', 'Intelbrás', '30', '0'),
  ('Camera Contexto (3Fios) DashCAM', 'Câmeras', '', 'Intelbrás', '30', '0'),
  ('Camera Fadiga (T)', 'Câmeras', '', 'Intelbrás', '30', '0'),
  ('Camera Fadiga (T) DashCAM', 'Câmeras', '', 'Intelbrás', '30', '0'),
  ('Camera frontal (vermelha)', 'Câmeras', '', 'Intelbrás', '30', '0'),
  ('Camera IP', 'Câmeras', '', 'Intelbrás', '30', '0'),
  ('Camera de ré', 'Câmeras', '', 'Mercado Livre', '10', '0'),
  ('Camera Contadora passageiros', 'Câmeras', '', 'Intelbrás', '30', '0'),
  ('DashCAM', 'MDVR e monitores', '', 'Intelbrás', '30', '0'),
  ('MDVR Intelbras 3404', 'MDVR e monitores', '', 'Intelbrás', '30', '0'),
  ('MDVR Intelbras 5404', 'MDVR e monitores', '', 'Intelbrás', '30', '0'),
  ('Monitor Intelbras CP4', 'MDVR e monitores', '', 'Intelbrás', '30', '0'),
  ('Monitor de alarme', 'MDVR e monitores', '', 'Intelbrás', '30', '0'),
  ('Cabo rede 3 metros', 'Cabos, chicotes e conexões', '', 'Intelbrás', '30', '0'),
  ('Chicote Pro5', 'Cabos, chicotes e conexões', '', 'Securitek', '30', '0'),
  ('Chicote Pro4', 'Cabos, chicotes e conexões', '', 'Securitek', '30', '0'),
  ('Chicote Trace5', 'Cabos, chicotes e conexões', '', 'Securitek', '30', '0'),
  ('Chicote FMC650', 'Cabos, chicotes e conexões', '', 'Securitek', '30', '0'),
  ('Chicote FMC150', 'Cabos, chicotes e conexões', '', '', '', ''),
  ('Chicote FMC130', 'Cabos, chicotes e conexões', '', '', '', ''),
  ('Chicote Galileo', 'Cabos, chicotes e conexões', '', '', '', ''),
  ('Extensão cameras Intelbras', 'Cabos, chicotes e conexões', '', 'Intelbrás', '30', '0'),
  ('Extensão cameras Intelbras DashCAM', 'Cabos, chicotes e conexões', '', 'Intelbrás', '30', '0'),
  ('Switch cabo rede Intelbras', 'Cabos, chicotes e conexões', '', 'Intelbrás', '30', '0'),
  ('Tablet Multilaser 7''''', 'Tablets e acessórios', '', 'Roboflex', '20', '0'),
  ('Tablet Samsung', 'Tablets e acessórios', '', 'Roboflex', '20', '20'),
  ('Suporte Case Tablet Multilaser 7"', 'Tablets e acessórios', '', 'Roboflex', '20', '0'),
  ('Suporte Case Tablet Multilaser 7" TURTURCASE', 'Tablets e acessórios', '', 'Roboflex', '20', '0'),
  ('Suporte Case Tablet Samsung 8"', 'Tablets e acessórios', '', 'Roboflex', '20', '30'),
  ('Suporte Case Tablet Samsung Ventilada', 'Tablets e acessórios', '', 'Roboflex', '20', '0'),
  ('Suporte Tablet Multilaser 7"', 'Tablets e acessórios', '', 'Roboflex', '20', '0'),
  ('Suporte Tablet Multilaser 7" TURTURCASE', 'Tablets e acessórios', '', 'Roboflex', '20', '0'),
  ('Suporte Tablet Samsung 8"', 'Tablets e acessórios', '', 'Roboflex', '20', '20'),
  ('Suporte Ventosa', 'Tablets e acessórios', '', 'Roboflex', '20', '20'),
  ('Carregador DC/DC 12V Tablet Roboflex', 'Tablets e acessórios', '', 'Roboflex', '20', '30'),
  ('Cartão RFID 125', 'RFID e identificação', '', 'Mercado Livre', '5', '200'),
  ('Cartão RFID 13,56', 'RFID e identificação', '', 'Mercado Livre', '5', '500'),
  ('Leitor RFID 125 DREXIA', 'RFID e identificação', '', 'SGBras', '15', '0'),
  ('Leitor RFID 125 SGBRAS', 'RFID e identificação', '', 'SGBras', '15', '0'),
  ('Leitor RFID 13,56 / 125', 'RFID e identificação', '', 'SGBras', '15', '500'),
  ('Leitor RFID 13,56 DREXIA', 'RFID e identificação', '', 'Drexia', '', '0'),
  ('Leitor RFID 13,56 SGBRAS', 'RFID e identificação', '', 'SGBras', '15', '0'),
  ('Baterias Plug&Play M11', 'Alimentação e conversores', '', 'M11N Baterias', '15', '5'),
  ('Carregador Plug Play', 'Alimentação e conversores', '', 'M11N Baterias', '15', '5'),
  ('Conversor locomotiva 1 Amper', 'Alimentação e conversores', '', 'Anderson Conversores', '10', '0'),
  ('Conversor locomotiva 3 Amper', 'Alimentação e conversores', '', 'Anderson Conversores', '10', '20'),
  ('Conversor locomotiva 15 Amper', 'Alimentação e conversores', '', 'MCE Técnica', '15', '0'),
  ('Sensor de temperatura', 'Sensores e sinalização', '', 'AutoSender', '10', '20'),
  ('Sensor Betoneira', 'Sensores e sinalização', '', 'AutoSender', '10', '0'),
  ('Buzzer', 'Sensores e sinalização', '', 'Mercado Livre', '10', '200'),
  ('Repetir de Sinal WIFI', 'Sensores e sinalização', '', 'PrimeField', '30', '0'),
  ('Leitor EasyCAN', 'Sensores e sinalização', '', 'Teltonika', '30', '50'),
  ('Relé Bloqueio 12 Volts', 'Automação e controle', '', 'Mercado Livre', '10', '30'),
  ('Relé Bloqueio 24 Volts', 'Automação e controle', '', 'Mercado Livre', '10', '30'),
  ('Relé Finder', 'Automação e controle', '', 'Finder Tech', '30', '30'),
  ('Velocimetro Universal', 'Automação e controle', '', 'Mercado Livre', '10', '0'),
  ('Valvula Solenoide CTA', 'Automação e controle', '', 'Securitek', '30', '0'),
  ('Antena Move2GO', 'Comunicação e conectividade', '', 'PrimeField', '', '0'),
  ('Chip Claro M2M', 'Comunicação e conectividade', '', 'Securitek', '30', '0'),
  ('Chip Vivo M2M', 'Comunicação e conectividade', '', 'Securitek', '30', '100'),
  ('Chip Arqia M2M', 'Comunicação e conectividade', '', 'Securitek', '30', '0'),
  ('Chip Claro Voz e Dados', 'Comunicação e conectividade', '', 'Securitek', '30', '0'),
  ('Chip Vivo Voz e Dados', 'Comunicação e conectividade', '', 'Securitek', '30', '0'),
  ('Chip Arqia Voz e Dados', 'Comunicação e conectividade', '', 'Securitek', '30', '0'),
  ('Cartão Memória 128GB', 'Armazenamento de dados', '', 'Intelbrás', '30', '0'),
  ('Cartão Memória 256GB', 'Armazenamento de dados', '', 'Intelbrás', '30', '0'),
  ('Cartão Memória Galileo', 'Armazenamento de dados', '', 'SGBras', '15', '0'),
  ('Cartão Memória 128GB MICRO SD', 'Armazenamento de dados', '', 'Intelbrás', '30', '0'),
  ('Cartão Memória 256GB MICRO SD', 'Armazenamento de dados', '', 'Intelbrás', '30', '0'),
  ('Caixa patola Locomotiva', 'Caixas e gabinetes', '', 'Mercado Livre', '10', '5'),
  ('Caixa patola para Fadiga', 'Caixas e gabinetes', '', 'Mercado Livre', '10', '50'),
  ('KIT CTA Comboio', 'Controle de abastecimento e comboio', '', 'CTA', '30', '0'),
  ('KIT CTA Posto fixo', 'Controle de abastecimento e comboio', '', 'CTA', '30', '0'),
  ('Galielo Rotograma falado', 'Navegação e orientação veicular', '', 'SGBras', '15', '20'),
  ('Smartlink Carretinha', 'Integração veicular', '', 'PrimeField', '30', '0')
) as v(nome, categoria, fabricante, fornecedor, prazo, minimo)
join categoria c on c.nome = v.categoria
left join fornecedor f on f.nome = v.fornecedor;

-- Itens que andam juntos (sugestão editável): módulo Galileo leva chicote Galileo.
insert into item_associado (produto_id, associado_id, quantidade)
select p.id, a.id, 1 from produto p, produto a
 where p.nome in ('Galileo 7x / 10HUB', 'GalileoSky WIFI') and a.nome = 'Chicote Galileo';

-- Módulos Teltonika FMC130 e FMC150 também levam o chicote correspondente (sugestão editável).
insert into item_associado (produto_id, associado_id, quantidade)
select p.id, a.id, 1 from produto p join produto a on a.nome = 'Chicote ' || replace(p.nome, ' ', '')
 where p.nome in ('FMC 130', 'FMC 150')
on conflict do nothing;

-- Todo rastreador Ruptela, GalileoSky e Teltonika leva o chicote correspondente (sugestão editável).
-- Cria os chicotes que ainda não existiam (ECO 5, ECO-LIGHT +S, HCV5, FMB920) e liga cada módulo ao seu.
insert into produto (nome, categoria_id)
select v.nome, (select id from categoria where nome = 'Cabos, chicotes e conexões')
  from (values ('Chicote ECO 5'), ('Chicote ECO-LIGHT +S'), ('Chicote HCV5'), ('Chicote FMB920')) as v(nome)
on conflict (nome) do nothing;

insert into item_associado (produto_id, associado_id, quantidade)
select p.id, a.id, 1
  from (values
    ('ECO 5', 'Chicote ECO 5'), ('ECO-LIGHT +S', 'Chicote ECO-LIGHT +S'), ('HCV5', 'Chicote HCV5'),
    ('GF Pro4', 'Chicote Pro4'), ('PRO5 Lite', 'Chicote Pro5'), ('TRACE 5', 'Chicote Trace5'),
    ('FMB920', 'Chicote FMB920'), ('FMC 130', 'Chicote FMC130'), ('FMC 150', 'Chicote FMC150'), ('FMC 650', 'Chicote FMC650'),
    ('Galileo 7x / 10HUB', 'Chicote Galileo'), ('GalileoSky WIFI', 'Chicote Galileo')
  ) as v(modulo, chicote)
  join produto p on p.nome = v.modulo
  join produto a on a.nome = v.chicote
on conflict do nothing;

-- ================================================================ 0011_chips (dados)
-- Dados dos chips: quais itens são módulos com chip e quais são chips avulsos.
update produto set usa_chip = true
 where fabricante in ('Ruptela','Teltonika','GalileoSky')
   and categoria_id = (select id from categoria where nome = 'Rastreamento e telemetria');
update produto set chip_tipo = 'claro' where nome = 'Chip Claro M2M';
update produto set chip_tipo = 'vivo'  where nome = 'Chip Vivo M2M';
update produto set chip_tipo = 'arqia'  where nome = 'Chip Arqia M2M';


-- ================================================================ 0013_catalogo
-- Catálogo novo (77 itens) e chip Arqia como uma operadora só (mesmo conteúdo de atualizar_catalogo.sql).


-- ---------------------------------------------------------------- 1. Arqia: uma operadora só
-- Renomear o valor do enum mantém as linhas existentes; o que era arquia_vivo passa para arqia.
-- Aceita qualquer estado anterior: arquia_claro/arquia_vivo (chips antigos), arquia (nome provisório) ou arqia.
do $$ begin
  if not exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid
                  where t.typname = 'condicao_item' and e.enumlabel = 'arqia') then
    if exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid
                where t.typname = 'condicao_item' and e.enumlabel = 'arquia') then
      alter type condicao_item rename value 'arquia' to 'arqia';
    elsif exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid
                   where t.typname = 'condicao_item' and e.enumlabel = 'arquia_claro') then
      alter type condicao_item rename value 'arquia_claro' to 'arqia';
    end if;
  end if;
end $$;
update movimentacao_item set condicao = 'arqia' where condicao::text in ('arquia', 'arquia_claro', 'arquia_vivo');
update produto set chip_tipo = 'arqia' where chip_tipo in ('arquia', 'arquia_claro', 'arquia_vivo');

create or replace function public.fn_rotulo_chip(c text) returns text language sql immutable as $$
  select case c when 'novo' then 'sem chip' when 'claro' then 'Claro' when 'vivo' then 'Vivo'
                when 'arqia' then 'Arqia' else c end
$$;

create or replace function public.fn_gravar_itens(p_mov bigint, p_itens jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare it jsonb; v_pid integer; v_chip text;
begin
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Informe ao menos um item';
  end if;
  for it in select * from jsonb_array_elements(p_itens) loop
    v_pid := (it->>'produto_id')::int;
    -- só módulos com chip guardam o chip; os demais itens ficam sempre em 'novo'
    v_chip := case when exists (select 1 from produto where id = v_pid and usa_chip)
                   then coalesce(nullif(it->>'condicao',''), 'novo') else 'novo' end;
    if v_chip not in ('novo','claro','vivo','arqia') then raise exception 'Chip inválido: %', v_chip; end if;
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade, reservado_unidade_id,
                                   reservar_para_unidade_id)
    values (p_mov, v_pid, v_chip::condicao_item, (it->>'quantidade')::int,
            nullif(it->>'reservado_unidade_id','')::int,
            nullif(it->>'reservar_para_unidade_id','')::int);
  end loop;
end $$;

-- Trocar chip: converte módulos de "de" para "para" (sem chip, Claro, Vivo, Arqia).
-- Instalar chip avulso baixa o chip avulso; o chip retirado volta ao estoque avulso ou é descartado.
-- p: {local_id, produto_id, quantidade, de, para, chip_retirado ('estoque'|'descartar'), observacao, data}
create or replace function public.trocar_chip(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_local integer := (p->>'local_id')::int; v_prod integer := (p->>'produto_id')::int;
  v_qtd integer := (p->>'quantidade')::int;
  v_de text := coalesce(nullif(p->>'de',''), 'novo'); v_para text := coalesce(nullif(p->>'para',''), 'novo');
  v_dest text := coalesce(nullif(p->>'chip_retirado',''), 'estoque');
  v_id bigint; v_chip_de integer; v_chip_para integer; v_obs text := nullif(p->>'observacao','');
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam chip' using errcode = '42501';
  end if;
  if v_local is null or not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if not exists (select 1 from produto where id = v_prod and usa_chip) then raise exception 'Este item não usa chip'; end if;
  if v_qtd is null or v_qtd <= 0 then raise exception 'Quantidade deve ser maior que zero'; end if;
  if v_de not in ('novo','claro','vivo','arqia') or v_para not in ('novo','claro','vivo','arqia') then
    raise exception 'Chip inválido';
  end if;
  -- Mesmo chip de antes só faz sentido para substituir um chip ruim: o antigo é descartado e sai outro avulso.
  if v_de = v_para and (v_de = 'novo' or v_dest <> 'descartar') then
    raise exception 'Para trocar por outro chip da mesma operadora, escolha descartar o chip retirado';
  end if;
  if v_dest not in ('estoque','descartar') then raise exception 'chip_retirado deve ser estoque ou descartar'; end if;
  if v_dest = 'descartar' and v_de <> 'novo' and v_obs is null then
    raise exception 'Descartar chip exige o motivo (ex.: módulo não comunicou)';
  end if;
  if v_de <> 'novo' then select id into v_chip_de from produto where chip_tipo = v_de and ativo order by id limit 1;
    if v_chip_de is null then raise exception 'Não há item de chip avulso cadastrado para %', fn_rotulo_chip(v_de); end if; end if;
  if v_para <> 'novo' then select id into v_chip_para from produto where chip_tipo = v_para and ativo order by id limit 1;
    if v_chip_para is null then raise exception 'Não há item de chip avulso cadastrado para %', fn_rotulo_chip(v_para); end if; end if;

  perform fn_travar_locais(array[v_local]);
  insert into movimentacao (tipo, status, data, local_destino_id, observacao, criado_por)
  values ('TROCA_CHIP', 'registrado', coalesce((p->>'data')::date, current_date), v_local,
          concat_ws(E'\n', case when v_de = v_para then 'Chip ' || fn_rotulo_chip(v_de) || ' substituído por outro' else fn_rotulo_chip(v_de) || ' → ' || fn_rotulo_chip(v_para) end ||
                    case when v_de <> 'novo' and v_dest = 'descartar' then ' (chip retirado descartado)' else '' end, v_obs), auth.uid())
  returning id into v_id;
  if v_de <> v_para then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values
      (v_id, v_prod, v_de::condicao_item, -v_qtd), (v_id, v_prod, v_para::condicao_item, v_qtd);
  end if;
  if v_chip_de is not null and v_dest = 'estoque' then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values (v_id, v_chip_de, 'novo', v_qtd);
  end if;
  if v_chip_para is not null then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values (v_id, v_chip_para, 'novo', -v_qtd);
  end if;
  perform fn_verificar_saldo(array[v_local]);
  return v_id;
end $$;

-- Chip avulso da Arqia: "Chip Arqia M2M". O que estava em Arqia Claro/Vivo M2M passa para ele.
update produto set chip_tipo = 'arqia' where nome = 'Chip Arqia M2M';
update movimentacao_item set produto_id = (select id from produto where nome = 'Chip Arqia M2M')
 where produto_id in (select id from produto where nome in ('Chip Arqia Claro M2M', 'Chip Arqia Vivo M2M'));
update pedido_compra set produto_id = (select id from produto where nome = 'Chip Arqia M2M')
 where produto_id in (select id from produto where nome in ('Chip Arqia Claro M2M', 'Chip Arqia Vivo M2M'));
-- Solicitações: a linha (solicitação, item, reservas) é única. Soma na linha do Chip Arqia M2M
-- quando ela já existe; senão cria. As linhas antigas saem no passo 4, junto com os dois produtos.
create temporary table arqia_sol as
select si.solicitacao_id, si.reservar_para_unidade_id, si.reservado_unidade_id, sum(si.quantidade) as qtd
  from solicitacao_item si join produto p on p.id = si.produto_id
 where p.nome in ('Chip Arqia Claro M2M', 'Chip Arqia Vivo M2M')
 group by 1, 2, 3;
update solicitacao_item si set quantidade = si.quantidade + a.qtd
  from arqia_sol a
 where si.produto_id = (select id from produto where nome = 'Chip Arqia M2M')
   and si.solicitacao_id = a.solicitacao_id
   and coalesce(si.reservar_para_unidade_id, 0) = coalesce(a.reservar_para_unidade_id, 0)
   and coalesce(si.reservado_unidade_id, 0) = coalesce(a.reservado_unidade_id, 0);
insert into solicitacao_item (solicitacao_id, produto_id, quantidade, reservar_para_unidade_id, reservado_unidade_id)
select a.solicitacao_id, (select id from produto where nome = 'Chip Arqia M2M'), a.qtd,
       a.reservar_para_unidade_id, a.reservado_unidade_id
  from arqia_sol a
 where not exists (select 1 from solicitacao_item si
                    where si.produto_id = (select id from produto where nome = 'Chip Arqia M2M')
                      and si.solicitacao_id = a.solicitacao_id
                      and coalesce(si.reservar_para_unidade_id, 0) = coalesce(a.reservar_para_unidade_id, 0)
                      and coalesce(si.reservado_unidade_id, 0) = coalesce(a.reservado_unidade_id, 0));
drop table arqia_sol;

-- ---------------------------------------------------------------- 2. Renomear
update produto p set nome = v.novo
  from (values
    ('ECO 5', 'Módulo ECO 5'),
    ('ECO-LIGHT +S', 'Módulo ECO-LIGHT +S'),
    ('FMB920', 'Módulo FMB920'),
    ('FMC 130', 'Módulo FMC 130'),
    ('FMC 150', 'Módulo FMC 150'),
    ('FMC 650', 'Módulo FMC 650'),
    ('Galileo 7x / 10HUB', 'Módulo Galileo 7x / 10HUB'),
    ('GF Pro4', 'Módulo GF Pro4'),
    ('HCV5', 'Módulo HCV5'),
    ('PRO5 Lite', 'Módulo PRO5 Lite'),
    ('TRACE 5', 'Módulo TRACE 5'),
    ('SUNTECH Plug Play', 'Módulo SUNTECH PLUG PLAY'),
    ('Camera Contexto (3Fios)', 'Camera contexto DVR'),
    ('Camera Contexto (3Fios) DashCAM', 'Camera Contexto DashCAM'),
    ('Camera Fadiga (T)', 'Camera Fadiga DVR'),
    ('Camera Fadiga (T) DashCAM', 'Camera Fadiga DashCAM'),
    ('Camera frontal (vermelha)', 'Camera frontal (Adas) DVR'),
    ('Monitor de alarme', 'Monitor de alarme (SmartWach)'),
    ('Cabo rede 3 metros', 'Cabo rede'),
    ('Chicote Galileo', 'Chicote Galileo 7x / 10HUB'),
    ('Extensão cameras Intelbras', 'Extensão cameras'),
    ('Extensão cameras Intelbras DashCAM', 'Extensão cameras DashCAM'),
    ('Tablet Multilaser 7''''', 'Tablet Multilaser'),
    ('Suporte Case Tablet Multilaser 7"', 'Case Tablet Multilaser'),
    ('Suporte Case Tablet Samsung 8"', 'Case Tablet Samsung'),
    ('Suporte Tablet Multilaser 7"', 'Suporte Tablet Multilaser'),
    ('Suporte Tablet Samsung 8"', 'Suporte Tablet Samsung'),
    ('Leitor RFID 125 SGBRAS', 'Leitor RFID 125'),
    ('Leitor RFID 13,56 SGBRAS', 'Leitor RFID 13,56')
  ) as v(antigo, novo)
 where p.nome = v.antigo
   and not exists (select 1 from produto x where x.nome = v.novo);

-- ---------------------------------------------------------------- 2b. MDVR e monitores (lista de 2026-11-23)
-- Renomeia (mesmo id, o histórico continua ligado). Os dois MDVRs Intelbras continuam separados.
update produto p set nome = v.novo
  from (values
    ('DVR DashCAM', 'DashCAM'),
    ('DVR Intelbras 3404', 'MDVR Intelbras 3404'),
    ('DVR Intelbras 5404', 'MDVR Intelbras 5404')
  ) as v(antigo, novo)
 where p.nome = v.antigo
   and not exists (select 1 from produto x where x.nome = v.novo);

-- ---------------------------------------------------------------- 3. Itens novos
insert into produto (nome, categoria_id, fornecedor_id, prazo_medio_dias)
values
  ('Camera frontal (Adas) DashCAM', (select id from categoria where nome = 'Câmeras'),
   (select id from fornecedor where nome = 'Intelbrás'), 30),
  ('Chicote SUNTECH Plug Play', (select id from categoria where nome = 'Cabos, chicotes e conexões'),
   (select id from fornecedor where nome = 'Suntech'), 15)
on conflict (nome) do nothing;

-- O módulo Suntech sai com o chicote dele (sugestão editável, "Com chicote").
insert into item_associado (produto_id, associado_id, quantidade)
select p.id, a.id, 1 from produto p join produto a on a.nome = 'Chicote SUNTECH Plug Play'
 where p.nome = 'Módulo SUNTECH PLUG PLAY'
on conflict do nothing;

-- ---------------------------------------------------------------- 4. Apagar o que não está na lista
drop table if exists catalogo_novo, produto_apagar;
create temporary table catalogo_novo (nome text primary key);
insert into catalogo_novo (nome) values
  ('Baterias Plug&Play M11'), ('Buzzer'), ('Cabo rede'), ('Camera Contexto DashCAM'), ('Camera contexto DVR'),
  ('Camera Fadiga DVR'), ('Camera Fadiga DashCAM'), ('Camera frontal (Adas) DVR'), ('Camera frontal (Adas) DashCAM'),
  ('Camera IP'), ('Carregador DC/DC 12V Tablet Roboflex'), ('Carregador Plug Play'), ('Cartão Memória 128GB'),
  ('Cartão Memória 128GB MICRO SD'), ('Cartão Memória 256GB'), ('Cartão Memória 256GB MICRO SD'), ('Cartão RFID 125'),
  ('Cartão RFID 13,56'), ('Chicote ECO 5'), ('Chicote ECO-LIGHT +S'), ('Chicote FMB920'), ('Chicote FMC130'),
  ('Chicote FMC150'), ('Chicote FMC650'), ('Chicote Galileo 7x / 10HUB'), ('Chicote Pro4'), ('Chicote Pro5'),
  ('Chicote SUNTECH Plug Play'), ('Chicote Trace5'), ('Chip Arqia M2M'), ('Chip Arqia Voz e Dados'), ('Chip Claro M2M'),
  ('Chip Claro Voz e Dados'), ('Chip Vivo M2M'), ('Chip Vivo Voz e Dados'), ('Conversor locomotiva 1 Amper'),
  ('Conversor locomotiva 15 Amper'), ('Conversor locomotiva 3 Amper'), ('DashCAM'), ('MDVR Intelbras 3404'),
  ('MDVR Intelbras 5404'), ('Extensão cameras'), ('Extensão cameras DashCAM'), ('Galielo Rotograma falado'),
  ('KIT CTA Comboio'), ('KIT CTA Posto fixo'), ('Leitor EasyCAN'), ('Leitor RFID 125'), ('Leitor RFID 13,56'),
  ('Leitor RFID 13,56 / 125'), ('Módulo ECO 5'), ('Módulo ECO-LIGHT +S'), ('Módulo FMB920'), ('Módulo FMC 130'),
  ('Módulo FMC 150'), ('Módulo FMC 650'), ('Módulo Galileo 7x / 10HUB'), ('Módulo GF Pro4'), ('Módulo HCV5'),
  ('Módulo PRO5 Lite'), ('Módulo SUNTECH PLUG PLAY'), ('Módulo TRACE 5'), ('Monitor de alarme (SmartWach)'),
  ('Relé Bloqueio 12 Volts'), ('Relé Bloqueio 24 Volts'), ('Relé Finder'), ('Sensor Betoneira'),
  ('Sensor de temperatura'), ('Smartlink Carretinha'), ('Case Tablet Multilaser'), ('Case Tablet Samsung'),
  ('Suporte Tablet Multilaser'), ('Suporte Tablet Samsung'), ('Suporte Ventosa'), ('Switch cabo rede Intelbras'),
  ('Tablet Multilaser'), ('Tablet Samsung');

create temporary table produto_apagar as
select id, nome from produto where nome not in (select nome from catalogo_novo);

do $$ declare r record; begin
  for r in select nome from produto_apagar order by nome loop raise notice 'Apagando: %', r.nome; end loop;
end $$;

delete from item_associado where produto_id in (select id from produto_apagar) or associado_id in (select id from produto_apagar);
delete from solicitacao_item where produto_id in (select id from produto_apagar);
delete from pedido_compra where produto_id in (select id from produto_apagar);
delete from movimentacao_item where produto_id in (select id from produto_apagar);
delete from produto where id in (select id from produto_apagar);

-- Conferência: tem que haver exatamente os 77 itens da lista.
do $$ declare v_faltando text; v_total int; begin
  select string_agg(c.nome, ', ') into v_faltando from catalogo_novo c where not exists (select 1 from produto p where p.nome = c.nome);
  if v_faltando is not null then raise exception 'Itens da lista que não existem no banco: %', v_faltando; end if;
  select count(*) into v_total from produto;
  if v_total <> 77 then raise exception 'Esperava 77 itens, o banco tem %', v_total; end if;
end $$;

drop table catalogo_novo, produto_apagar;


-- ================================================================ 0014_permissoes_funcoes
-- No Supabase toda função nova do schema public já nasce executável por anon e authenticated.
-- Fecha as funções internas (ex.: fn_gravar_itens) e libera só as que o app e a RLS usam
-- (mesmo conteúdo de atualizar_permissoes_funcoes.sql).

revoke execute on all functions in schema public from public, anon, authenticated;

-- Lista final das funções liberadas para usuário logado. Funções que ainda não existem (atualizações
-- seguintes não rodadas) são puladas. criar_transferencia só fica liberada enquanto o fluxo de pedidos
-- (atualizar_fluxo_pedidos.sql) não foi instalado; depois dele ela é interna.
do $$
declare
  f text;
  lista text[] := array[
    -- usadas pelas regras de segurança (RLS), pelas views e pelas telas
    'public.fn_perfil()', 'public.fn_pode_ver_local(integer)', 'public.fn_pode_operar_local(integer)',
    'public.fn_rotulo_chip(text)', 'public.fn_hoje()', 'public.fn_local_responsavel(public.solicitacao)',
    'public.fn_pode_cancelar(public.solicitacao)', 'public.definir_visualizacao(jsonb)',
    -- chamadas pelo app
    'public.registrar_movimentacao(jsonb)', 'public.confirmar_recebimento(bigint)',
    'public.cancelar_transferencia(bigint,text)', 'public.estornar_movimentacao(bigint,text)',
    'public.criar_pedido_transferencia(jsonb)', 'public.criar_solicitacao(jsonb)', 'public.aceitar_solicitacao(bigint)',
    'public.atender_solicitacao(bigint,jsonb)', 'public.cancelar_solicitacao(bigint)', 'public.trocar_chip(jsonb)'];
begin
  if to_regprocedure('public.criar_pedido_transferencia(jsonb)') is null then
    lista := lista || 'public.criar_transferencia(jsonb)'::text;
  end if;
  foreach f in array lista loop
    if to_regprocedure(f) is not null then
      execute 'grant execute on function ' || to_regprocedure(f)::regprocedure::text || ' to authenticated';
    end if;
  end loop;
end $$;

-- Conferência: as funções internas não podem ficar liberadas para usuário logado nem anônimo.
do $$ declare v text; begin
  select string_agg(p.proname, ', ') into v
    from pg_proc p
   where p.pronamespace = 'public'::regnamespace
     and (p.proname in ('fn_gravar_itens', 'fn_verificar_saldo', 'fn_travar_locais', 'fn_auditar', 'fn_novo_usuario',
                        'fn_data_movimento', 'fn_verificar_dedicado_inteiro', 'fn_itens_dedicado', 'fn_nome_unidade',
                        'fn_gravar_itens_pedido', 'fn_perfil_real', 'fn_simulacao', 'fn_tecnico_atual', 'fn_local_do_usuario')
          or (p.proname = 'criar_transferencia' and to_regprocedure('public.criar_pedido_transferencia(jsonb)') is not null))
     and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute'));
  if v is not null then raise exception 'Funções internas ainda liberadas: %', v; end if;
end $$;


-- ================================================================ 0015_regras_dedicado_datas
-- Datas não podem ser futuras (hoje em São Paulo), sedex vira correios, dedicado só nasce por devolução,
-- ajuste ou transferência, e dedicado sai inteiro (mesmo conteúdo de atualizar_regras_dedicado_datas.sql).

-- ---------------------------------------------------------------- 1. Hoje em São Paulo e data da movimentação
create or replace function public.fn_hoje() returns date
language sql stable set search_path = public as $$
  select (now() at time zone 'America/Sao_Paulo')::date
$$;

-- Data informada (ou hoje em São Paulo, se vier vazia); data no futuro é recusada.
create or replace function public.fn_data_movimento(p_data text) returns date
language plpgsql stable set search_path = public as $$
declare v date := coalesce(nullif(p_data, '')::date, fn_hoje());
begin
  if v > fn_hoje() then
    raise exception 'A data não pode ser no futuro (hoje é %)', to_char(fn_hoje(), 'DD/MM/YYYY');
  end if;
  return v;
end $$;

-- ---------------------------------------------------------------- 2. Meio de envio: sedex vira correios
update movimentacao set modo_envio = 'correios' where modo_envio = 'sedex';
alter table movimentacao drop constraint if exists movimentacao_sem_sedex;
alter table movimentacao add constraint movimentacao_sem_sedex check (modo_envio is distinct from 'sedex');

-- ---------------------------------------------------------------- 3. Dedicado vai inteiro
-- Para cada unidade cujo dedicado esta movimentação tirou de um local, confere que não sobrou nada
-- dela naquele local (somando todos os itens e chips). Chamada depois de fn_verificar_saldo.
create or replace function public.fn_verificar_dedicado_inteiro(p_mov bigint) returns void
language plpgsql security definer set search_path = public as $$
declare r record; v_resta integer;
begin
  for r in
    select distinct x.local_id, x.unidade_id from (
      select m.local_origem_id as local_id, i.reservado_unidade_id as unidade_id
        from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
       where i.movimentacao_id = p_mov and m.local_origem_id is not null and i.reservado_unidade_id is not null
         and m.tipo in ('SAIDA_CLIENTE','CONSUMO_INTERNO','DESCARTE','TRANSFERENCIA')
      union
      select m.local_destino_id, coalesce(i.reservar_para_unidade_id, i.reservado_unidade_id)
        from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
       where i.movimentacao_id = p_mov and m.local_destino_id is not null and i.quantidade < 0
         and coalesce(i.reservar_para_unidade_id, i.reservado_unidade_id) is not null
         and m.tipo in ('AJUSTE','TROCA_CHIP')
    ) x
  loop
    select coalesce(sum(e.delta), 0) into v_resta
      from efeito_estoque e where e.local_id = r.local_id and e.reservado_unidade_id = r.unidade_id;
    if v_resta <> 0 then
      raise exception 'O estoque dedicado de % em % precisa ir inteiro: faltam % itens',
        (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = r.unidade_id),
        (select nome from local where id = r.local_id), v_resta
        using errcode = 'P0001';
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------- 4. registrar_movimentacao
-- p: {tipo, data, local_id, unidade_id, fornecedor_id, numero_nf, finalidade, chamado_url, observacao,
--     modo_envio, codigo_rastreio, tecnico_id,
--     itens:[{produto_id, condicao, quantidade, reservado_unidade_id, reservar_para_unidade_id}]}
-- Na saída para cliente o modo de envio é obrigatório; se for "tecnico", informe qual técnico leva.
-- Quando o próprio técnico dá a baixa, o modo é "tecnico" e o técnico é ele mesmo.
create or replace function public.registrar_movimentacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo tipo_movimento := (p->>'tipo')::tipo_movimento;
  v_local integer := (p->>'local_id')::int;
  v_perfil perfil_acesso := fn_perfil();
  v_id bigint;
  v_entrada boolean := v_tipo in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE');
  v_modo modo_envio := nullif(p->>'modo_envio','')::modo_envio;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
  v_data date;
begin
  if v_perfil is null then raise exception 'Usuário sem acesso' using errcode = '42501'; end if;
  if v_tipo = 'TRANSFERENCIA' then raise exception 'Use criar_transferencia' ; end if;
  if v_local is null then raise exception 'Informe o local'; end if;
  if not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if v_perfil = 'tecnico' and v_tipo <> 'SAIDA_CLIENTE' then
    raise exception 'Técnico só pode registrar saída para cliente' using errcode = '42501';
  end if;
  if v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') and nullif(p->>'unidade_id','') is null then
    raise exception 'Informe o cliente/unidade';
  end if;
  if v_tipo = 'AJUSTE' and nullif(p->>'observacao','') is null then
    raise exception 'Ajuste exige justificativa';
  end if;
  v_data := fn_data_movimento(p->>'data');

  if v_tipo = 'SAIDA_CLIENTE' then
    if v_perfil = 'tecnico' then
      v_modo := 'tecnico';
      select t.id into v_tec from tecnico t where t.usuario_id = auth.uid();
    end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    if v_modo = 'tecnico' and v_tec is null then raise exception 'Informe o técnico que leva o material'; end if;
    if v_modo <> 'tecnico' then v_tec := null; end if;
  else
    v_modo := null; v_tec := null;
  end if;

  perform fn_travar_locais(array[v_local]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, unidade_id, fornecedor_id,
                            numero_nf, finalidade, chamado_url, observacao, modo_envio, codigo_rastreio, tecnico_id,
                            criado_por)
  values (v_tipo, 'registrado', v_data,
          case when v_entrada then null else v_local end,
          case when v_entrada then v_local else null end,
          nullif(p->>'unidade_id','')::int, nullif(p->>'fornecedor_id','')::int,
          nullif(p->>'numero_nf',''), nullif(p->>'finalidade','')::finalidade,
          nullif(p->>'chamado_url',''), nullif(p->>'observacao',''), v_modo,
          case when v_tipo = 'SAIDA_CLIENTE' then nullif(p->>'codigo_rastreio','') end, v_tec,
          auth.uid())
  returning id into v_id;

  if v_tipo = 'AJUSTE' then
    update movimentacao set local_destino_id = v_local, local_origem_id = null where id = v_id;
  end if;

  perform fn_gravar_itens(v_id, p->'itens');

  -- Dedicado nasce por devolução de cliente, ajuste ou recebimento de transferência ("Dedicado para").
  if v_tipo not in ('DEVOLUCAO_CLIENTE','AJUSTE')
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por devolução de cliente, ajuste de inventário ou transferência';
  end if;
  -- Na compra, item que já sai de um dedicado também não faz sentido (criaria dedicado na entrada).
  if v_tipo = 'ENTRADA_COMPRA'
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservado_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por devolução de cliente, ajuste de inventário ou transferência';
  end if;

  if v_tipo <> 'AJUSTE' and exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  if v_tipo = 'SAIDA_CLIENTE' and exists (
       select 1 from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
        where i.movimentacao_id = v_id and i.reservado_unidade_id is not null
          and i.reservado_unidade_id is distinct from m.unidade_id) then
    raise exception 'Item reservado só pode sair para a unidade reservada';
  end if;

  perform fn_verificar_saldo(array[v_local]);
  perform fn_verificar_dedicado_inteiro(v_id);
  return v_id;
end $$;

-- ---------------------------------------------------------------- 5. criar_transferencia (só data, meio de envio e dedicado inteiro)
-- p: {origem_id, destino_id, data, modo_envio, codigo_rastreio, prazo_chegada, observacao,
--     itens:[{produto_id, condicao, quantidade, reservado_unidade_id, reservar_para_unidade_id}]}
create or replace function public.criar_transferencia(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_origem  integer := (p->>'origem_id')::int;
  v_destino integer := (p->>'destino_id')::int;
  v_modo modo_envio := nullif(p->>'modo_envio','')::modo_envio;
  v_data date;
  v_id bigint;
begin
  if fn_perfil() is null or fn_perfil() = 'consulta' then
    raise exception 'Sem permissão' using errcode = '42501';
  end if;
  if v_origem is null or v_destino is null or v_origem = v_destino then
    raise exception 'Informe origem e destino diferentes';
  end if;
  -- Só o dono do local de origem inicia o envio.
  if not fn_pode_operar_local(v_origem) then
    raise exception 'Sem permissão para enviar deste local' using errcode = '42501';
  end if;
  if fn_perfil() = 'tecnico' then
    raise exception 'Técnico não cria transferência; use solicitação' using errcode = '42501';
  end if;
  if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
  v_data := fn_data_movimento(p->>'data');

  perform fn_travar_locais(array[v_origem, v_destino]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, modo_envio, codigo_rastreio,
                            prazo_chegada, observacao, criado_por)
  values ('TRANSFERENCIA', 'em_transito', v_data, v_origem, v_destino,
          v_modo, nullif(p->>'codigo_rastreio',''),
          nullif(p->>'prazo_chegada','')::date, nullif(p->>'observacao',''), auth.uid())
  returning id into v_id;

  perform fn_gravar_itens(v_id, p->'itens');
  if exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  perform fn_verificar_saldo(array[v_origem]);
  perform fn_verificar_dedicado_inteiro(v_id);
  return v_id;
end $$;

-- ---------------------------------------------------------------- 6. trocar_chip (só a data)
-- Trocar chip: converte módulos de "de" para "para" (sem chip, Claro, Vivo, Arqia), sempre no estoque livre.
-- Instalar chip avulso baixa o chip avulso; o chip retirado volta ao estoque avulso ou é descartado.
-- p: {local_id, produto_id, quantidade, de, para, chip_retirado ('estoque'|'descartar'), observacao, data}
create or replace function public.trocar_chip(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_local integer := (p->>'local_id')::int; v_prod integer := (p->>'produto_id')::int;
  v_qtd integer := (p->>'quantidade')::int;
  v_de text := coalesce(nullif(p->>'de',''), 'novo'); v_para text := coalesce(nullif(p->>'para',''), 'novo');
  v_dest text := coalesce(nullif(p->>'chip_retirado',''), 'estoque');
  v_id bigint; v_chip_de integer; v_chip_para integer; v_obs text := nullif(p->>'observacao','');
  v_data date;
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam chip' using errcode = '42501';
  end if;
  if v_local is null or not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if not exists (select 1 from produto where id = v_prod and usa_chip) then raise exception 'Este item não usa chip'; end if;
  if v_qtd is null or v_qtd <= 0 then raise exception 'Quantidade deve ser maior que zero'; end if;
  if v_de not in ('novo','claro','vivo','arqia') or v_para not in ('novo','claro','vivo','arqia') then
    raise exception 'Chip inválido';
  end if;
  -- Mesmo chip de antes só faz sentido para substituir um chip ruim: o antigo é descartado e sai outro avulso.
  if v_de = v_para and (v_de = 'novo' or v_dest <> 'descartar') then
    raise exception 'Para trocar por outro chip da mesma operadora, escolha descartar o chip retirado';
  end if;
  if v_dest not in ('estoque','descartar') then raise exception 'chip_retirado deve ser estoque ou descartar'; end if;
  if v_dest = 'descartar' and v_de <> 'novo' and v_obs is null then
    raise exception 'Descartar chip exige o motivo (ex.: módulo não comunicou)';
  end if;
  v_data := fn_data_movimento(p->>'data');
  if v_de <> 'novo' then select id into v_chip_de from produto where chip_tipo = v_de and ativo order by id limit 1;
    if v_chip_de is null then raise exception 'Não há item de chip avulso cadastrado para %', fn_rotulo_chip(v_de); end if; end if;
  if v_para <> 'novo' then select id into v_chip_para from produto where chip_tipo = v_para and ativo order by id limit 1;
    if v_chip_para is null then raise exception 'Não há item de chip avulso cadastrado para %', fn_rotulo_chip(v_para); end if; end if;

  perform fn_travar_locais(array[v_local]);
  insert into movimentacao (tipo, status, data, local_destino_id, observacao, criado_por)
  values ('TROCA_CHIP', 'registrado', v_data, v_local,
          concat_ws(E'\n', case when v_de = v_para then 'Chip ' || fn_rotulo_chip(v_de) || ' substituído por outro' else fn_rotulo_chip(v_de) || ' → ' || fn_rotulo_chip(v_para) end ||
                    case when v_de <> 'novo' and v_dest = 'descartar' then ' (chip retirado descartado)' else '' end, v_obs), auth.uid())
  returning id into v_id;
  if v_de <> v_para then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values
      (v_id, v_prod, v_de::condicao_item, -v_qtd), (v_id, v_prod, v_para::condicao_item, v_qtd);
  end if;
  if v_chip_de is not null and v_dest = 'estoque' then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values (v_id, v_chip_de, 'novo', v_qtd);
  end if;
  if v_chip_para is not null then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values (v_id, v_chip_para, 'novo', -v_qtd);
  end if;
  perform fn_verificar_saldo(array[v_local]);
  perform fn_verificar_dedicado_inteiro(v_id);
  return v_id;
end $$;

-- ---------------------------------------------------------------- 7. Permissões das funções novas
-- (no Supabase função nova já nasce liberada para anon e authenticated)
revoke execute on function public.fn_data_movimento(text), public.fn_verificar_dedicado_inteiro(bigint)
  from public, anon, authenticated;
revoke execute on function public.fn_hoje() from public, anon;
grant execute on function public.fn_hoje() to authenticated;
revoke execute on function public.registrar_movimentacao(jsonb), public.criar_transferencia(jsonb), public.trocar_chip(jsonb)
  from public, anon;
grant execute on function public.registrar_movimentacao(jsonb), public.criar_transferencia(jsonb), public.trocar_chip(jsonb)
  to authenticated;



-- ================================================================ 0016_fluxo_pedidos
-- Transferência vira pedido (origem aceita e envia), solicitação só do agendamento para cliente
-- (mesmo conteúdo de atualizar_fluxo_pedidos.sql).

-- ---------------------------------------------------------------- 1. Tabelas
alter table solicitacao add column if not exists tipo text not null default 'legado';
alter table solicitacao drop constraint if exists solicitacao_tipo_valido;
alter table solicitacao add constraint solicitacao_tipo_valido
  check (tipo in ('transferencia', 'enviar_cliente', 'enviar_dedicado', 'retirar_dedicado', 'legado'));

-- Cada linha do pedido ganha um id (para escolher o chip no envio) e o chip pedido (nulo = escolher no envio).
alter table solicitacao_item add column if not exists id bigint generated by default as identity;
create unique index if not exists solicitacao_item_id_unico on solicitacao_item (id);
alter table solicitacao_item add column if not exists condicao condicao_item;
drop index if exists solicitacao_item_unico;
create unique index solicitacao_item_unico
  on solicitacao_item (solicitacao_id, produto_id, condicao,
                       coalesce(reservar_para_unidade_id, 0), coalesce(reservado_unidade_id, 0)) nulls not distinct;

-- Dedicados que um pedido de transferência leva inteiros (todo o saldo da unidade no estoque de origem).
create table if not exists solicitacao_dedicado (
  solicitacao_id bigint  not null references solicitacao(id),
  unidade_id     integer not null references unidade_cliente(id),
  primary key (solicitacao_id, unidade_id)
);
alter table solicitacao_dedicado enable row level security;
drop policy if exists sol_ded_ler on solicitacao_dedicado;
create policy sol_ded_ler on solicitacao_dedicado for select using (
  exists (select 1 from solicitacao s where s.id = solicitacao_id));
revoke all on solicitacao_dedicado from public, anon, authenticated;
grant select on solicitacao_dedicado to authenticated;

-- O técnico vê também os pedidos de transferência para o carro dele (ele confirma o recebimento).
drop policy if exists sol_ler on solicitacao;
create policy sol_ler on solicitacao for select using (
  tecnico_id = auth.uid()
  or fn_perfil()::text in ('admin','operador','consulta','agendamento')
  or (fn_perfil()::text = 'tecnico' and destino_id is not null and fn_pode_ver_local(destino_id)));

-- ---------------------------------------------------------------- 2. Funções internas
-- Todo o saldo dedicado de uma unidade num local, como itens de movimentação (todos os itens e chips).
create or replace function public.fn_itens_dedicado(p_local integer, p_unidade integer) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'condicao', condicao, 'quantidade', q,
                                               'reservado_unidade_id', p_unidade) order by produto_id, condicao), '[]'::jsonb)
    from (select e.produto_id, e.condicao, sum(e.delta) as q
            from efeito_estoque e
           where e.local_id = p_local and e.reservado_unidade_id = p_unidade
           group by 1, 2 having sum(e.delta) > 0) x
$$;

create or replace function public.fn_nome_unidade(p_unidade integer) returns text
language sql stable security definer set search_path = public as $$
  select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = p_unidade
$$;

-- Grava as linhas de um pedido. p_itens: [{produto_id, quantidade, condicao?, reservar_para_unidade_id?}]
create or replace function public.fn_gravar_itens_pedido(p_sol bigint, p_itens jsonb, p_dedicado_para boolean) returns void
language plpgsql security definer set search_path = public as $$
declare it jsonb; v_pid integer; v_chip text; v_qtd integer;
begin
  for it in select * from jsonb_array_elements(coalesce(p_itens, '[]'::jsonb)) loop
    v_pid := nullif(it->>'produto_id','')::int;
    v_qtd := nullif(it->>'quantidade','')::int;
    if v_pid is null or not exists (select 1 from produto where id = v_pid) then raise exception 'Item inválido'; end if;
    if v_qtd is null or v_qtd <= 0 then raise exception 'Quantidade deve ser maior que zero'; end if;
    if nullif(it->>'reservado_unidade_id','') is not null then
      raise exception 'Para levar estoque dedicado, escolha a unidade em dedicados (vai o dedicado inteiro)';
    end if;
    if nullif(it->>'reservar_para_unidade_id','') is not null and not p_dedicado_para then
      raise exception 'Este pedido não aceita "Dedicado para"';
    end if;
    v_chip := case when exists (select 1 from produto where id = v_pid and usa_chip) then nullif(it->>'condicao','')
                   else 'novo' end;
    if v_chip is not null and v_chip not in ('novo','claro','vivo','arqia') then raise exception 'Chip inválido: %', v_chip; end if;
    insert into solicitacao_item (solicitacao_id, produto_id, quantidade, condicao, reservar_para_unidade_id)
    values (p_sol, v_pid, v_qtd, v_chip::condicao_item, nullif(it->>'reservar_para_unidade_id','')::int);
  end loop;
end $$;

-- Local que dá andamento ao pedido: a origem; no retirar_dedicado, o destino.
create or replace function public.fn_local_responsavel(s solicitacao) returns integer
language sql stable set search_path = public as $$
  select case when s.tipo = 'retirar_dedicado' then s.destino_id else s.origem_id end
$$;

-- ---------------------------------------------------------------- 3. Criar pedido de transferência
-- p: {origem_id, destino_id, chamado_url, observacao,
--     itens:[{produto_id, quantidade, condicao?, reservar_para_unidade_id?}], dedicados:[unidade_id,...]}
create or replace function public.criar_pedido_transferencia(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_orig integer := nullif(p->>'origem_id','')::int; v_dest integer := nullif(p->>'destino_id','')::int;
  v_id bigint; v_un integer;
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador criam pedido de transferência' using errcode = '42501';
  end if;
  if v_orig is null or v_dest is null then raise exception 'Informe de onde sai e para onde vai'; end if;
  if v_orig = v_dest then raise exception 'Origem e destino devem ser diferentes'; end if;
  if not exists (select 1 from local where id = v_orig and tipo = 'estoque') then raise exception 'A origem deve ser um estoque'; end if;
  if not exists (select 1 from local where id = v_dest) then raise exception 'Destino inválido'; end if;
  if coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0) = 0
     and coalesce(jsonb_array_length(nullif(p->'dedicados','null'::jsonb)), 0) = 0 then
    raise exception 'Informe ao menos um item ou um dedicado';
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, destino_id, chamado_url, observacao)
  values ('transferencia', auth.uid(), v_orig, v_dest, nullif(p->>'chamado_url',''), nullif(p->>'observacao',''))
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', true);
  for v_un in select distinct (x #>> '{}')::int from jsonb_array_elements(coalesce(nullif(p->'dedicados','null'::jsonb), '[]'::jsonb)) x loop
    if fn_itens_dedicado(v_orig, v_un) = '[]'::jsonb then
      raise exception 'Não há estoque dedicado de % em %', coalesce(fn_nome_unidade(v_un), 'unidade ' || v_un),
        (select nome from local where id = v_orig);
    end if;
    insert into solicitacao_dedicado (solicitacao_id, unidade_id) values (v_id, v_un);
  end loop;
  return v_id;
end $$;

-- ---------------------------------------------------------------- 4. Criar solicitação (só agendamento)
-- enviar_cliente:   {tipo, origem_id, unidade_id, chamado_url, observacao, itens:[{produto_id, quantidade, condicao?}]}
-- enviar_dedicado:  {tipo, origem_id, unidade_id, chamado_url, observacao}
-- retirar_dedicado: {tipo, destino_id, unidade_id, chamado_url, observacao, itens:[{produto_id, quantidade, condicao?}]}
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer; v_dest integer; v_id bigint;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
begin
  if fn_perfil() is null or fn_perfil()::text <> 'agendamento' then
    raise exception 'Só o agendamento cria solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  if v_tipo is null or v_tipo not in ('enviar_cliente','enviar_dedicado','retirar_dedicado') then
    raise exception 'Tipo de solicitação inválido: use enviar_cliente, enviar_dedicado ou retirar_dedicado';
  end if;
  if v_un is null or not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;

  if v_tipo in ('enviar_cliente','enviar_dedicado') then
    v_orig := nullif(p->>'origem_id','')::int;
    if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
      raise exception 'Informe o estoque de onde sai';
    end if;
  else
    v_dest := nullif(p->>'destino_id','')::int;
    if v_dest is null or not exists (select 1 from local where id = v_dest and tipo = 'estoque') then
      raise exception 'Informe o estoque para onde vai';
    end if;
  end if;
  if v_tipo = 'enviar_dedicado' then
    if v_n > 0 then raise exception 'Enviar dedicado leva o dedicado inteiro: não informe itens'; end if;
    if fn_itens_dedicado(v_orig, v_un) = '[]'::jsonb then
      raise exception 'Não há estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = v_orig);
    end if;
  elsif v_n = 0 then
    raise exception 'Informe ao menos um item';
  end if;
  -- Enviar e retirar dedicado exigem o link do chamado (Jira); nos outros tipos ele é opcional.
  if v_tipo in ('enviar_dedicado','retirar_dedicado') then
    if v_chamado is null then
      raise exception 'Informe o link do chamado: é obrigatório para enviar e retirar dedicado';
    end if;
    if v_chamado !~* '^https?://' then
      raise exception 'O link do chamado deve começar com http:// ou https://';
    end if;
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, destino_id, unidade_id, chamado_url, observacao)
  values (v_tipo, auth.uid(), v_orig, v_dest, v_un, v_chamado, nullif(p->>'observacao',''))
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);
  return v_id;
end $$;

-- ---------------------------------------------------------------- 5. Aceitar
create or replace function public.aceitar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer;
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador aceitam solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aberta' then raise exception 'Só dá para aceitar solicitação aberta'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day' where id = p_id;
end $$;

-- ---------------------------------------------------------------- 6. Atender (enviar, entregar ou registrar a chegada)
-- transferencia:    {data, modo_envio, codigo_rastreio, prazo_chegada, observacao, chips}  -> TRANSFERENCIA em trânsito
-- enviar_cliente /
-- enviar_dedicado:  {data, modo_envio, tecnico_id, codigo_rastreio, observacao, chips}     -> SAIDA_CLIENTE
-- retirar_dedicado: {data, observacao, chips}                                              -> DEVOLUCAO_CLIENTE dedicada
-- legado:           como antes (transferência origem -> destino com os itens do pedido)
-- chips: {"<solicitacao_item.id>": "novo"|"claro"|"vivo"|"arqia"}; sem escolha vale o chip do item (nulo = sem chip).
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  if s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  if s.tipo = 'legado' then
    -- Pedido antigo: transferência com os itens do pedido. Chip: pelo id da linha ou pela chave antiga
    -- "<produto_id>|<unidade dedicada ou vazio>".
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id;
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id;

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo in ('enviar_cliente','enviar_dedicado') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'modo_envio', p->>'modo_envio', 'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
    end if;
  end if;

  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- 6b. Cancelar
-- Aberta ou em produção: o administrador ou o operador do local responsável (a origem; no retirar_dedicado,
-- o destino), a mesma regra de aceitar e atender. O agendamento cancela a própria solicitação enquanto aberta.
-- Depois de enviado/atendido não cancela (a transferência em trânsito usa cancelar_transferencia).
create or replace function public.fn_pode_cancelar(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.status::text in ('aberta','em_producao')
    and ((fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s)))
         or (s.status::text = 'aberta' and fn_perfil()::text = 'agendamento' and s.tecnico_id = auth.uid())), false)
$$;

create or replace function public.cancelar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer;
begin
  select * into s from solicitacao where id = p_id for update;
  if not found or s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação não está em andamento'; end if;
  if not fn_pode_cancelar(s) then
    if s.status::text = 'em_producao' and fn_perfil()::text not in ('admin','operador') then
      raise exception 'Depois de aceita, só administrador e operador cancelam' using errcode = '42501';
    end if;
    v_resp := fn_local_responsavel(s);
    raise exception 'Só o administrador ou quem opera o estoque de % (%) cancela esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  update solicitacao set status = 'cancelada' where id = p_id;
end $$;

-- ---------------------------------------------------------------- 7. View para a tela: situação e o que o usuário pode fazer
create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text in ('aberta','em_producao','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

-- ---------------------------------------------------------------- 8. Permissões
-- Não existe mais envio direto: criar_transferencia só roda por dentro de atender_solicitacao.
revoke execute on function public.criar_transferencia(jsonb) from public, anon, authenticated;
revoke execute on function public.fn_itens_dedicado(integer, integer), public.fn_nome_unidade(integer),
  public.fn_gravar_itens_pedido(bigint, jsonb, boolean)
  from public, anon, authenticated;
revoke execute on function public.fn_local_responsavel(solicitacao) from public, anon;
grant execute on function public.fn_local_responsavel(solicitacao) to authenticated;   -- usada pela view
revoke execute on function public.fn_pode_cancelar(solicitacao), public.cancelar_solicitacao(bigint) from public, anon;
grant execute on function public.fn_pode_cancelar(solicitacao), public.cancelar_solicitacao(bigint) to authenticated;
revoke execute on function public.criar_pedido_transferencia(jsonb), public.criar_solicitacao(jsonb),
  public.aceitar_solicitacao(bigint), public.atender_solicitacao(bigint, jsonb) from public, anon;
grant execute on function public.criar_pedido_transferencia(jsonb), public.criar_solicitacao(jsonb),
  public.aceitar_solicitacao(bigint), public.atender_solicitacao(bigint, jsonb) to authenticated;


-- ================================================================ 0017_ver_como
-- "Ver como" do administrador: perfil e local simulados valem de verdade (mesmo conteúdo de atualizar_ver_como.sql).

-- ---------------------------------------------------------------- 1. Onde fica a simulação
create table if not exists visualizacao (
  usuario_id    uuid primary key references usuario(id),
  perfil        perfil_acesso not null check (perfil::text <> 'admin'),
  local_id      integer references local(id),
  tecnico_id    integer references tecnico(id),
  atualizado_em timestamptz not null default now()
);
alter table visualizacao enable row level security;
drop policy if exists visualizacao_ler on visualizacao;
create policy visualizacao_ler on visualizacao for select using (usuario_id = auth.uid());
revoke all on visualizacao from public, anon, authenticated;
grant select on visualizacao to authenticated;

-- ---------------------------------------------------------------- 2. Perfil real e perfil efetivo
-- Perfil gravado na tabela usuario (sem simulação).
create or replace function public.fn_perfil_real() returns perfil_acesso
language sql stable security definer set search_path = public as $$
  select perfil from usuario where id = auth.uid() and ativo
$$;

-- Perfil efetivo: o simulado, se o usuário for administrador de verdade e estiver simulando; senão, o real.
create or replace function public.fn_perfil() returns perfil_acesso
language sql stable security definer set search_path = public as $$
  select case when r.perfil = 'admin'
              then coalesce((select v.perfil from visualizacao v where v.usuario_id = auth.uid()), r.perfil)
              else r.perfil end
    from (select fn_perfil_real() as perfil) r
$$;

-- A simulação vale (administrador real com uma linha em visualizacao)?
create or replace function public.fn_simulacao() returns visualizacao
language sql stable security definer set search_path = public as $$
  select v.* from visualizacao v where v.usuario_id = auth.uid() and fn_perfil_real() = 'admin'
$$;

-- Técnico do login (tecnico.usuario_id) ou o técnico simulado.
create or replace function public.fn_tecnico_atual() returns integer
language sql stable security definer set search_path = public as $$
  select case when (fn_simulacao()).usuario_id is not null then (fn_simulacao()).tecnico_id
              else (select t.id from tecnico t where t.usuario_id = auth.uid() order by t.id limit 1) end
$$;

-- O local está entre os estoques do usuário (usuario_local) ou é o estoque simulado?
create or replace function public.fn_local_do_usuario(p_local integer) returns boolean
language sql stable security definer set search_path = public as $$
  select case when (fn_simulacao()).usuario_id is not null then (fn_simulacao()).local_id is not distinct from p_local
              else exists (select 1 from usuario_local ul where ul.usuario_id = auth.uid() and ul.local_id = p_local) end
$$;

-- ---------------------------------------------------------------- 3. Regras de local com o perfil efetivo
create or replace function public.fn_pode_ver_local(p_local integer) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    case fn_perfil()::text
      when 'admin'       then true
      when 'consulta'    then true
      when 'agendamento' then true
      when 'operador'    then fn_local_do_usuario(p_local)
      when 'tecnico'     then exists (select 1 from local l where l.id = p_local and l.tecnico_id = fn_tecnico_atual())
    end, false)
$$;

create or replace function public.fn_pode_operar_local(p_local integer) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    case fn_perfil()::text
      when 'admin'    then true
      when 'operador' then fn_local_do_usuario(p_local)
      when 'tecnico'  then exists (select 1 from local l where l.id = p_local and l.tecnico_id = fn_tecnico_atual())
    end, false)
$$;

-- ---------------------------------------------------------------- 4. registrar_movimentacao: técnico do login ou o simulado
create or replace function public.registrar_movimentacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo tipo_movimento := (p->>'tipo')::tipo_movimento;
  v_local integer := (p->>'local_id')::int;
  v_perfil perfil_acesso := fn_perfil();
  v_id bigint;
  v_entrada boolean := v_tipo in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE');
  v_modo modo_envio := nullif(p->>'modo_envio','')::modo_envio;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
  v_data date;
begin
  if v_perfil is null then raise exception 'Usuário sem acesso' using errcode = '42501'; end if;
  if v_tipo = 'TRANSFERENCIA' then raise exception 'Use criar_transferencia' ; end if;
  if v_local is null then raise exception 'Informe o local'; end if;
  if not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if v_perfil = 'tecnico' and v_tipo <> 'SAIDA_CLIENTE' then
    raise exception 'Técnico só pode registrar saída para cliente' using errcode = '42501';
  end if;
  if v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') and nullif(p->>'unidade_id','') is null then
    raise exception 'Informe o cliente/unidade';
  end if;
  if v_tipo = 'AJUSTE' and nullif(p->>'observacao','') is null then
    raise exception 'Ajuste exige justificativa';
  end if;
  v_data := fn_data_movimento(p->>'data');

  if v_tipo = 'SAIDA_CLIENTE' then
    if v_perfil = 'tecnico' then
      v_modo := 'tecnico';
      v_tec := fn_tecnico_atual();   -- o técnico do login (ou o simulado pelo administrador)
    end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    if v_modo = 'tecnico' and v_tec is null then raise exception 'Informe o técnico que leva o material'; end if;
    if v_modo <> 'tecnico' then v_tec := null; end if;
  else
    v_modo := null; v_tec := null;
  end if;

  perform fn_travar_locais(array[v_local]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, unidade_id, fornecedor_id,
                            numero_nf, finalidade, chamado_url, observacao, modo_envio, codigo_rastreio, tecnico_id,
                            criado_por)
  values (v_tipo, 'registrado', v_data,
          case when v_entrada then null else v_local end,
          case when v_entrada then v_local else null end,
          nullif(p->>'unidade_id','')::int, nullif(p->>'fornecedor_id','')::int,
          nullif(p->>'numero_nf',''), nullif(p->>'finalidade','')::finalidade,
          nullif(p->>'chamado_url',''), nullif(p->>'observacao',''), v_modo,
          case when v_tipo = 'SAIDA_CLIENTE' then nullif(p->>'codigo_rastreio','') end, v_tec,
          auth.uid())
  returning id into v_id;

  if v_tipo = 'AJUSTE' then
    update movimentacao set local_destino_id = v_local, local_origem_id = null where id = v_id;
  end if;

  perform fn_gravar_itens(v_id, p->'itens');

  -- Dedicado nasce por devolução de cliente, ajuste ou recebimento de transferência ("Dedicado para").
  if v_tipo not in ('DEVOLUCAO_CLIENTE','AJUSTE')
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por devolução de cliente, ajuste de inventário ou transferência';
  end if;
  -- Na compra, item que já sai de um dedicado também não faz sentido (criaria dedicado na entrada).
  if v_tipo = 'ENTRADA_COMPRA'
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservado_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por devolução de cliente, ajuste de inventário ou transferência';
  end if;

  if v_tipo <> 'AJUSTE' and exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  if v_tipo = 'SAIDA_CLIENTE' and exists (
       select 1 from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
        where i.movimentacao_id = v_id and i.reservado_unidade_id is not null
          and i.reservado_unidade_id is distinct from m.unidade_id) then
    raise exception 'Item reservado só pode sair para a unidade reservada';
  end if;

  perform fn_verificar_saldo(array[v_local]);
  perform fn_verificar_dedicado_inteiro(v_id);
  return v_id;
end $$;

-- ---------------------------------------------------------------- 5. Ativar e voltar
-- p: {perfil: null|'admin'|'operador'|'tecnico'|'consulta'|'agendamento', local_id, tecnico_id}
--   operador e agendamento: local_id (estoque fixo) obrigatório; consulta: local_id opcional (só informativo);
--   tecnico: tecnico_id (tecnico.id) obrigatório e com estoque (carro); o local passa a ser a base dele.
--   perfil nulo ou 'admin': volta a administrador.
create or replace function public.definir_visualizacao(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_perfil text := nullif(btrim(coalesce(p->>'perfil','')), '');
  v_local integer := nullif(p->>'local_id','')::int;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
begin
  if fn_perfil_real() is distinct from 'admin' then
    raise exception 'Só o administrador pode ver como outro perfil' using errcode = '42501';
  end if;

  if v_perfil is null or v_perfil = 'admin' then
    delete from visualizacao where usuario_id = auth.uid();
    insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
    values (auth.uid(), 'visualizacao', auth.uid()::text, 'VER_COMO', jsonb_build_object('perfil', 'admin'));
    return;
  end if;

  if v_perfil not in ('operador','tecnico','consulta','agendamento') then
    raise exception 'Perfil inválido: use operador, tecnico, consulta ou agendamento';
  end if;
  if v_perfil in ('operador','agendamento') then
    if v_local is null or not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'Escolha o estoque fixo (por exemplo, Nova Lima ou SBC)';
    end if;
    v_tec := null;
  elsif v_perfil = 'tecnico' then
    if v_tec is null or not exists (select 1 from tecnico where id = v_tec) then raise exception 'Escolha o técnico'; end if;
    if not exists (select 1 from local where tecnico_id = v_tec) then
      raise exception 'Este técnico não tem estoque (carro) cadastrado';
    end if;
    select l.base_id into v_local from local l where l.tecnico_id = v_tec order by l.id limit 1;
  else  -- consulta
    if v_local is not null and not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'Escolha um estoque fixo';
    end if;
    v_tec := null;
  end if;

  insert into visualizacao (usuario_id, perfil, local_id, tecnico_id, atualizado_em)
  values (auth.uid(), v_perfil::perfil_acesso, v_local, v_tec, now())
  on conflict (usuario_id) do update
    set perfil = excluded.perfil, local_id = excluded.local_id, tecnico_id = excluded.tecnico_id, atualizado_em = now();
  insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
  values (auth.uid(), 'visualizacao', auth.uid()::text, 'VER_COMO',
          jsonb_build_object('perfil', v_perfil, 'local_id', v_local, 'tecnico_id', v_tec));
end $$;

-- ---------------------------------------------------------------- 6. Para a tela: quem sou e como estou vendo
create or replace view minha_visualizacao with (security_invoker = true) as
select u.id as usuario_id,
       u.perfil::text as perfil_real,
       fn_perfil()::text as perfil,
       (u.perfil = 'admin' and u.ativo and v.usuario_id is not null) as simulando,
       case when u.perfil = 'admin' and u.ativo then v.local_id end as local_id,
       case when u.perfil = 'admin' and u.ativo then l.nome end as local_nome,
       case when u.perfil = 'admin' and u.ativo then v.tecnico_id end as tecnico_id,
       case when u.perfil = 'admin' and u.ativo then t.nome end as tecnico_nome,
       array(select x.id from local x where fn_pode_operar_local(x.id) order by x.id) as locais_operaveis
  from usuario u
  left join visualizacao v on v.usuario_id = u.id
  left join local l on l.id = v.local_id
  left join tecnico t on t.id = v.tecnico_id
 where u.id = auth.uid();
revoke all on minha_visualizacao from public, anon, authenticated;
grant select on minha_visualizacao to authenticated;

-- ---------------------------------------------------------------- 7. Permissões
revoke execute on function public.fn_perfil_real(), public.fn_simulacao(), public.fn_tecnico_atual(),
  public.fn_local_do_usuario(integer) from public, anon, authenticated;
revoke execute on function public.definir_visualizacao(jsonb), public.fn_perfil(), public.fn_pode_ver_local(integer),
  public.fn_pode_operar_local(integer), public.registrar_movimentacao(jsonb) from public, anon;
grant execute on function public.definir_visualizacao(jsonb), public.fn_perfil(), public.fn_pode_ver_local(integer),
  public.fn_pode_operar_local(integer), public.registrar_movimentacao(jsonb) to authenticated;


-- ================================================================ 0018_finalidade
-- Finalidade da solicitação (mesmo conteúdo de atualizar_finalidade.sql).

alter table solicitacao add column if not exists finalidade text;
alter table solicitacao drop constraint if exists solicitacao_finalidade_valida;
alter table solicitacao add constraint solicitacao_finalidade_valida
  check (finalidade is null or finalidade in ('mobilizacao', 'manutencao'));

-- criar_solicitacao: igual à de atualizar_fluxo_pedidos.sql, mais a finalidade obrigatória.
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer; v_dest integer; v_id bigint;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
begin
  if fn_perfil() is null or fn_perfil()::text <> 'agendamento' then
    raise exception 'Só o agendamento cria solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  if v_tipo is null or v_tipo not in ('enviar_cliente','enviar_dedicado','retirar_dedicado') then
    raise exception 'Tipo de solicitação inválido: use enviar_cliente, enviar_dedicado ou retirar_dedicado';
  end if;
  if v_un is null or not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;

  if v_tipo in ('enviar_cliente','enviar_dedicado') then
    v_orig := nullif(p->>'origem_id','')::int;
    if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
      raise exception 'Informe o estoque de onde sai';
    end if;
  else
    v_dest := nullif(p->>'destino_id','')::int;
    if v_dest is null or not exists (select 1 from local where id = v_dest and tipo = 'estoque') then
      raise exception 'Informe o estoque para onde vai';
    end if;
  end if;
  if v_tipo = 'enviar_dedicado' then
    if v_n > 0 then raise exception 'Enviar dedicado leva o dedicado inteiro: não informe itens'; end if;
    if fn_itens_dedicado(v_orig, v_un) = '[]'::jsonb then
      raise exception 'Não há estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = v_orig);
    end if;
  elsif v_n = 0 then
    raise exception 'Informe ao menos um item';
  end if;
  -- Enviar e retirar dedicado exigem o link do chamado (Jira); nos outros tipos ele é opcional.
  if v_tipo in ('enviar_dedicado','retirar_dedicado') then
    if v_chamado is null then
      raise exception 'Informe o link do chamado: é obrigatório para enviar e retirar dedicado';
    end if;
    if v_chamado !~* '^https?://' then
      raise exception 'O link do chamado deve começar com http:// ou https://';
    end if;
  end if;

  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, destino_id, unidade_id, chamado_url, observacao, finalidade)
  values (v_tipo, auth.uid(), v_orig, v_dest, v_un, v_chamado, nullif(p->>'observacao',''), v_fin)
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);
  return v_id;
end $$;

revoke execute on function public.criar_solicitacao(jsonb) from public, anon;
grant execute on function public.criar_solicitacao(jsonb) to authenticated;


-- ============================================================ Envio para estoque técnico (atualizar_envio_tecnico.sql)
-- Envio para estoque técnico (tela Registrar): registrar_movimentacao aceita tipo 'ENVIO_TECNICO'.
-- Sai do estoque escolhido e entra NA HORA no carro do técnico: grava uma TRANSFERENCIA já
-- 'recebido' (sem trânsito, sem confirmação), então efeito_estoque e o Histórico já a tratam.
-- p: {tipo:'ENVIO_TECNICO', local_id (estoque de origem), tecnico_id (tecnico.id, obrigatório),
--     modo_envio (correios|retirada|transportadora|tecnico, obrigatório), chamado_url (opcional),
--     data, observacao, itens}
-- Idempotente (create or replace). Rode uma vez depois de atualizar_finalidade.sql.

create or replace function public.registrar_movimentacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_envio boolean := (p->>'tipo') = 'ENVIO_TECNICO';
  v_tipo tipo_movimento := case when (p->>'tipo') = 'ENVIO_TECNICO' then 'TRANSFERENCIA' else (p->>'tipo') end::tipo_movimento;
  v_local integer := (p->>'local_id')::int;
  v_perfil perfil_acesso := fn_perfil();
  v_id bigint;
  v_entrada boolean := v_tipo in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE');
  v_modo modo_envio := nullif(p->>'modo_envio','')::modo_envio;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
  v_dest integer;
  v_data date;
begin
  if v_perfil is null then raise exception 'Usuário sem acesso' using errcode = '42501'; end if;
  if v_tipo = 'TRANSFERENCIA' and not v_envio then raise exception 'Use criar_transferencia' ; end if;
  if v_local is null then raise exception 'Informe o local'; end if;
  if not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if v_perfil = 'tecnico' and v_tipo <> 'SAIDA_CLIENTE' then
    raise exception 'Técnico só pode registrar saída para cliente' using errcode = '42501';
  end if;

  -- ------------------------------------------------ Envio para estoque técnico
  if v_envio then
    if not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'O envio para estoque técnico sai de um estoque fixo';
    end if;
    if v_tec is null then raise exception 'Informe o técnico que recebe'; end if;
    select l.id into v_dest from local l where l.tecnico_id = v_tec and l.tipo = 'tecnico' order by l.id limit 1;
    if v_dest is null then raise exception 'Este técnico não tem estoque (carro) cadastrado'; end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    v_data := fn_data_movimento(p->>'data');

    perform fn_travar_locais(array[v_local, v_dest]);

    insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, chamado_url, observacao,
                              modo_envio, tecnico_id, recebido_em, recebido_por, criado_por)
    values ('TRANSFERENCIA', 'recebido', v_data, v_local, v_dest, nullif(p->>'chamado_url',''),
            nullif(p->>'observacao',''), v_modo, v_tec, now(), auth.uid(), auth.uid())
    returning id into v_id;

    perform fn_gravar_itens(v_id, p->'itens');

    if exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
      raise exception 'Item dedicado só nasce por devolução de cliente, ajuste de inventário ou transferência';
    end if;
    if exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
      raise exception 'Quantidade deve ser maior que zero';
    end if;

    perform fn_verificar_saldo(array[v_local]);
    perform fn_verificar_dedicado_inteiro(v_id);
    return v_id;
  end if;

  -- ------------------------------------------------ Demais tipos (sem mudança)
  if v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') and nullif(p->>'unidade_id','') is null then
    raise exception 'Informe o cliente/unidade';
  end if;
  if v_tipo = 'AJUSTE' and nullif(p->>'observacao','') is null then
    raise exception 'Ajuste exige justificativa';
  end if;
  v_data := fn_data_movimento(p->>'data');

  if v_tipo = 'SAIDA_CLIENTE' then
    if v_perfil = 'tecnico' then
      v_modo := 'tecnico';
      v_tec := fn_tecnico_atual();   -- o técnico do login (ou o simulado pelo administrador)
    end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    if v_modo = 'tecnico' and v_tec is null then raise exception 'Informe o técnico que leva o material'; end if;
    if v_modo <> 'tecnico' then v_tec := null; end if;
  else
    v_modo := null; v_tec := null;
  end if;

  perform fn_travar_locais(array[v_local]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, unidade_id, fornecedor_id,
                            numero_nf, finalidade, chamado_url, observacao, modo_envio, codigo_rastreio, tecnico_id,
                            criado_por)
  values (v_tipo, 'registrado', v_data,
          case when v_entrada then null else v_local end,
          case when v_entrada then v_local else null end,
          nullif(p->>'unidade_id','')::int, nullif(p->>'fornecedor_id','')::int,
          nullif(p->>'numero_nf',''), nullif(p->>'finalidade','')::finalidade,
          nullif(p->>'chamado_url',''), nullif(p->>'observacao',''), v_modo,
          case when v_tipo = 'SAIDA_CLIENTE' then nullif(p->>'codigo_rastreio','') end, v_tec,
          auth.uid())
  returning id into v_id;

  if v_tipo = 'AJUSTE' then
    update movimentacao set local_destino_id = v_local, local_origem_id = null where id = v_id;
  end if;

  perform fn_gravar_itens(v_id, p->'itens');

  -- Dedicado nasce por devolução de cliente, ajuste ou recebimento de transferência ("Dedicado para").
  if v_tipo not in ('DEVOLUCAO_CLIENTE','AJUSTE')
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por devolução de cliente, ajuste de inventário ou transferência';
  end if;
  -- Na compra, item que já sai de um dedicado também não faz sentido (criaria dedicado na entrada).
  if v_tipo = 'ENTRADA_COMPRA'
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservado_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por devolução de cliente, ajuste de inventário ou transferência';
  end if;

  if v_tipo <> 'AJUSTE' and exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  if v_tipo = 'SAIDA_CLIENTE' and exists (
       select 1 from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
        where i.movimentacao_id = v_id and i.reservado_unidade_id is not null
          and i.reservado_unidade_id is distinct from m.unidade_id) then
    raise exception 'Item reservado só pode sair para a unidade reservada';
  end if;

  perform fn_verificar_saldo(array[v_local]);
  perform fn_verificar_dedicado_inteiro(v_id);
  return v_id;
end $$;


-- ============================================================ Atualização 2026-11-25 (atualizar_2026_11_25.sql)
-- Atualização 2026-11-25 (spec2). Rode uma vez depois de atualizar_envio_tecnico.sql. Idempotente.
--  1. Fornecedor sai do sistema (tabela e colunas).
--  2. registrar_transferencia: envio direto (sem pedido), fica em trânsito e o destino confirma.
--  3. Devolução de cliente: modo de envio obrigatório (técnico que entregou, se for técnico), sem dedicado;
--     (kits ficam em item_associado: atualizar_kits.sql).
--  4. Descarte exige justificativa.
--  5. Chip M2M x Voz e Dados (produto.chip_rede); MDVR e DashCAM passam a usar chip;
--     trocar_chip usa o avulso do tipo certo; trocar_chips_entre troca chips entre dois equipamentos.
--  6. O administrador também cria solicitações.

-- ---------------------------------------------------------------- 1. Fornecedor
alter table movimentacao  drop column if exists fornecedor_id;
alter table produto       drop column if exists fornecedor_id;
alter table pedido_compra drop column if exists fornecedor_id;
drop table if exists fornecedor cascade;

-- ---------------------------------------------------------------- 5. Chip M2M x Voz e Dados
alter table produto add column if not exists chip_rede text;
alter table produto drop constraint if exists produto_chip_rede_valida;
alter table produto add constraint produto_chip_rede_valida check (chip_rede is null or chip_rede in ('m2m', 'voz_dados'));

update produto set usa_chip = true where nome in ('MDVR Intelbras 3404', 'MDVR Intelbras 5404', 'DashCAM');
update produto set chip_rede = 'voz_dados'
 where chip_rede is null and nome in ('MDVR Intelbras 3404', 'MDVR Intelbras 5404', 'DashCAM');
update produto set chip_rede = 'm2m'
 where chip_rede is null and usa_chip and fabricante in ('Ruptela', 'Teltonika', 'GalileoSky');
-- chips avulsos
update produto set chip_tipo = 'claro' where chip_tipo is null and nome = 'Chip Claro Voz e Dados';
update produto set chip_tipo = 'vivo'  where chip_tipo is null and nome = 'Chip Vivo Voz e Dados';
update produto set chip_tipo = 'arqia' where chip_tipo is null and nome = 'Chip Arqia Voz e Dados';
update produto set chip_rede = 'voz_dados' where chip_rede is null and chip_tipo is not null and nome ilike '%voz e dados%';
update produto set chip_rede = 'm2m'       where chip_rede is null and chip_tipo is not null and nome ilike '%m2m%';

-- ---------------------------------------------------------------- 3/4. registrar_movimentacao
-- Igual à de atualizar_envio_tecnico.sql, mais:
--  - sem fornecedor_id;
--  - DESCARTE exige justificativa (observacao);
--  - DEVOLUCAO_CLIENTE exige modo_envio (correios|retirada|transportadora|tecnico) e, se for técnico, tecnico_id;
--    não aceita "Dedicado para". A exceção é o atendimento de Retirar dedicado (atender_solicitacao), que marca
--    a transação com estoque.retirar_dedicado = 'on'.
create or replace function public.registrar_movimentacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_envio boolean := (p->>'tipo') = 'ENVIO_TECNICO';
  v_tipo tipo_movimento := case when (p->>'tipo') = 'ENVIO_TECNICO' then 'TRANSFERENCIA' else (p->>'tipo') end::tipo_movimento;
  v_local integer := (p->>'local_id')::int;
  v_perfil perfil_acesso := fn_perfil();
  v_id bigint;
  v_entrada boolean := v_tipo in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE');
  v_modo modo_envio := nullif(p->>'modo_envio','')::modo_envio;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
  v_interno boolean := coalesce(current_setting('estoque.retirar_dedicado', true), '') = 'on';
  v_dest integer;
  v_data date;
begin
  if v_perfil is null then raise exception 'Usuário sem acesso' using errcode = '42501'; end if;
  if v_tipo = 'TRANSFERENCIA' and not v_envio then raise exception 'Use registrar_transferencia' ; end if;
  if v_local is null then raise exception 'Informe o local'; end if;
  if not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if v_perfil = 'tecnico' and v_tipo <> 'SAIDA_CLIENTE' then
    raise exception 'Técnico só pode registrar saída para cliente' using errcode = '42501';
  end if;

  -- ------------------------------------------------ Envio para estoque técnico
  if v_envio then
    if not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'O envio para estoque técnico sai de um estoque fixo';
    end if;
    if v_tec is null then raise exception 'Informe o técnico que recebe'; end if;
    select l.id into v_dest from local l where l.tecnico_id = v_tec and l.tipo = 'tecnico' order by l.id limit 1;
    if v_dest is null then raise exception 'Este técnico não tem estoque (carro) cadastrado'; end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    v_data := fn_data_movimento(p->>'data');

    perform fn_travar_locais(array[v_local, v_dest]);

    insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, chamado_url, observacao,
                              modo_envio, tecnico_id, recebido_em, recebido_por, criado_por)
    values ('TRANSFERENCIA', 'recebido', v_data, v_local, v_dest, nullif(p->>'chamado_url',''),
            nullif(p->>'observacao',''), v_modo, v_tec, now(), auth.uid(), auth.uid())
    returning id into v_id;

    perform fn_gravar_itens(v_id, p->'itens');

    if exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
      raise exception 'Item dedicado só nasce por transferência recebida (Dedicado para), ajuste de inventário ou atendimento de Retirar dedicado';
    end if;
    if exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
      raise exception 'Quantidade deve ser maior que zero';
    end if;

    perform fn_verificar_saldo(array[v_local]);
    perform fn_verificar_dedicado_inteiro(v_id);
    return v_id;
  end if;

  -- ------------------------------------------------ Demais tipos
  if v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') and nullif(p->>'unidade_id','') is null then
    raise exception 'Informe o cliente/unidade';
  end if;
  if v_tipo = 'AJUSTE' and nullif(p->>'observacao','') is null then
    raise exception 'Ajuste exige justificativa';
  end if;
  if v_tipo = 'DESCARTE' and nullif(btrim(p->>'observacao'),'') is null then
    raise exception 'Descarte exige justificativa';
  end if;
  v_data := fn_data_movimento(p->>'data');

  if v_tipo = 'SAIDA_CLIENTE' then
    if v_perfil = 'tecnico' then
      v_modo := 'tecnico';
      v_tec := fn_tecnico_atual();   -- o técnico do login (ou o simulado pelo administrador)
    end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    if v_modo = 'tecnico' and v_tec is null then raise exception 'Informe o técnico que leva o material'; end if;
    if v_modo <> 'tecnico' then v_tec := null; end if;
  elsif v_tipo = 'DEVOLUCAO_CLIENTE' and not v_interno then
    if v_modo is null then raise exception 'Informe o modo de envio do recebimento'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    if v_modo = 'tecnico' and v_tec is null then raise exception 'Informe o técnico que entregou o material'; end if;
    if v_modo <> 'tecnico' then v_tec := null; end if;
  else
    v_modo := null; v_tec := null;
  end if;

  perform fn_travar_locais(array[v_local]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, unidade_id,
                            numero_nf, finalidade, chamado_url, observacao, modo_envio, codigo_rastreio, tecnico_id,
                            criado_por)
  values (v_tipo, 'registrado', v_data,
          case when v_entrada then null else v_local end,
          case when v_entrada then v_local else null end,
          nullif(p->>'unidade_id','')::int,
          nullif(p->>'numero_nf',''), nullif(p->>'finalidade','')::finalidade,
          nullif(p->>'chamado_url',''), nullif(p->>'observacao',''), v_modo,
          case when v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') then nullif(p->>'codigo_rastreio','') end, v_tec,
          auth.uid())
  returning id into v_id;

  if v_tipo = 'AJUSTE' then
    update movimentacao set local_destino_id = v_local, local_origem_id = null where id = v_id;
  end if;

  perform fn_gravar_itens(v_id, p->'itens');

  -- Dedicado nasce por ajuste, transferência recebida ("Dedicado para") ou atendimento de Retirar dedicado.
  if v_tipo <> 'AJUSTE' and not (v_tipo = 'DEVOLUCAO_CLIENTE' and v_interno)
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por transferência recebida (Dedicado para), ajuste de inventário ou atendimento de Retirar dedicado';
  end if;
  -- Na compra, item que já sai de um dedicado também não faz sentido (criaria dedicado na entrada).
  if v_tipo = 'ENTRADA_COMPRA'
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservado_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por transferência recebida (Dedicado para), ajuste de inventário ou atendimento de Retirar dedicado';
  end if;

  if v_tipo <> 'AJUSTE' and exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  if v_tipo = 'SAIDA_CLIENTE' and exists (
       select 1 from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
        where i.movimentacao_id = v_id and i.reservado_unidade_id is not null
          and i.reservado_unidade_id is distinct from m.unidade_id) then
    raise exception 'Item reservado só pode sair para a unidade reservada';
  end if;

  perform fn_verificar_saldo(array[v_local]);
  perform fn_verificar_dedicado_inteiro(v_id);
  return v_id;
end $$;

-- ---------------------------------------------------------------- 2. registrar_transferencia (envio direto)
-- p: {origem_id, destino_id, data, modo_envio, codigo_rastreio, prazo_chegada, chamado_url, observacao,
--     itens:[{produto_id, condicao, quantidade, reservado_unidade_id, reservar_para_unidade_id}]}
-- Admin ou operador da origem. Fica em trânsito; o destino confirma com confirmar_recebimento.
create or replace function public.registrar_transferencia(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if fn_perfil()::text is distinct from 'admin' and fn_perfil()::text is distinct from 'operador' then
    raise exception 'Só administrador e operador registram transferência' using errcode = '42501';
  end if;
  if nullif(p->>'origem_id','') is null or not fn_pode_operar_local((p->>'origem_id')::int) then
    raise exception 'Sem permissão para enviar deste local' using errcode = '42501';
  end if;
  if nullif(p->>'modo_envio','') is null then raise exception 'Informe o modo de envio'; end if;
  v_id := criar_transferencia(p);
  update movimentacao set chamado_url = nullif(btrim(p->>'chamado_url'),'') where id = v_id;
  return v_id;
end $$;

-- ---------------------------------------------------------------- 5. trocar_chip: avulso do tipo certo (M2M ou Voz e Dados)
-- p: {local_id, produto_id, quantidade, de, para, chip_retirado ('estoque'|'descartar'), observacao, data}
create or replace function public.trocar_chip(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_local integer := (p->>'local_id')::int; v_prod integer := (p->>'produto_id')::int;
  v_qtd integer := (p->>'quantidade')::int;
  v_de text := coalesce(nullif(p->>'de',''), 'novo'); v_para text := coalesce(nullif(p->>'para',''), 'novo');
  v_dest text := coalesce(nullif(p->>'chip_retirado',''), 'estoque');
  v_id bigint; v_chip_de integer; v_chip_para integer; v_obs text := nullif(p->>'observacao','');
  v_data date; v_rede text;
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam chip' using errcode = '42501';
  end if;
  if v_local is null or not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if not exists (select 1 from produto where id = v_prod and usa_chip) then raise exception 'Este item não usa chip'; end if;
  select coalesce(chip_rede, 'm2m') into v_rede from produto where id = v_prod;
  if v_qtd is null or v_qtd <= 0 then raise exception 'Quantidade deve ser maior que zero'; end if;
  if v_de not in ('novo','claro','vivo','arqia') or v_para not in ('novo','claro','vivo','arqia') then
    raise exception 'Chip inválido';
  end if;
  if v_de = v_para and (v_de = 'novo' or v_dest <> 'descartar') then
    raise exception 'Para trocar por outro chip da mesma operadora, escolha descartar o chip retirado';
  end if;
  if v_dest not in ('estoque','descartar') then raise exception 'chip_retirado deve ser estoque ou descartar'; end if;
  if v_dest = 'descartar' and v_de <> 'novo' and v_obs is null then
    raise exception 'Descartar chip exige o motivo (ex.: módulo não comunicou)';
  end if;
  v_data := fn_data_movimento(p->>'data');
  if v_de <> 'novo' then
    select id into v_chip_de from produto where chip_tipo = v_de and coalesce(chip_rede,'m2m') = v_rede and ativo order by id limit 1;
    if v_chip_de is null then raise exception 'Não há chip avulso % % cadastrado', fn_rotulo_chip(v_de),
      case v_rede when 'voz_dados' then 'Voz e Dados' else 'M2M' end; end if;
  end if;
  if v_para <> 'novo' then
    select id into v_chip_para from produto where chip_tipo = v_para and coalesce(chip_rede,'m2m') = v_rede and ativo order by id limit 1;
    if v_chip_para is null then raise exception 'Não há chip avulso % % cadastrado', fn_rotulo_chip(v_para),
      case v_rede when 'voz_dados' then 'Voz e Dados' else 'M2M' end; end if;
  end if;

  perform fn_travar_locais(array[v_local]);
  insert into movimentacao (tipo, status, data, local_destino_id, observacao, criado_por)
  values ('TROCA_CHIP', 'registrado', v_data, v_local,
          concat_ws(E'\n', case when v_de = v_para then 'Chip ' || fn_rotulo_chip(v_de) || ' substituído por outro' else fn_rotulo_chip(v_de) || ' → ' || fn_rotulo_chip(v_para) end ||
                    case when v_de <> 'novo' and v_dest = 'descartar' then ' (chip retirado descartado)' else '' end, v_obs), auth.uid())
  returning id into v_id;
  if v_de <> v_para then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values
      (v_id, v_prod, v_de::condicao_item, -v_qtd), (v_id, v_prod, v_para::condicao_item, v_qtd);
  end if;
  if v_chip_de is not null and v_dest = 'estoque' then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values (v_id, v_chip_de, 'novo', v_qtd);
  end if;
  if v_chip_para is not null then
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values (v_id, v_chip_para, 'novo', -v_qtd);
  end if;
  perform fn_verificar_saldo(array[v_local]);
  perform fn_verificar_dedicado_inteiro(v_id);
  return v_id;
end $$;

-- ---------------------------------------------------------------- 5. trocar_chips_entre (entre dois equipamentos)
-- p: {local_id, produto_a_id, chip_a, produto_b_id, chip_b, quantidade, data, observacao}
-- N de A (chip_a) e N de B (chip_b) trocam os chips: A fica chip_b e B fica chip_a. Um dos dois pode ser
-- 'novo' (sem chip): o chip só muda de equipamento. Mesmo tipo de chip (M2M ou Voz e Dados), só estoque livre.
create or replace function public.trocar_chips_entre(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_local integer := nullif(p->>'local_id','')::int;
  v_a integer := nullif(p->>'produto_a_id','')::int; v_b integer := nullif(p->>'produto_b_id','')::int;
  v_ca text := coalesce(nullif(p->>'chip_a',''), 'novo'); v_cb text := coalesce(nullif(p->>'chip_b',''), 'novo');
  v_qtd integer := nullif(p->>'quantidade','')::int;
  v_ra text; v_rb text; v_id bigint; v_data date;
begin
  if fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam chip' using errcode = '42501';
  end if;
  if v_local is null or not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if v_a is null or v_b is null or v_a = v_b then raise exception 'Escolha dois equipamentos diferentes'; end if;
  select case when usa_chip then coalesce(chip_rede,'m2m') end into v_ra from produto where id = v_a;
  select case when usa_chip then coalesce(chip_rede,'m2m') end into v_rb from produto where id = v_b;
  if v_ra is null or v_rb is null then raise exception 'Os dois equipamentos precisam usar chip'; end if;
  if v_ra <> v_rb then raise exception 'Só dá para trocar chips entre equipamentos do mesmo tipo de chip (M2M com M2M, Voz e Dados com Voz e Dados)'; end if;
  if v_ca not in ('novo','claro','vivo','arqia') or v_cb not in ('novo','claro','vivo','arqia') then
    raise exception 'Chip inválido';
  end if;
  if v_ca = v_cb then raise exception 'Os dois equipamentos estão com o mesmo chip: não há o que trocar'; end if;
  if v_qtd is null or v_qtd <= 0 then raise exception 'Quantidade deve ser maior que zero'; end if;
  v_data := fn_data_movimento(p->>'data');

  perform fn_travar_locais(array[v_local]);
  insert into movimentacao (tipo, status, data, local_destino_id, observacao, criado_por)
  values ('TROCA_CHIP', 'registrado', v_data, v_local,
          concat_ws(E'\n', 'Troca entre equipamentos: ' || v_qtd || ' ' || (select nome from produto where id = v_a) ||
                    ' (' || fn_rotulo_chip(v_ca) || ' → ' || fn_rotulo_chip(v_cb) || ') e ' ||
                    (select nome from produto where id = v_b) || ' (' || fn_rotulo_chip(v_cb) || ' → ' || fn_rotulo_chip(v_ca) || ')',
                    nullif(p->>'observacao','')), auth.uid())
  returning id into v_id;
  insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade) values
    (v_id, v_a, v_ca::condicao_item, -v_qtd), (v_id, v_a, v_cb::condicao_item, v_qtd),
    (v_id, v_b, v_cb::condicao_item, -v_qtd), (v_id, v_b, v_ca::condicao_item, v_qtd);
  perform fn_verificar_saldo(array[v_local]);
  return v_id;
end $$;

-- ---------------------------------------------------------------- 6. criar_solicitacao: o administrador também cria
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer; v_dest integer; v_id bigint;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
begin
  if fn_perfil() is null or fn_perfil()::text not in ('agendamento','admin') then
    raise exception 'Só o agendamento e o administrador criam solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  if v_tipo is null or v_tipo not in ('enviar_cliente','enviar_dedicado','retirar_dedicado') then
    raise exception 'Tipo de solicitação inválido: use enviar_cliente, enviar_dedicado ou retirar_dedicado';
  end if;
  if v_un is null or not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;

  if v_tipo in ('enviar_cliente','enviar_dedicado') then
    v_orig := nullif(p->>'origem_id','')::int;
    if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
      raise exception 'Informe o estoque de onde sai';
    end if;
  else
    v_dest := nullif(p->>'destino_id','')::int;
    if v_dest is null or not exists (select 1 from local where id = v_dest and tipo = 'estoque') then
      raise exception 'Informe o estoque para onde vai';
    end if;
  end if;
  if v_tipo = 'enviar_dedicado' then
    if v_n > 0 then raise exception 'Enviar dedicado leva o dedicado inteiro: não informe itens'; end if;
    if fn_itens_dedicado(v_orig, v_un) = '[]'::jsonb then
      raise exception 'Não há estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = v_orig);
    end if;
  elsif v_n = 0 then
    raise exception 'Informe ao menos um item';
  end if;
  -- Enviar e retirar dedicado exigem o link do chamado (Jira); nos outros tipos ele é opcional.
  if v_tipo in ('enviar_dedicado','retirar_dedicado') then
    if v_chamado is null then
      raise exception 'Informe o link do chamado: é obrigatório para enviar e retirar dedicado';
    end if;
    if v_chamado !~* '^https?://' then
      raise exception 'O link do chamado deve começar com http:// ou https://';
    end if;
  end if;

  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, destino_id, unidade_id, chamado_url, observacao, finalidade)
  values (v_tipo, auth.uid(), v_orig, v_dest, v_un, v_chamado, nullif(p->>'observacao',''), v_fin)
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);
  return v_id;
end $$;

-- ---------------------------------------------------------------- 3. atender_solicitacao: Retirar dedicado libera o "Dedicado para"
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  if s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  if s.tipo = 'legado' then
    -- Pedido antigo: transferência com os itens do pedido. Chip: pelo id da linha ou pela chave antiga
    -- "<produto_id>|<unidade dedicada ou vazio>".
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id;
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id;

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo in ('enviar_cliente','enviar_dedicado') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'modo_envio', p->>'modo_envio', 'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);   -- libera o "Dedicado para" na devolução
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Permissões
revoke execute on function public.registrar_transferencia(jsonb), public.trocar_chips_entre(jsonb) from public, anon;
grant execute on function public.registrar_transferencia(jsonb), public.trocar_chips_entre(jsonb),
  public.registrar_movimentacao(jsonb), public.trocar_chip(jsonb), public.criar_solicitacao(jsonb),
  public.atender_solicitacao(bigint, jsonb) to authenticated;


-- ============================================================ Kits (atualizar_kits.sql)
-- Kits (spec3): catálogo novo de periféricos e kits em item_associado ("Com kit" na tela).
-- Rode uma vez depois de atualizar_2026_11_25.sql. Idempotente.
-- item_associado ganha: opcional (aparece desmarcado na tela) e grupo (mesmo grupo = escolhe um só).
-- A case de tablet tem o seu plug como associado: ao escolher a case, a tela traz o plug dela (1 nível).

-- ---------------------------------------------------------------- 1. Catálogo
update produto set nome = 'MDVR 3404' where nome = 'MDVR Intelbras 3404'
   and not exists (select 1 from produto where nome = 'MDVR 3404');
update produto set nome = 'MDVR 5404' where nome = 'MDVR Intelbras 5404'
   and not exists (select 1 from produto where nome = 'MDVR 5404');

insert into produto (nome, categoria_id)
select v.nome, (select id from categoria where nome = v.cat)
  from (values
    ('Antena GPS', 'Comunicação e conectividade'), ('Antena GSM Macho', 'Comunicação e conectividade'),
    ('Antena GSM Femea', 'Comunicação e conectividade'), ('Antena Wifi', 'Comunicação e conectividade'),
    ('Chicote MDVR', 'Cabos, chicotes e conexões'), ('Chicote DashCAM', 'Cabos, chicotes e conexões'),
    ('Case Tablet 4 pinos', 'Tablets e acessórios'), ('Case Tablet 10 pinos', 'Tablets e acessórios'),
    ('Case Tablet Tipo C', 'Tablets e acessórios'), ('Suporte Tablet', 'Tablets e acessórios'),
    ('Plug Carregador Tablet 4 pinos', 'Tablets e acessórios'), ('Plug Carregador Tablet 10 pinos', 'Tablets e acessórios')
  ) as v(nome, cat)
 where not exists (select 1 from produto p where lower(p.nome) = lower(v.nome));

-- Saem: apaga se nunca foi usado; com histórico (movimentação, saldo, pedido...) fica inativo.
do $$
declare r record;
begin
  for r in select id, nome from produto
            where nome in ('Case Tablet Samsung', 'Case Tablet Multilaser', 'Suporte Tablet Samsung', 'Suporte Tablet Multilaser')
  loop
    delete from item_associado where produto_id = r.id or associado_id = r.id;
    begin
      delete from produto where id = r.id;
    exception when foreign_key_violation then
      update produto set ativo = false where id = r.id;
      raise notice '% tem movimentação/saldo/pedido: ficou inativo, não foi apagado', r.nome;
    end;
  end loop;
end $$;

-- ---------------------------------------------------------------- 2. Kits em item_associado
alter table item_associado add column if not exists opcional boolean not null default false;
alter table item_associado add column if not exists grupo text;

insert into item_associado (produto_id, associado_id, quantidade, opcional, grupo)
select p.id, a.id, 1, v.opcional, v.grupo
  from (values
    ('Módulo FMC 650', 'Chicote FMC650', false, null), ('Módulo FMC 650', 'Antena GPS', false, null),
    ('Módulo FMC 650', 'Antena GSM Femea', false, null),
    ('Módulo Galileo 7x / 10HUB', 'Chicote Galileo 7x / 10HUB', false, null), ('Módulo Galileo 7x / 10HUB', 'Antena GPS', false, null),
    ('Módulo Galileo 7x / 10HUB', 'Antena GSM Macho', false, null), ('Módulo Galileo 7x / 10HUB', 'Antena Wifi', true, null),
    ('MDVR 3404', 'Chicote MDVR', false, null), ('MDVR 3404', 'Antena GPS', false, null),
    ('MDVR 3404', 'Antena GSM Macho', false, null), ('MDVR 3404', 'Antena Wifi', true, null),
    ('MDVR 5404', 'Antena GPS', false, null), ('MDVR 5404', 'Antena GSM Macho', false, null),
    ('MDVR 5404', 'Antena Wifi', true, null),
    ('DashCAM', 'Chicote DashCAM', false, null),
    ('Camera contexto DVR', 'Extensão cameras', false, null), ('Camera Fadiga DVR', 'Extensão cameras', false, null),
    ('Camera frontal (Adas) DVR', 'Extensão cameras', false, null),
    ('Camera Contexto DashCAM', 'Extensão cameras DashCAM', false, null), ('Camera Fadiga DashCAM', 'Extensão cameras DashCAM', false, null),
    ('Camera frontal (Adas) DashCAM', 'Extensão cameras DashCAM', false, null),
    ('Camera IP', 'Cabo rede', false, null),
    ('Tablet Samsung', 'Suporte Tablet', false, null), ('Tablet Samsung', 'Carregador DC/DC 12V Tablet Roboflex', false, null),
    ('Tablet Samsung', 'Case Tablet 4 pinos', false, 'Case'), ('Tablet Samsung', 'Case Tablet 10 pinos', false, 'Case'),
    ('Tablet Samsung', 'Case Tablet Tipo C', false, 'Case'),
    ('Tablet Multilaser', 'Suporte Tablet', false, null), ('Tablet Multilaser', 'Carregador DC/DC 12V Tablet Roboflex', false, null),
    ('Tablet Multilaser', 'Case Tablet 4 pinos', false, 'Case'), ('Tablet Multilaser', 'Case Tablet 10 pinos', false, 'Case'),
    ('Tablet Multilaser', 'Case Tablet Tipo C', false, 'Case'),
    ('Case Tablet 4 pinos', 'Plug Carregador Tablet 4 pinos', false, null),
    ('Case Tablet 10 pinos', 'Plug Carregador Tablet 10 pinos', false, null)
  ) as v(prod, assoc, opcional, grupo)
  join produto p on p.nome = v.prod
  join produto a on a.nome = v.assoc
on conflict (produto_id, associado_id) do update
  set quantidade = 1, opcional = excluded.opcional, grupo = excluded.grupo;

-- Demais módulos: ficam só com o chicote que já tinham (nenhuma antena).
-- Conferência: avisa se algum nome da lista não existe no catálogo.
do $$ declare v text; begin
  select string_agg(n, ', ') into v from unnest(array['Módulo FMC 650','Módulo Galileo 7x / 10HUB','MDVR 3404','MDVR 5404',
    'DashCAM','Camera contexto DVR','Camera Fadiga DVR','Camera frontal (Adas) DVR','Camera Contexto DashCAM',
    'Camera Fadiga DashCAM','Camera frontal (Adas) DashCAM','Camera IP','Tablet Samsung','Tablet Multilaser',
    'Extensão cameras','Extensão cameras DashCAM','Cabo rede','Chicote FMC650','Chicote Galileo 7x / 10HUB',
    'Carregador DC/DC 12V Tablet Roboflex']) n
   where not exists (select 1 from produto where nome = n);
  if v is not null then raise notice 'Itens não encontrados (kit não criado para eles): %', v; end if;
end $$;


-- ============================================================ Itens no Cadastros (atualizar_itens_admin.sql)
-- Itens (produto) no Cadastros: o administrador inclui, edita e exclui.
-- Incluir/editar: direto na tabela produto (RLS produto_admin). Nome único sem diferenciar maiúsculas.
-- Excluir: excluir_item(p_id) apaga só item sem uso; com movimentação, solicitação, pedido ou sendo componente
-- do kit de outro item, desativa (ativo = false). Retorna 'excluido' ou 'desativado'.
-- Rode uma vez depois de atualizar_kits.sql. Idempotente.

do $$ declare v text; begin
  select string_agg(n, ', ') into v from (select lower(nome) n from produto group by 1 having count(*) > 1) d;
  if v is not null then raise exception 'Há itens com o mesmo nome (maiúsculas à parte): %. Renomeie antes.', v; end if;
end $$;
create unique index if not exists produto_nome_unico_ci on produto (lower(nome));

create or replace function public.excluir_item(p_id integer) returns text
language plpgsql security definer set search_path = public as $$
declare v_nome text;
begin
  if fn_perfil() is distinct from 'admin' then
    raise exception 'Só o administrador exclui itens' using errcode = '42501';
  end if;
  select nome into v_nome from produto where id = p_id;
  if v_nome is null then raise exception 'Item não encontrado'; end if;

  if not exists (select 1 from item_associado where associado_id = p_id) then
    begin
      delete from item_associado where produto_id = p_id;   -- o kit do próprio item
      delete from produto where id = p_id;
      return 'excluido';
    exception when foreign_key_violation then
      null;  -- tem histórico (movimentação, saldo, solicitação, pedido): desativa abaixo
    end;
  end if;

  update produto set ativo = false where id = p_id;
  raise notice '% tem histórico ou faz parte do kit de outro item: foi desativado, não excluído', v_nome;
  return 'desativado';
end $$;

revoke execute on function public.excluir_item(integer) from public, anon;
grant execute on function public.excluir_item(integer) to authenticated;


-- ============================================================ Clientes no Cadastros (atualizar_clientes_admin.sql)
-- Clientes e unidades no Cadastros: o administrador renomeia, move unidade de cliente e exclui.
-- Renomear/mover: update direto (RLS cliente_admin / unidade_admin). Nome único sem diferenciar maiúsculas
-- (cliente no geral; unidade dentro do mesmo cliente).
-- Excluir: excluir_cliente(p_id) / excluir_unidade(p_id) apagam só o que não tem uso; com movimentação,
-- solicitação, dedicado ou reserva, desativam (ativo = false). O cliente vai sempre junto com as unidades.
-- Retornam 'excluido' ou 'desativado'. Rode uma vez depois de atualizar_itens_admin.sql. Idempotente.

alter table cliente         add column if not exists ativo boolean not null default true;
alter table unidade_cliente add column if not exists ativo boolean not null default true;

do $$ declare v text; begin
  select string_agg(n, ', ') into v from (select lower(nome) n from cliente group by 1 having count(*) > 1) d;
  if v is not null then raise exception 'Há clientes com o mesmo nome (maiúsculas à parte): %. Renomeie antes.', v; end if;
  select string_agg(n, ', ') into v from (select lower(nome) n from unidade_cliente group by cliente_id, 1 having count(*) > 1) d;
  if v is not null then raise exception 'Há unidades repetidas no mesmo cliente (maiúsculas à parte): %. Renomeie antes.', v; end if;
end $$;
create unique index if not exists cliente_nome_unico_ci on cliente (lower(nome));
create unique index if not exists unidade_nome_unico_ci on unidade_cliente (cliente_id, lower(nome));

create or replace function public.excluir_unidade(p_id integer) returns text
language plpgsql security definer set search_path = public as $$
begin
  if fn_perfil() is distinct from 'admin' then
    raise exception 'Só o administrador exclui unidades' using errcode = '42501';
  end if;
  if not exists (select 1 from unidade_cliente where id = p_id) then raise exception 'Unidade não encontrada'; end if;
  begin
    delete from unidade_cliente where id = p_id;
    return 'excluido';
  exception when foreign_key_violation then
    null;  -- tem movimentação, solicitação, dedicado ou reserva
  end;
  update unidade_cliente set ativo = false where id = p_id;
  return 'desativado';
end $$;

create or replace function public.excluir_cliente(p_id integer) returns text
language plpgsql security definer set search_path = public as $$
begin
  if fn_perfil() is distinct from 'admin' then
    raise exception 'Só o administrador exclui clientes' using errcode = '42501';
  end if;
  if not exists (select 1 from cliente where id = p_id) then raise exception 'Cliente não encontrado'; end if;
  begin
    delete from unidade_cliente where cliente_id = p_id;
    delete from cliente where id = p_id;
    return 'excluido';
  exception when foreign_key_violation then
    null;  -- alguma unidade tem histórico: nada é apagado
  end;
  update unidade_cliente set ativo = false where cliente_id = p_id;
  update cliente set ativo = false where id = p_id;
  return 'desativado';
end $$;

revoke execute on function public.excluir_cliente(integer), public.excluir_unidade(integer) from public, anon;
grant execute on function public.excluir_cliente(integer), public.excluir_unidade(integer) to authenticated;


-- ============================================================ Planilha oficial (atualizar_planilha_oficial.sql)
-- Catálogo e saldos oficiais pela planilha (11/2026) + regra do kit de tablet.
-- Rode uma vez depois de atualizar_clientes_admin.sql. Idempotente: rodar de novo não muda nada.
--  1. Nomes iguais aos da planilha (renomeia mantendo o id e o histórico; cria o que falta). As linhas
--     "Módulo X Vivo/Claro/Arqia/S/ Chip", "MDVR ... " e "DashCAM ..." são o mesmo item, com o saldo por chip.
--  2. Item ativo fora da planilha: com histórico é desativado; sem histórico é excluído (regra do excluir_item).
--  3. Kit de tablet: grupo "Suporte" (Suporte Tablet | Suporte Tablet Ventosa) e grupo "Case"; cada case traz
--     o seu plug e o seu carregador (o tablet não leva mais carregador direto).
--  4. Saldo LIVRE de Nova Lima = planilha, por um AJUSTE "Inventário oficial (planilha 11/2026)" (só a diferença).
--     Dedicado, São Bernardo e carros de técnico não mudam. Sem nenhum administrador cadastrado (banco novo),
--     o ajuste é pulado com aviso: rode este arquivo de novo depois de criar o administrador.

drop table if exists _planilha;
create temp table _planilha (nome text, condicao text, qtd integer);   -- sem "on commit drop": aqui não há transação única
insert into _planilha (nome, condicao, qtd) values
  ('Buzzer', 'novo', 179),
  ('Cabo rede', 'novo', 22),
  ('Camera Contexto DashCAM', 'novo', 100),
  ('Camera contexto DVR', 'novo', 233),
  ('Camera Fadiga DVR', 'novo', 66),
  ('Camera Fadiga DashCAM', 'novo', 42),
  ('Camera frontal (Adas) DVR', 'novo', 86),
  ('Camera IP', 'novo', 27),
  ('Cartão Memória 128GB', 'novo', 107),
  ('Cartão Memória 128GB MICRO SD', 'novo', 0),
  ('Cartão Memória 256GB', 'novo', 0),
  ('Cartão Memória 256GB MICRO SD', 'novo', 0),
  ('Cartão RFID 125', 'novo', 1400),
  ('Cartão RFID 13,56', 'novo', 50),
  ('Chicote ECO 5', 'novo', 126),
  ('Chicote ECO-LIGHT +S', 'novo', 0),
  ('Chicote FMB920', 'novo', 0),
  ('Chicote FMC130', 'novo', 0),
  ('Chicote FMC150', 'novo', 56),
  ('Chicote FMC650', 'novo', 44),
  ('Chicote Galileo 7x / 10HUB', 'novo', 33),
  ('Chicote Pro4', 'novo', 0),
  ('Chicote Pro5', 'novo', 109),
  ('Chicote SUNTECH Plug Play', 'novo', 0),
  ('Chicote Trace5', 'novo', 0),
  ('Chip Arqia M2M', 'novo', 0),
  ('Chip Arqia Voz e Dados', 'novo', 0),
  ('Chip Claro M2M', 'novo', 0),
  ('Chip Claro Voz e Dados', 'novo', 0),
  ('Chip Vivo M2M', 'novo', 9),
  ('Chip Vivo Voz e Dados', 'novo', 10),
  ('Conversor locomotiva 1 Amper', 'novo', 0),
  ('Conversor locomotiva 15 Amper', 'novo', 0),
  ('Conversor locomotiva 3 Amper', 'novo', 0),
  ('DashCAM', 'vivo', 4),
  ('DashCAM', 'claro', 0),
  ('DashCAM', 'novo', 0),
  ('MDVR 5404', 'vivo', 24),
  ('MDVR 5404', 'claro', 0),
  ('MDVR 5404', 'novo', 9),
  ('MDVR 3404', 'vivo', 42),
  ('MDVR 3404', 'claro', 6),
  ('MDVR 3404', 'novo', 7),
  ('Extensão cameras MDVR', 'novo', 65),
  ('Extensão cameras DashCAM', 'novo', 245),
  ('Galileo Rotograma falado', 'novo', 105),
  ('KIT CTA Comboio', 'novo', 0),
  ('KIT CTA Posto fixo', 'novo', 0),
  ('Leitor EasyCAN', 'novo', 0),
  ('Leitor RFID 125', 'novo', 0),
  ('Leitor RFID 13,56', 'novo', 125),
  ('Leitor RFID 13,56 / 125', 'novo', 0),
  ('Módulo ECO 5', 'novo', 47),
  ('Módulo ECO 5', 'vivo', 11),
  ('Módulo ECO 5', 'claro', 0),
  ('Módulo ECO 5', 'arqia', 0),
  ('Módulo ECO-LIGHT +S', 'novo', 0),
  ('Módulo ECO-LIGHT +S', 'vivo', 0),
  ('Módulo ECO-LIGHT +S', 'claro', 0),
  ('Módulo ECO-LIGHT +S', 'arqia', 0),
  ('Módulo FMB920', 'novo', 0),
  ('Módulo FMB920', 'vivo', 0),
  ('Módulo FMB920', 'claro', 0),
  ('Módulo FMB920', 'arqia', 0),
  ('Módulo FMC 130', 'novo', 1),
  ('Módulo FMC 130', 'vivo', 7),
  ('Módulo FMC 130', 'claro', 0),
  ('Módulo FMC 130', 'arqia', 0),
  ('Módulo FMC 150', 'novo', 25),
  ('Módulo FMC 150', 'vivo', 26),
  ('Módulo FMC 150', 'claro', 2),
  ('Módulo FMC 150', 'arqia', 0),
  ('Módulo FMC 650', 'novo', 50),
  ('Módulo FMC 650', 'vivo', 11),
  ('Módulo FMC 650', 'claro', 19),
  ('Módulo FMC 650', 'arqia', 0),
  ('Módulo Galileo 7x / 10HUB', 'novo', 3),
  ('Módulo Galileo 7x / 10HUB', 'vivo', 5),
  ('Módulo Galileo 7x / 10HUB', 'claro', 8),
  ('Módulo Galileo 7x / 10HUB', 'arqia', 0),
  ('Módulo GF Pro4', 'novo', 28),
  ('Módulo GF Pro4', 'vivo', 0),
  ('Módulo GF Pro4', 'claro', 0),
  ('Módulo GF Pro4', 'arqia', 0),
  ('Módulo HCV5', 'novo', 0),
  ('Módulo HCV5', 'vivo', 0),
  ('Módulo HCV5', 'claro', 0),
  ('Módulo HCV5', 'arqia', 0),
  ('Módulo PRO5 Lite', 'novo', 114),
  ('Módulo PRO5 Lite', 'vivo', 38),
  ('Módulo PRO5 Lite', 'claro', 13),
  ('Módulo PRO5 Lite', 'arqia', 0),
  ('Módulo SUNTECH PLUG PLAY', 'novo', 0),
  ('Módulo TRACE 5', 'novo', 0),
  ('Módulo TRACE 5', 'vivo', 0),
  ('Módulo TRACE 5', 'claro', 0),
  ('Módulo TRACE 5', 'arqia', 0),
  ('Monitor de alarme (SmartWach)', 'novo', 63),
  ('Relé Bloqueio 12 Volts', 'novo', 36),
  ('Relé Bloqueio 24 Volts', 'novo', 29),
  ('Relé Finder', 'novo', 0),
  ('Sensor Betoneira', 'novo', 1),
  ('Sensor de temperatura', 'novo', 0),
  ('Smartlink Carretinha', 'novo', 0),
  ('Carregador Tablet 4 Vias', 'novo', 26),
  ('Carregador Tablet 10 Vias (Roboflex)', 'novo', 11),
  ('Case Tablet 4 pinos', 'novo', 13),
  ('Case Tablet 10 pinos', 'novo', 11),
  ('Case Tablet Tipo C', 'novo', 5),
  ('Suporte Tablet', 'novo', 29),
  ('Suporte Tablet Ventosa', 'novo', 2),
  ('Switch cabo rede Intelbras', 'novo', 0),
  ('Tablet Multilaser', 'novo', 0),
  ('Tablet Samsung', 'novo', 22),
  ('Plug Carregador Tablet 4 pinos', 'novo', 38),
  ('Plug Carregador Tablet 10 pinos', 'novo', 12),
  ('Antena GPS', 'novo', 25),
  ('Antena GSM Macho', 'novo', 136),
  ('Antena GSM Femea', 'novo', 63),
  ('Antena Wifi', 'novo', 64),
  ('Chicote MDVR', 'novo', 12),
  ('Chicote DashCAM', 'novo', 5);

-- ---------------------------------------------------------------- 1. Nomes e itens novos
do $$
declare r record;
begin
  for r in select * from (values
      ('Carregador DC/DC 12V Tablet Roboflex', 'Carregador Tablet 10 Vias (Roboflex)'),
      ('Carregador DC/DC 12V Tablet', 'Carregador Tablet 10 Vias (Roboflex)'),
      ('Suporte Ventosa', 'Suporte Tablet Ventosa'),
      ('Galielo Rotograma falado', 'Galileo Rotograma falado'),
      ('Extensão cameras', 'Extensão cameras MDVR')) as v(velho, novo)
  loop
    if exists (select 1 from produto where nome = r.velho) and not exists (select 1 from produto where lower(nome) = lower(r.novo)) then
      update produto set nome = r.novo where nome = r.velho;
      raise notice 'Renomeado: % -> %', r.velho, r.novo;
    end if;
  end loop;
end $$;

insert into produto (nome, categoria_id)
select 'Carregador Tablet 4 Vias', (select id from categoria where nome = 'Tablets e acessórios')
 where not exists (select 1 from produto where lower(nome) = lower('Carregador Tablet 4 Vias'));

-- chicotes sem categoria vão para a dos chicotes
update produto set categoria_id = (select id from categoria where nome = 'Cabos, chicotes e conexões')
 where categoria_id is null and nome like 'Chicote %';

do $$ declare v text; begin
  select string_agg(distinct p.nome, ', ') into v from _planilha p
   where not exists (select 1 from produto x where x.nome = p.nome);
  if v is not null then raise exception 'Itens da planilha que não existem no catálogo: %', v; end if;
  select string_agg(distinct p.nome, ', ') into v from _planilha p join produto x on x.nome = p.nome
   where p.condicao <> 'novo' and not x.usa_chip;
  if v is not null then raise exception 'Itens com saldo por chip que não usam chip: %', v; end if;
end $$;

-- itens da planilha ficam ativos
update produto set ativo = true where not ativo and nome in (select nome from _planilha);

-- ---------------------------------------------------------------- 2. Fora da planilha: desativa ou exclui
do $$
declare r record; v_exc text; v_des text;
begin
  for r in select id, nome from produto where ativo and nome not in (select nome from _planilha) order by nome loop
    if not exists (select 1 from item_associado where associado_id = r.id) then
      begin
        delete from item_associado where produto_id = r.id;
        delete from produto where id = r.id;
        v_exc := concat_ws(', ', v_exc, r.nome);
        continue;
      exception when foreign_key_violation then
        null;
      end;
    end if;
    update produto set ativo = false where id = r.id;
    v_des := concat_ws(', ', v_des, r.nome);
  end loop;
  raise notice 'Fora da planilha - excluídos: %', coalesce(v_exc, 'nenhum');
  raise notice 'Fora da planilha - desativados: %', coalesce(v_des, 'nenhum');
end $$;

-- ---------------------------------------------------------------- 3. Kit de tablet
delete from item_associado ia using produto t, produto c
 where ia.produto_id = t.id and ia.associado_id = c.id
   and t.nome in ('Tablet Samsung', 'Tablet Multilaser') and c.nome = 'Carregador Tablet 10 Vias (Roboflex)';

insert into item_associado (produto_id, associado_id, quantidade, opcional, grupo)
select p.id, a.id, 1, false, v.grupo
  from (values
    ('Tablet Samsung', 'Suporte Tablet', 'Suporte'), ('Tablet Samsung', 'Suporte Tablet Ventosa', 'Suporte'),
    ('Tablet Samsung', 'Case Tablet 4 pinos', 'Case'), ('Tablet Samsung', 'Case Tablet 10 pinos', 'Case'),
    ('Tablet Samsung', 'Case Tablet Tipo C', 'Case'),
    ('Tablet Multilaser', 'Suporte Tablet', 'Suporte'), ('Tablet Multilaser', 'Suporte Tablet Ventosa', 'Suporte'),
    ('Tablet Multilaser', 'Case Tablet 4 pinos', 'Case'), ('Tablet Multilaser', 'Case Tablet 10 pinos', 'Case'),
    ('Tablet Multilaser', 'Case Tablet Tipo C', 'Case'),
    ('Case Tablet 4 pinos', 'Plug Carregador Tablet 4 pinos', null), ('Case Tablet 4 pinos', 'Carregador Tablet 4 Vias', null),
    ('Case Tablet 10 pinos', 'Plug Carregador Tablet 10 pinos', null),
    ('Case Tablet 10 pinos', 'Carregador Tablet 10 Vias (Roboflex)', null)
  ) as v(prod, assoc, grupo)
  join produto p on p.nome = v.prod
  join produto a on a.nome = v.assoc
on conflict (produto_id, associado_id) do update set quantidade = 1, opcional = false, grupo = excluded.grupo;

delete from item_associado ia using produto c where ia.produto_id = c.id and c.nome = 'Case Tablet Tipo C';

-- ---------------------------------------------------------------- 4. Saldo livre de Nova Lima = planilha
do $$
declare v_nl integer; v_adm uuid; v_mov bigint; v_n integer;
begin
  select id into v_nl from local where nome = 'Nova Lima' and tipo = 'estoque';
  if v_nl is null then raise exception 'Estoque Nova Lima não encontrado'; end if;
  select id into v_adm from usuario where perfil = 'admin' and ativo order by criado_em limit 1;

  create temp table _dif on commit drop as
  with alvo as (
    -- planilha; condições de chip que a planilha não lista (ex.: MDVR Arqia) ficam 0
    select x.id as produto_id, p.condicao, p.qtd from _planilha p join produto x on x.nome = p.nome
    union all
    select x.id, c.condicao, 0 from produto x cross join (values ('novo'), ('claro'), ('vivo'), ('arqia')) c(condicao)
     where x.usa_chip and x.nome in (select nome from _planilha)
       and not exists (select 1 from _planilha p where p.nome = x.nome and p.condicao = c.condicao)
  ), atual as (
    select e.produto_id, e.condicao::text as condicao, sum(e.delta) as qtd
      from efeito_estoque e where e.local_id = v_nl and e.reservado_unidade_id is null group by 1, 2
  )
  select a.produto_id, a.condicao, a.qtd - coalesce(t.qtd, 0) as delta
    from alvo a left join atual t on t.produto_id = a.produto_id and t.condicao = a.condicao
   where a.qtd - coalesce(t.qtd, 0) <> 0;

  select count(*) into v_n from _dif;
  if v_n = 0 then raise notice 'Saldo de Nova Lima já igual à planilha: nada gravado'; return; end if;
  if v_adm is null then
    raise notice 'Nenhum administrador cadastrado: saldo da planilha NÃO gravado (% linhas). Rode este arquivo de novo depois de criar o administrador.', v_n;
    return;
  end if;

  insert into movimentacao (tipo, status, data, local_destino_id, observacao, criado_por)
  values ('AJUSTE', 'registrado', fn_hoje(), v_nl, 'Inventário oficial (planilha 11/2026)', v_adm)
  returning id into v_mov;
  insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade)
  select v_mov, produto_id, condicao::condicao_item, delta from _dif;
  perform fn_verificar_saldo(array[v_nl]);
  raise notice 'Ajuste % gravado em Nova Lima: % linhas', v_mov, v_n;
end $$;



-- ============================================================ Solicitações v2 (atualizar_solicitacoes_v2.sql)
-- Solicitações v2: só 2 tipos novos na criação (envio_dispositivo e separacao_retirada), prazo, SLA,
-- dados de envio, técnico da retirada, chip obrigatório em item com chip; marca do kit de tablet.
-- Rode uma vez depois de atualizar_planilha_oficial.sql. Idempotente.
-- Os tipos antigos (enviar_cliente, enviar_dedicado, retirar_dedicado) ficam no banco por causa do histórico:
-- não são mais criados, mas as abertas continuam sendo aceitas, atendidas e canceladas como antes.

-- ---------------------------------------------------------------- 1. Tabelas
alter table solicitacao drop constraint if exists solicitacao_tipo_valido;
alter table solicitacao add constraint solicitacao_tipo_valido
  check (tipo in ('transferencia', 'enviar_cliente', 'enviar_dedicado', 'retirar_dedicado', 'legado',
                  'envio_dispositivo', 'separacao_retirada'));

alter table solicitacao add column if not exists prazo                 date;
alter table solicitacao add column if not exists sla_dias              integer;
alter table solicitacao add column if not exists sla_data              date;
alter table solicitacao add column if not exists endereco_indefinido   boolean;
alter table solicitacao add column if not exists envio_remetente       text;
alter table solicitacao add column if not exists envio_cep             text;
alter table solicitacao add column if not exists envio_rua             text;
alter table solicitacao add column if not exists envio_numero          text;
alter table solicitacao add column if not exists envio_complemento     text;
alter table solicitacao add column if not exists envio_bairro          text;
alter table solicitacao add column if not exists envio_cidade          text;
alter table solicitacao add column if not exists envio_uf              text;
alter table solicitacao add column if not exists retirada_tecnico_id   integer references tecnico(id);
alter table solicitacao add column if not exists retirada_tecnico_nome text;

-- Kit com escolha obrigatória em cada grupo (sem "Kit completo" na tela): os tablets.
alter table produto add column if not exists kit_escolha_obrigatoria boolean not null default false;
update produto set kit_escolha_obrigatoria = true
 where nome in ('Tablet Samsung', 'Tablet Multilaser') and not kit_escolha_obrigatoria;

-- ---------------------------------------------------------------- 2. SLA
-- n dias úteis (seg a sex, sem feriados) depois de p_data.
create or replace function public.fn_somar_dias_uteis(p_data date, p_n integer) returns date
language plpgsql immutable set search_path = public as $$
declare d date := p_data; i integer := 0;
begin
  while i < p_n loop
    d := d + 1;
    if extract(isodow from d) < 6 then i := i + 1; end if;
  end loop;
  return d;
end $$;

-- SLA pela soma das quantidades (periféricos do kit inclusos): até 20 itens 1 dia útil, acima 2.
create or replace function public.calcular_sla(p_total integer) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object('sla_dias', n, 'sla_data', fn_somar_dias_uteis(fn_hoje(), n))
    from (select case when coalesce(p_total, 0) > 20 then 2 else 1 end as n) x
$$;

-- ---------------------------------------------------------------- 3. criar_solicitacao
-- p: {tipo: envio_dispositivo | separacao_retirada, origem_id, unidade_id, finalidade, chamado_url?, observacao?,
--     prazo (YYYY-MM-DD, de hoje em diante), itens:[{produto_id, quantidade, condicao (obrigatória se usa chip)}],
--     envio_dispositivo:  endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero,
--                         envio_complemento, envio_bairro, envio_cidade, envio_uf
--     separacao_retirada: retirada_tecnico_id (tecnico.id) ou retirada_tecnico_nome (sem cadastro)}
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer := nullif(p->>'origem_id','')::int; v_id bigint; v_v text;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
  v_prazo date; v_total integer; v_sla jsonb;
  v_indef boolean := coalesce(nullif(p->>'endereco_indefinido','')::boolean, false);
  v_tec integer := nullif(p->>'retirada_tecnico_id','')::int;
  v_tec_nome text := nullif(btrim(p->>'retirada_tecnico_nome'), '');
begin
  if fn_perfil() is null or fn_perfil()::text not in ('agendamento','admin') then
    raise exception 'Só o agendamento e o administrador criam solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  if v_tipo is null or v_tipo not in ('envio_dispositivo','separacao_retirada') then
    raise exception 'Tipo de solicitação inválido: use envio_dispositivo ou separacao_retirada';
  end if;
  if v_un is null or not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;
  if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
    raise exception 'Informe o estoque de onde sai';
  end if;
  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;
  if v_chamado is not null and v_chamado !~* '^https?://' then
    raise exception 'O link do chamado deve começar com http:// ou https://';
  end if;
  if v_n = 0 then raise exception 'Informe ao menos um item'; end if;

  begin
    v_prazo := nullif(p->>'prazo','')::date;
  exception when others then raise exception 'Prazo inválido';
  end;
  if v_prazo is null then raise exception 'Informe o prazo'; end if;
  if v_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;

  if v_tipo = 'envio_dispositivo' then
    if not v_indef then
      select string_agg(r, ', ') into v_v from (values
        ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
        ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
       where nullif(btrim(p->>c.k), '') is null;
      if v_v is not null then
        raise exception 'Preencha os dados de envio (%) ou marque "Endereço ainda não definido"', v_v;
      end if;
    end if;
    v_tec := null; v_tec_nome := null;
  else
    v_indef := null;
    if v_tec is not null then
      if not exists (select 1 from tecnico where id = v_tec and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = v_tec and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_tec_nome := null;
    elsif v_tec_nome is null then
      raise exception 'Informe o técnico que vai retirar (ou o nome do técnico sem cadastro)';
    end if;
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                           endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                           envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome)
  select v_tipo, auth.uid(), v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
         case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
         case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
         case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
         case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
         v_tec, v_tec_nome
    from (select v_tipo = 'envio_dispositivo' as e) x
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);

  select string_agg(distinct pr.nome, ', ') into v_v
    from solicitacao_item i join produto pr on pr.id = i.produto_id
   where i.solicitacao_id = v_id and pr.usa_chip and i.condicao is null;
  if v_v is not null then raise exception 'Escolha o chip de: %', v_v; end if;

  select sum(quantidade) into v_total from solicitacao_item where solicitacao_id = v_id;
  v_sla := calcular_sla(v_total);
  update solicitacao set sla_dias = (v_sla->>'sla_dias')::int, sla_data = (v_sla->>'sla_data')::date where id = v_id;
  return v_id;
end $$;

-- ---------------------------------------------------------------- 4. atender_solicitacao
-- envio_dispositivo:  {data, modo_envio, tecnico_id?, codigo_rastreio?, observacao?, chips?} -> SAIDA_CLIENTE
-- separacao_retirada: {data?, observacao?, chips?} -> técnico cadastrado: ENVIO_TECNICO para o carro dele;
--                     sem cadastro: SAIDA_CLIENTE para a unidade, modo retirada, com o nome na observação.
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  if s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id;
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id;

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'retirada',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'modo_envio', 'retirada', 'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || s.retirada_tecnico_nome || ' (técnico sem cadastro)', s.observacao, v_obs),
        'itens', v_itens));

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'modo_envio', p->>'modo_envio', 'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Permissões
revoke execute on function public.fn_somar_dias_uteis(date, integer), public.calcular_sla(integer) from public, anon;
grant execute on function public.fn_somar_dias_uteis(date, integer), public.calcular_sla(integer),
  public.criar_solicitacao(jsonb), public.atender_solicitacao(bigint, jsonb) to authenticated;



-- ============================================================ Solicitações: fluxo de compra (atualizar_solicitacoes_compra.sql)
-- Solicitações: item sem estoque vai para o fluxo de compra.
-- Rode uma vez depois de atualizar_solicitacoes_v2.sql. Idempotente.
--  - criar_solicitacao não recusa por falta de saldo; a solicitação nasce marcada (em_compra_na_criacao).
--  - Envio de dispositivo e separação para retirada ficam "em compra" enquanto faltar saldo LIVRE na origem
--    (calculado na hora: view solicitacao_acoes.em_compra / itens_faltando, situacao = 'em_compra').
--  - aceitar_solicitacao recusa enquanto faltar; quando o saldo chega (compra, entrada, ajuste...) volta a aceitar.
--  - atender_solicitacao continua validando o saldo como antes.

alter table solicitacao add column if not exists em_compra_na_criacao boolean not null default false;

-- Itens que faltam no estoque livre da origem: [{produto_id, nome, condicao, pedido, livre, falta}].
-- Só para envio_dispositivo e separacao_retirada ainda abertos; nos outros casos, [].
-- Linha sem chip definido (condicao nula) conta contra o livre de todas as condições do item.
create or replace function public.fn_itens_faltando(s solicitacao) returns jsonb
language sql stable security definer set search_path = public as $$
  with ped as (
    select produto_id, condicao::text as condicao, sum(quantidade) as q
      from solicitacao_item where solicitacao_id = s.id and reservado_unidade_id is null
     group by 1, 2
  ), liv as (
    select p.produto_id, p.condicao, p.q,
           coalesce((select sum(e.delta) from efeito_estoque e
                      where e.local_id = s.origem_id and e.produto_id = p.produto_id and e.reservado_unidade_id is null
                        and (p.condicao is null or e.condicao::text = p.condicao)), 0) as livre
      from ped p
  )
  select coalesce(jsonb_agg(jsonb_build_object('produto_id', l.produto_id, 'nome', pr.nome, 'condicao', l.condicao,
                                               'pedido', l.q, 'livre', greatest(l.livre, 0), 'falta', l.q - greatest(l.livre, 0))
                            order by pr.nome, l.condicao), '[]'::jsonb)
    from liv l join produto pr on pr.id = l.produto_id
   where s.tipo in ('envio_dispositivo','separacao_retirada') and s.status::text = 'aberta'
     and s.origem_id is not null and l.livre < l.q
$$;

-- Marca na criação (as linhas entram depois da solicitação, dentro de criar_solicitacao).
create or replace function public.fn_marcar_em_compra() returns trigger
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = new.solicitacao_id;
  if s.tipo in ('envio_dispositivo','separacao_retirada') and s.status::text = 'aberta' then
    update solicitacao set em_compra_na_criacao = (fn_itens_faltando(s) <> '[]'::jsonb) where id = s.id;
  end if;
  return null;
end $$;
drop trigger if exists solicitacao_item_em_compra on solicitacao_item;
create trigger solicitacao_item_em_compra after insert on solicitacao_item
  for each row execute function fn_marcar_em_compra();

-- Aceitar (enviar para preparação): recusa enquanto faltar saldo.
create or replace function public.aceitar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer;
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador aceitam solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aberta' then raise exception 'Só dá para aceitar solicitação aberta'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  if fn_itens_faltando(s) <> '[]'::jsonb then
    raise exception 'Item sem estoque: aguardando compra';
  end if;
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day' where id = p_id;
end $$;

-- View da tela: + em_compra e itens_faltando (colunas novas no fim); situacao 'em_compra' enquanto faltar.
create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s)) and fn_itens_faltando(s) = '[]'::jsonb) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_marcar_em_compra() from public, anon, authenticated;
revoke execute on function public.fn_itens_faltando(solicitacao) from public, anon;
grant execute on function public.fn_itens_faltando(solicitacao), public.aceitar_solicitacao(bigint) to authenticated;



-- ============================================================ Responsável da solicitação (atualizar_responsavel.sql)
-- Solicitação: responsável. Quem aceita vira o responsável; o administrador pode trocar (definir_responsavel).
-- Rode uma vez depois de atualizar_solicitacoes_compra.sql. Idempotente.
-- As já aceitas antes deste arquivo ficam sem responsável: o banco não guardava quem aceitou.

alter table solicitacao add column if not exists responsavel_id uuid references usuario(id);

-- Nome do usuário para a view (quem vê a solicitação nem sempre pode ler a tabela usuario).
create or replace function public.fn_nome_usuario(p_id uuid) returns text
language sql stable security definer set search_path = public as $$
  select nome from usuario where id = p_id
$$;

-- Aceitar: igual à de atualizar_solicitacoes_compra.sql, mais o responsável = quem aceitou.
create or replace function public.aceitar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer;
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador aceitam solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aberta' then raise exception 'Só dá para aceitar solicitação aberta'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  if fn_itens_faltando(s) <> '[]'::jsonb then
    raise exception 'Item sem estoque: aguardando compra';
  end if;
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day', responsavel_id = auth.uid()
   where id = p_id;
end $$;

-- Troca o responsável (só administrador). Usuário ativo e que não seja técnico; solicitação aberta ou em produção.
-- Fica na auditoria (tabela solicitacao, ação RESPONSAVEL).
create or replace function public.definir_responsavel(p_solicitacao bigint, p_usuario uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text <> 'admin' then
    raise exception 'Só o administrador troca o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text = 'tecnico' then raise exception 'Técnico não pode ser responsável pela solicitação'; end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $$;

-- View da tela: + responsavel_id e responsavel_nome (no fim).
create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s)) and fn_itens_faltando(s) = '[]'::jsonb) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_nome_usuario(uuid), public.definir_responsavel(bigint, uuid) from public, anon;
grant execute on function public.fn_nome_usuario(uuid), public.definir_responsavel(bigint, uuid),
  public.aceitar_solicitacao(bigint) to authenticated;



-- ============================================================ Ajustes 4 (atualizar_ajustes4.sql)
-- Ajustes 4: finalizado por / cancelado por na solicitação; fim do fluxo de transferência no app.
-- Rode uma vez depois de atualizar_responsavel.sql. Idempotente.
--  - solicitacao ganha finalizado_por/finalizado_em (ao atender) e cancelado_por/cancelado_em (ao cancelar),
--    gravados por trigger em qualquer caminho que mude o status.
--  - criar_pedido_transferencia e registrar_transferencia deixam de ser liberadas para usuário logado.
--    As funções ficam (o histórico continua legível); transferências em trânsito e pedidos abertos NÃO são
--    apagados: o arquivo só mostra a contagem (NOTICE). Elas ainda podem ser confirmadas/atendidas/canceladas.

do $$ declare v_tr integer; v_ped integer; begin
  select count(*) into v_tr from movimentacao where tipo = 'TRANSFERENCIA' and status::text = 'em_transito';
  select count(*) into v_ped from solicitacao where tipo = 'transferencia' and status::text in ('aberta','em_producao');
  raise notice 'Transferências em trânsito: %; pedidos de transferência abertos: % (nada foi apagado)', v_tr, v_ped;
end $$;

alter table solicitacao add column if not exists finalizado_por uuid references usuario(id);
alter table solicitacao add column if not exists finalizado_em  timestamptz;
alter table solicitacao add column if not exists cancelado_por  uuid references usuario(id);
alter table solicitacao add column if not exists cancelado_em   timestamptz;

create or replace function public.fn_solicitacao_encerrada() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from old.status then
    if new.status::text = 'atendida' then
      new.finalizado_por := coalesce(new.finalizado_por, auth.uid()); new.finalizado_em := coalesce(new.finalizado_em, now());
    elsif new.status::text = 'cancelada' then
      new.cancelado_por := coalesce(new.cancelado_por, auth.uid()); new.cancelado_em := coalesce(new.cancelado_em, now());
    end if;
  end if;
  return new;
end $$;
drop trigger if exists solicitacao_encerrada on solicitacao;
create trigger solicitacao_encerrada before update of status on solicitacao
  for each row execute function fn_solicitacao_encerrada();

-- View da tela: + finalizado/cancelado por (nomes), movimentacao_id e chamado_url (no fim).
create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s)) and fn_itens_faltando(s) = '[]'::jsonb) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

-- Transferência sai do app.
revoke execute on function public.fn_solicitacao_encerrada() from public, anon, authenticated;
do $$ begin
  if to_regprocedure('public.criar_pedido_transferencia(jsonb)') is not null then
    revoke execute on function public.criar_pedido_transferencia(jsonb) from public, anon, authenticated;
  end if;
  if to_regprocedure('public.registrar_transferencia(jsonb)') is not null then
    revoke execute on function public.registrar_transferencia(jsonb) from public, anon, authenticated;
  end if;
end $$;



-- ============================================================ Histórico (atualizar_historico.sql)
-- Histórico: aceito_em/aceito_por na solicitação, view operacao_linha_tempo (trajeto da operação) e índices por data.
-- Rode uma vez depois de atualizar_ajustes4.sql. Idempotente.

-- ---------------------------------------------------------------- 1. Aceito em / aceito por
alter table solicitacao add column if not exists aceito_em  timestamptz;
alter table solicitacao add column if not exists aceito_por uuid references usuario(id);

-- O trigger de encerramento passa a gravar também o aceite (status -> em_producao).
create or replace function public.fn_solicitacao_encerrada() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from old.status then
    if new.status::text = 'em_producao' then
      new.aceito_por := coalesce(new.aceito_por, auth.uid()); new.aceito_em := coalesce(new.aceito_em, now());
    elsif new.status::text = 'atendida' then
      new.finalizado_por := coalesce(new.finalizado_por, auth.uid()); new.finalizado_em := coalesce(new.finalizado_em, now());
    elsif new.status::text = 'cancelada' then
      new.cancelado_por := coalesce(new.cancelado_por, auth.uid()); new.cancelado_em := coalesce(new.cancelado_em, now());
    end if;
  end if;
  return new;
end $$;

-- Antigas já aceitas: o aceite gravava prazo_producao = momento do aceite + 1 dia. Quem aceitou: o primeiro
-- "antes" da troca de responsável na auditoria; sem troca, o responsável atual. Sem dado, fica nulo.
update solicitacao s set aceito_em = s.prazo_producao - interval '1 day'
 where s.aceito_em is null and s.prazo_producao is not null and s.status::text in ('em_producao','atendida');
update solicitacao s set aceito_por = coalesce(
         (select nullif(a.antes->>'responsavel_id','')::uuid from auditoria a
           where a.tabela = 'solicitacao' and a.registro_id = s.id::text and a.acao = 'RESPONSAVEL' order by a.em, a.id limit 1),
         s.responsavel_id)
 where s.aceito_por is null and s.aceito_em is not null;

-- ---------------------------------------------------------------- 2. Índices por data
create index if not exists movimentacao_data_idx      on movimentacao (data);
create index if not exists movimentacao_criado_em_idx on movimentacao (criado_em);
create index if not exists solicitacao_criado_em_idx  on solicitacao (criado_em);
create index if not exists solicitacao_movimentacao_idx on solicitacao (movimentacao_id);
create index if not exists auditoria_registro_idx     on auditoria (tabela, registro_id);

-- ---------------------------------------------------------------- 3. Linha do tempo
-- Trocas de responsável (a auditoria só o administrador lê; a view chama isto só para solicitações visíveis).
create or replace function public.fn_trocas_responsavel(p_sol bigint)
returns table (quando timestamptz, usuario_id uuid, antes uuid, depois uuid)
language sql stable security definer set search_path = public as $$
  select a.em, a.usuario_id, nullif(a.antes->>'responsavel_id','')::uuid, nullif(a.depois->>'responsavel_id','')::uuid
    from auditoria a where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao = 'RESPONSAVEL'
$$;

create or replace function public.fn_rotulo_tipo_solicitacao(p text) returns text
language sql immutable set search_path = public as $$
  select case p when 'envio_dispositivo' then 'Envio de dispositivo' when 'separacao_retirada' then 'Separação para retirada'
                when 'enviar_cliente' then 'Enviar ao cliente' when 'enviar_dedicado' then 'Enviar dedicado'
                when 'retirar_dedicado' then 'Retirar dedicado' when 'transferencia' then 'Pedido de transferência'
                else 'Solicitação' end
$$;

create or replace function public.fn_rotulo_movimento(p_tipo text, p_envio_tecnico boolean) returns text
language sql immutable set search_path = public as $$
  select case when p_tipo = 'TRANSFERENCIA' and p_envio_tecnico then 'Envio para estoque técnico'
              else case p_tipo when 'ENTRADA_COMPRA' then 'Entrada (compra)' when 'DEVOLUCAO_CLIENTE' then 'Devolução de cliente'
                                when 'SAIDA_CLIENTE' then 'Saída para cliente' when 'TRANSFERENCIA' then 'Transferência'
                                when 'CONSUMO_INTERNO' then 'Consumo interno' when 'DESCARTE' then 'Descarte'
                                when 'AJUSTE' then 'Ajuste de inventário' when 'TROCA_CHIP' then 'Troca de chip' else p_tipo end end
$$;

-- Uma linha por evento. Ordene por quando, ordem.
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?'), null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id)),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id)
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null
    from solicitacao s where s.finalizado_em is not null
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

-- ---------------------------------------------------------------- 4. solicitacao_acoes: + aceite, SLA, unidade, criação (no fim)
create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s)) and fn_itens_faltando(s) = '[]'::jsonb) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

-- ---------------------------------------------------------------- Permissões
revoke execute on function public.fn_trocas_responsavel(bigint), public.fn_rotulo_tipo_solicitacao(text),
  public.fn_rotulo_movimento(text, boolean) from public, anon;
grant execute on function public.fn_trocas_responsavel(bigint), public.fn_rotulo_tipo_solicitacao(text),
  public.fn_rotulo_movimento(text, boolean) to authenticated;



-- ============================================================ Ajustes 5 (atualizar_ajustes5.sql)
-- Ajustes 5: modo de envio só Correios ou Retirada pelo técnico; estoque único (SBC sai se estiver zerado);
-- encerrar envio de dispositivo exige código de rastreio e endereço.
-- Rode uma vez depois de atualizar_historico.sql. Idempotente.

-- ---------------------------------------------------------------- 1. Modo de envio
-- O enum continua com os valores antigos (histórico). Movimento novo só aceita correios ou tecnico
-- ("Retirada pelo técnico"). Exceção interna: a separação para técnico sem cadastro grava 'retirada'
-- (atender_solicitacao marca a transação com estoque.modo_interno = 'on').
create or replace function public.fn_validar_modo_envio() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.modo_envio is not null and new.modo_envio::text not in ('correios','tecnico')
     and coalesce(current_setting('estoque.modo_interno', true), '') <> 'on' then
    raise exception 'Modo de envio inválido: use Correios ou Retirada pelo técnico';
  end if;
  return new;
end $$;
drop trigger if exists movimentacao_modo_envio on movimentacao;
create trigger movimentacao_modo_envio before insert on movimentacao
  for each row execute function fn_validar_modo_envio();

-- ---------------------------------------------------------------- 2. Estoque único: São Bernardo
do $$
declare
  v_sbc integer; v_nl integer; v_livre bigint; v_ded bigint; v_usu text; v_base text; v_sol integer; v_tr integer;
begin
  select id into v_sbc from local where tipo = 'estoque' and nome like 'São Bernardo%' order by id limit 1;
  select id into v_nl  from local where tipo = 'estoque' and nome = 'Nova Lima';
  if v_sbc is null then raise notice 'SBC: não encontrado'; return; end if;

  select coalesce(sum(delta) filter (where reservado_unidade_id is null), 0),
         coalesce(sum(delta) filter (where reservado_unidade_id is not null), 0)
    into v_livre, v_ded from efeito_estoque where local_id = v_sbc;
  select string_agg(u.nome, ', ' order by u.nome) into v_usu
    from usuario_local ul join usuario u on u.id = ul.usuario_id where ul.local_id = v_sbc;
  select string_agg(nome, ', ' order by nome) into v_base from local where base_id = v_sbc;
  select count(*) into v_sol from solicitacao
   where status::text in ('aberta','em_producao') and (origem_id = v_sbc or destino_id = v_sbc);
  select count(*) into v_tr from movimentacao
   where status::text = 'em_transito' and (local_origem_id = v_sbc or local_destino_id = v_sbc);

  raise notice 'SBC: saldo livre %, dedicado %; usuários com estoque SBC: %; carros com base SBC: %; solicitações abertas com SBC: %; transferências em trânsito com SBC: %',
    v_livre, v_ded, coalesce(v_usu, 'nenhum'), coalesce(v_base, 'nenhum'), v_sol, v_tr;

  if v_livre <> 0 or v_ded <> 0 or v_sol > 0 or v_tr > 0 then
    raise notice 'SBC NÃO foi desativado (tem saldo ou pendência): decidir antes de rodar de novo';
    return;
  end if;
  if v_nl is null then raise exception 'Estoque Nova Lima não encontrado'; end if;

  insert into usuario_local (usuario_id, local_id)
  select ul.usuario_id, v_nl from usuario_local ul
   where ul.local_id = v_sbc
     and not exists (select 1 from usuario_local x where x.usuario_id = ul.usuario_id and x.local_id = v_nl);
  delete from usuario_local where local_id = v_sbc;
  update local set base_id = v_nl where base_id = v_sbc;
  update local set ativo = false where id = v_sbc and ativo;
  raise notice 'SBC desativado; usuários e carros passaram para Nova Lima';
end $$;

-- ---------------------------------------------------------------- 3. atender_solicitacao
-- envio_dispositivo:  {codigo_rastreio (obrigatório), modo_envio? (padrão correios), tecnico_id?, data?, observacao?, chips?,
--                      e, se a solicitação está com endereço indefinido: envio_remetente, envio_cep, envio_rua,
--                      envio_numero, envio_complemento?, envio_bairro?, envio_cidade, envio_uf} -> SAIDA_CLIENTE
-- separacao_retirada: {data?, observacao?, chips?} -> cadastrado: ENVIO_TECNICO (modo tecnico) para o carro;
--                     sem cadastro: SAIDA_CLIENTE (modo retirada, interno) com o nome na observação.
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb; v_falta text;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
  v_rastreio text := nullif(btrim(p->>'codigo_rastreio'), '');
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  if s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  -- Envio de dispositivo: rastreio e endereço completos para encerrar.
  if s.tipo = 'envio_dispositivo' then
    if v_rastreio is null then raise exception 'Informe o código de rastreio'; end if;
    if coalesce(s.endereco_indefinido, false) then
      update solicitacao set
        endereco_indefinido = false,
        envio_remetente = nullif(btrim(p->>'envio_remetente'), ''), envio_cep = nullif(btrim(p->>'envio_cep'), ''),
        envio_rua = nullif(btrim(p->>'envio_rua'), ''), envio_numero = nullif(btrim(p->>'envio_numero'), ''),
        envio_complemento = nullif(btrim(p->>'envio_complemento'), ''), envio_bairro = nullif(btrim(p->>'envio_bairro'), ''),
        envio_cidade = nullif(btrim(p->>'envio_cidade'), ''), envio_uf = upper(nullif(btrim(p->>'envio_uf'), ''))
       where id = p_id
      returning * into s;
    end if;
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', s.envio_remetente), ('CEP', s.envio_cep), ('rua', s.envio_rua), ('número', s.envio_numero),
      ('cidade', s.envio_cidade), ('UF', s.envio_uf)) as c(r, v)
     where c.v is null;
    if v_falta is not null then raise exception 'Preencha o endereço de entrega (%) para encerrar o envio', v_falta; end if;
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id;
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id;

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'tecnico',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      perform set_config('estoque.modo_interno', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'modo_envio', 'retirada', 'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || s.retirada_tecnico_nome || ' (técnico sem cadastro)', s.observacao, v_obs),
        'itens', v_itens));
      perform set_config('estoque.modo_interno', '', true);

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'modo_envio', case when s.tipo = 'envio_dispositivo' then coalesce(nullif(p->>'modo_envio',''), 'correios') else p->>'modo_envio' end,
        'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- 4. Views: + codigo_rastreio (no fim)
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?'), null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id)),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s)) and fn_itens_faltando(s) = '[]'::jsonb) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_validar_modo_envio() from public, anon, authenticated;
grant execute on function public.atender_solicitacao(bigint, jsonb) to authenticated;



-- ============================================================ Ajustes 6 (atualizar_ajustes6.sql)
-- Ajustes 6: técnico não cadastrado (nome opcional) e cliente avulso (só o nome, sem cadastro).
-- Rode uma vez depois de atualizar_ajustes5.sql. Idempotente.
--  - movimentacao: cliente_avulso, tecnico_nao_cadastrado, tecnico_nome. solicitacao: cliente_avulso, tecnico_nao_cadastrado.
--  - Saída/devolução com "Retirada pelo técnico" aceita tecnico_nao_cadastrado=true sem tecnico_id (nome opcional).
--    O envio para estoque técnico continua exigindo um técnico cadastrado.
--  - Saída/devolução e solicitação aceitam unidade_id nulo com cliente_avulso; dedicado nunca é de cliente avulso.

alter table movimentacao add column if not exists cliente_avulso text;
alter table movimentacao add column if not exists tecnico_nao_cadastrado boolean not null default false;
alter table movimentacao add column if not exists tecnico_nome text;
alter table solicitacao  add column if not exists cliente_avulso text;
alter table solicitacao  add column if not exists tecnico_nao_cadastrado boolean not null default false;
-- Saída/devolução: unidade OU cliente avulso (troca o check antigo "unidade_id is not null", qualquer que seja o nome).
do $$ declare r record; begin
  for r in select conname from pg_constraint
            where conrelid = 'movimentacao'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) like '%SAIDA_CLIENTE%' and pg_get_constraintdef(oid) like '%unidade_id IS NOT NULL%'
              and conname <> 'movimentacao_cliente_ou_avulso'
  loop
    execute format('alter table movimentacao drop constraint %I', r.conname);
  end loop;
end $$;
alter table movimentacao drop constraint if exists movimentacao_cliente_ou_avulso;
alter table movimentacao add constraint movimentacao_cliente_ou_avulso
  check (tipo not in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') or unidade_id is not null or nullif(btrim(cliente_avulso), '') is not null);
-- Separações antigas para técnico sem cadastro (só com o nome).
update solicitacao set tecnico_nao_cadastrado = true
 where tipo = 'separacao_retirada' and retirada_tecnico_id is null and not tecnico_nao_cadastrado;

-- ---------------------------------------------------------------- registrar_movimentacao
create or replace function public.registrar_movimentacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_envio boolean := (p->>'tipo') = 'ENVIO_TECNICO';
  v_tipo tipo_movimento := case when (p->>'tipo') = 'ENVIO_TECNICO' then 'TRANSFERENCIA' else (p->>'tipo') end::tipo_movimento;
  v_local integer := (p->>'local_id')::int;
  v_perfil perfil_acesso := fn_perfil();
  v_id bigint;
  v_entrada boolean := v_tipo in ('ENTRADA_COMPRA','DEVOLUCAO_CLIENTE');
  v_modo modo_envio := nullif(p->>'modo_envio','')::modo_envio;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
  v_interno boolean := coalesce(current_setting('estoque.retirar_dedicado', true), '') = 'on';
  v_dest integer;
  v_data date;
  v_avulso text := nullif(btrim(p->>'cliente_avulso'), '');
  v_tec_nc boolean := coalesce(nullif(p->>'tecnico_nao_cadastrado','')::boolean, false);
  v_tec_nome text := nullif(btrim(p->>'tecnico_nome'), '');
begin
  if v_perfil is null then raise exception 'Usuário sem acesso' using errcode = '42501'; end if;
  if v_tipo = 'TRANSFERENCIA' and not v_envio then raise exception 'Use registrar_transferencia' ; end if;
  if v_local is null then raise exception 'Informe o local'; end if;
  if not fn_pode_operar_local(v_local) then
    raise exception 'Sem permissão para movimentar este local' using errcode = '42501';
  end if;
  if v_perfil = 'tecnico' and v_tipo <> 'SAIDA_CLIENTE' then
    raise exception 'Técnico só pode registrar saída para cliente' using errcode = '42501';
  end if;

  -- ------------------------------------------------ Envio para estoque técnico
  if v_envio then
    if not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'O envio para estoque técnico sai de um estoque fixo';
    end if;
    if v_tec is null then raise exception 'Informe o técnico que recebe'; end if;
    select l.id into v_dest from local l where l.tecnico_id = v_tec and l.tipo = 'tecnico' order by l.id limit 1;
    if v_dest is null then raise exception 'Este técnico não tem estoque (carro) cadastrado'; end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    v_data := fn_data_movimento(p->>'data');

    perform fn_travar_locais(array[v_local, v_dest]);

    insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, chamado_url, observacao,
                              modo_envio, tecnico_id, recebido_em, recebido_por, criado_por)
    values ('TRANSFERENCIA', 'recebido', v_data, v_local, v_dest, nullif(p->>'chamado_url',''),
            nullif(p->>'observacao',''), v_modo, v_tec, now(), auth.uid(), auth.uid())
    returning id into v_id;

    perform fn_gravar_itens(v_id, p->'itens');

    if exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
      raise exception 'Item dedicado só nasce por transferência recebida (Dedicado para), ajuste de inventário ou atendimento de Retirar dedicado';
    end if;
    if exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
      raise exception 'Quantidade deve ser maior que zero';
    end if;

    perform fn_verificar_saldo(array[v_local]);
    perform fn_verificar_dedicado_inteiro(v_id);
    return v_id;
  end if;

  -- ------------------------------------------------ Demais tipos
  -- Cliente avulso (não cadastrado): só nome, sem unidade. Com unidade, a unidade vale.
  if v_tipo not in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') or nullif(p->>'unidade_id','') is not null then v_avulso := null; end if;
  if v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') and nullif(p->>'unidade_id','') is null and v_avulso is null then
    raise exception 'Informe o cliente/unidade';
  end if;
  if v_tipo = 'AJUSTE' and nullif(p->>'observacao','') is null then
    raise exception 'Ajuste exige justificativa';
  end if;
  if v_tipo = 'DESCARTE' and nullif(btrim(p->>'observacao'),'') is null then
    raise exception 'Descarte exige justificativa';
  end if;
  v_data := fn_data_movimento(p->>'data');

  if v_tipo = 'SAIDA_CLIENTE' then
    if v_perfil = 'tecnico' then
      v_modo := 'tecnico';
      v_tec := fn_tecnico_atual();   -- o técnico do login (ou o simulado pelo administrador)
    end if;
    if v_modo is null then raise exception 'Informe o modo de envio'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    if v_modo = 'tecnico' and v_tec is null and not v_tec_nc then
      raise exception 'Informe o técnico que leva o material (ou marque Técnico não cadastrado)';
    end if;
    if v_modo <> 'tecnico' then v_tec := null; end if;
  elsif v_tipo = 'DEVOLUCAO_CLIENTE' and not v_interno then
    if v_modo is null then raise exception 'Informe o modo de envio do recebimento'; end if;
    if v_modo = 'sedex' then raise exception 'Sedex não é mais um meio de envio: use Correios'; end if;
    if v_modo = 'tecnico' and v_tec is null and not v_tec_nc then
      raise exception 'Informe o técnico que entregou o material (ou marque Técnico não cadastrado)';
    end if;
    if v_modo <> 'tecnico' then v_tec := null; end if;
  else
    v_modo := null; v_tec := null;
  end if;

  -- Técnico não cadastrado só na Retirada pelo técnico, sem técnico escolhido.
  if v_modo is distinct from 'tecnico' or v_tec is not null then v_tec_nc := false; end if;
  if not v_tec_nc then v_tec_nome := null; end if;

  perform fn_travar_locais(array[v_local]);

  insert into movimentacao (tipo, status, data, local_origem_id, local_destino_id, unidade_id,
                            numero_nf, finalidade, chamado_url, observacao, modo_envio, codigo_rastreio, tecnico_id,
                            criado_por, cliente_avulso, tecnico_nao_cadastrado, tecnico_nome)
  values (v_tipo, 'registrado', v_data,
          case when v_entrada then null else v_local end,
          case when v_entrada then v_local else null end,
          nullif(p->>'unidade_id','')::int,
          nullif(p->>'numero_nf',''), nullif(p->>'finalidade','')::finalidade,
          nullif(p->>'chamado_url',''), nullif(p->>'observacao',''), v_modo,
          case when v_tipo in ('SAIDA_CLIENTE','DEVOLUCAO_CLIENTE') then nullif(p->>'codigo_rastreio','') end, v_tec,
          auth.uid(), v_avulso, v_tec_nc, v_tec_nome)
  returning id into v_id;

  if v_tipo = 'AJUSTE' then
    update movimentacao set local_destino_id = v_local, local_origem_id = null where id = v_id;
  end if;

  perform fn_gravar_itens(v_id, p->'itens');

  -- Dedicado nasce por ajuste, transferência recebida ("Dedicado para") ou atendimento de Retirar dedicado.
  if v_tipo <> 'AJUSTE' and not (v_tipo = 'DEVOLUCAO_CLIENTE' and v_interno)
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservar_para_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por transferência recebida (Dedicado para), ajuste de inventário ou atendimento de Retirar dedicado';
  end if;
  if v_avulso is not null and exists (select 1 from movimentacao_item where movimentacao_id = v_id
                                        and (reservar_para_unidade_id is not null or reservado_unidade_id is not null)) then
    raise exception 'Dedicado não pode ser de cliente não cadastrado';
  end if;
  -- Na compra, item que já sai de um dedicado também não faz sentido (criaria dedicado na entrada).
  if v_tipo = 'ENTRADA_COMPRA'
     and exists (select 1 from movimentacao_item where movimentacao_id = v_id and reservado_unidade_id is not null) then
    raise exception 'Item dedicado só nasce por transferência recebida (Dedicado para), ajuste de inventário ou atendimento de Retirar dedicado';
  end if;

  if v_tipo <> 'AJUSTE' and exists (select 1 from movimentacao_item where movimentacao_id = v_id and quantidade <= 0) then
    raise exception 'Quantidade deve ser maior que zero';
  end if;

  if v_tipo = 'SAIDA_CLIENTE' and exists (
       select 1 from movimentacao_item i join movimentacao m on m.id = i.movimentacao_id
        where i.movimentacao_id = v_id and i.reservado_unidade_id is not null
          and i.reservado_unidade_id is distinct from m.unidade_id) then
    raise exception 'Item reservado só pode sair para a unidade reservada';
  end if;

  perform fn_verificar_saldo(array[v_local]);
  perform fn_verificar_dedicado_inteiro(v_id);
  return v_id;
end $$;

-- ---------------------------------------------------------------- criar_solicitacao
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer := nullif(p->>'origem_id','')::int; v_id bigint; v_v text;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
  v_prazo date; v_total integer; v_sla jsonb;
  v_indef boolean := coalesce(nullif(p->>'endereco_indefinido','')::boolean, false);
  v_tec integer := nullif(p->>'retirada_tecnico_id','')::int;
  v_tec_nome text := nullif(btrim(p->>'retirada_tecnico_nome'), '');
  v_tec_nc boolean := coalesce(nullif(p->>'tecnico_nao_cadastrado','')::boolean, false);
  v_avulso text := nullif(btrim(p->>'cliente_avulso'), '');
begin
  if fn_perfil() is null or fn_perfil()::text not in ('agendamento','admin') then
    raise exception 'Só o agendamento e o administrador criam solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  if v_tipo is null or v_tipo not in ('envio_dispositivo','separacao_retirada') then
    raise exception 'Tipo de solicitação inválido: use envio_dispositivo ou separacao_retirada';
  end if;
  if v_un is null and v_avulso is null then raise exception 'Informe o cliente'; end if;
  if v_un is not null then
    if not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;
    v_avulso := null;
  end if;
  if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
    raise exception 'Informe o estoque de onde sai';
  end if;
  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;
  if v_chamado is not null and v_chamado !~* '^https?://' then
    raise exception 'O link do chamado deve começar com http:// ou https://';
  end if;
  if v_n = 0 then raise exception 'Informe ao menos um item'; end if;

  begin
    v_prazo := nullif(p->>'prazo','')::date;
  exception when others then raise exception 'Prazo inválido';
  end;
  if v_prazo is null then raise exception 'Informe o prazo'; end if;
  if v_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;

  if v_tipo = 'envio_dispositivo' then
    if not v_indef then
      select string_agg(r, ', ') into v_v from (values
        ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
        ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
       where nullif(btrim(p->>c.k), '') is null;
      if v_v is not null then
        raise exception 'Preencha os dados de envio (%) ou marque "Endereço ainda não definido"', v_v;
      end if;
    end if;
    v_tec := null; v_tec_nome := null; v_tec_nc := false;
  else
    v_indef := null;
    if v_tec is not null then
      if not exists (select 1 from tecnico where id = v_tec and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = v_tec and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_tec_nome := null; v_tec_nc := false;
    elsif v_tec_nome is null and not v_tec_nc then
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    else
      v_tec_nc := true;
    end if;
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                           endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                           envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                           cliente_avulso, tecnico_nao_cadastrado)
  select v_tipo, auth.uid(), v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
         case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
         case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
         case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
         case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
         v_tec, v_tec_nome, v_avulso, v_tec_nc
    from (select v_tipo = 'envio_dispositivo' as e) x
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);

  select string_agg(distinct pr.nome, ', ') into v_v
    from solicitacao_item i join produto pr on pr.id = i.produto_id
   where i.solicitacao_id = v_id and pr.usa_chip and i.condicao is null;
  if v_v is not null then raise exception 'Escolha o chip de: %', v_v; end if;

  select sum(quantidade) into v_total from solicitacao_item where solicitacao_id = v_id;
  v_sla := calcular_sla(v_total);
  update solicitacao set sla_dias = (v_sla->>'sla_dias')::int, sla_data = (v_sla->>'sla_data')::date where id = v_id;
  return v_id;
end $$;

-- ---------------------------------------------------------------- atender_solicitacao
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb; v_falta text;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
  v_rastreio text := nullif(btrim(p->>'codigo_rastreio'), '');
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  if s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  -- Envio de dispositivo: rastreio e endereço completos para encerrar.
  if s.tipo = 'envio_dispositivo' then
    if v_rastreio is null then raise exception 'Informe o código de rastreio'; end if;
    if coalesce(s.endereco_indefinido, false) then
      update solicitacao set
        endereco_indefinido = false,
        envio_remetente = nullif(btrim(p->>'envio_remetente'), ''), envio_cep = nullif(btrim(p->>'envio_cep'), ''),
        envio_rua = nullif(btrim(p->>'envio_rua'), ''), envio_numero = nullif(btrim(p->>'envio_numero'), ''),
        envio_complemento = nullif(btrim(p->>'envio_complemento'), ''), envio_bairro = nullif(btrim(p->>'envio_bairro'), ''),
        envio_cidade = nullif(btrim(p->>'envio_cidade'), ''), envio_uf = upper(nullif(btrim(p->>'envio_uf'), ''))
       where id = p_id
      returning * into s;
    end if;
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', s.envio_remetente), ('CEP', s.envio_cep), ('rua', s.envio_rua), ('número', s.envio_numero),
      ('cidade', s.envio_cidade), ('UF', s.envio_uf)) as c(r, v)
     where c.v is null;
    if v_falta is not null then raise exception 'Preencha o endereço de entrega (%) para encerrar o envio', v_falta; end if;
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id;
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id;

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'tecnico',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data', 'modo_envio', 'tecnico', 'tecnico_nao_cadastrado', true, 'tecnico_nome', s.retirada_tecnico_nome,
        'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || coalesce(s.retirada_tecnico_nome || ' (sem cadastro)', 'técnico não cadastrado'),
                                s.observacao, v_obs),
        'itens', v_itens));

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data',
        'modo_envio', case when s.tipo = 'envio_dispositivo' then coalesce(nullif(p->>'modo_envio',''), 'correios') else p->>'modo_envio' end,
        'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Views: + cliente_avulso (no fim)
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?'), null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s)) and fn_itens_faltando(s) = '[]'::jsonb) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

grant execute on function public.registrar_movimentacao(jsonb), public.criar_solicitacao(jsonb),
  public.atender_solicitacao(bigint, jsonb) to authenticated;


-- ================================================================ atualizar_usuario_estoque_auto
-- Estoque automático do usuário: enquanto existir só 1 estoque fixo ativo (local tipo 'estoque', ativo),
-- todo usuário ativo com perfil operador ou agendamento (os que usam usuario_local) recebe esse estoque.
-- Rode uma vez depois de atualizar_ajustes6.sql. Idempotente.
--  - Trigger em usuario (insert e update de perfil/ativo). Com 2+ estoques ativos não faz nada (escolha do admin).
--  - Backfill: usuários existentes (operador/agendamento ativos) sem nenhum estoque ganham o estoque único.

create or replace function public.fn_usuario_estoque_auto() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_local integer;
begin
  if not new.ativo or new.perfil::text not in ('operador', 'agendamento') then return new; end if;
  if (select count(*) from local where tipo = 'estoque' and ativo) <> 1 then return new; end if;
  select id into v_local from local where tipo = 'estoque' and ativo;
  insert into usuario_local (usuario_id, local_id) values (new.id, v_local) on conflict do nothing;
  return new;
end $$;
revoke execute on function public.fn_usuario_estoque_auto() from public, anon, authenticated;

drop trigger if exists usuario_estoque_auto on usuario;
create trigger usuario_estoque_auto after insert or update of perfil, ativo on usuario
  for each row execute function fn_usuario_estoque_auto();

-- Backfill: só quando há 1 estoque ativo; só para quem não tem estoque nenhum.
do $$
declare v_local integer; n integer;
begin
  if (select count(*) from local where tipo = 'estoque' and ativo) <> 1 then
    raise notice 'Estoque automático: há % estoques ativos, backfill não feito',
      (select count(*) from local where tipo = 'estoque' and ativo);
    return;
  end if;
  select id into v_local from local where tipo = 'estoque' and ativo;
  insert into usuario_local (usuario_id, local_id)
  select u.id, v_local from usuario u
   where u.ativo and u.perfil::text in ('operador', 'agendamento')
     and not exists (select 1 from usuario_local ul join local l on l.id = ul.local_id
                      where ul.usuario_id = u.id and l.tipo = 'estoque' and l.ativo)
  on conflict do nothing;
  get diagnostics n = row_count;
  raise notice 'Estoque automático: % usuário(s) receberam o estoque único', n;
end $$;


-- ================================================================ atualizar_ajustes7
-- Ajustes 7: só o responsável encerra; admin e operador trocam o responsável; admin aceita em compra.
-- Rode uma vez depois de atualizar_usuario_estoque_auto.sql. Idempotente.
--  - atender_solicitacao: só o responsável encerra (sem responsável: quem encerra vira o responsável).
--  - definir_responsavel: admin e operador; o novo responsável é admin ou operador ativo.
--  - aceitar_solicitacao: o admin aceita mesmo em compra (fica em solicitacao.aceita_em_compra e na auditoria).
--  - Views: pode_aceitar/pode_atender ajustados; solicitacao_acoes + sou_responsavel, pode_trocar_responsavel, aceita_em_compra.

alter table solicitacao add column if not exists aceita_em_compra boolean not null default false;

-- ---------------------------------------------------------------- aceitar_solicitacao
create or replace function public.aceitar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer; v_falta jsonb; v_em_compra boolean;
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador aceitam solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aberta' then raise exception 'Só dá para aceitar solicitação aberta'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  -- Em compra: só o administrador aceita sem saldo (o atender continua conferindo o saldo).
  v_falta := fn_itens_faltando(s);
  v_em_compra := v_falta <> '[]'::jsonb;
  if v_em_compra and fn_perfil()::text <> 'admin' then
    raise exception 'Item sem estoque: aguardando compra';
  end if;
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day', responsavel_id = auth.uid(),
                         aceita_em_compra = v_em_compra
   where id = p_id;
  if v_em_compra then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_id::text, 'ACEITA_EM_COMPRA', null, jsonb_build_object('itens_faltando', v_falta));
  end if;
end $$;

-- ---------------------------------------------------------------- definir_responsavel
create or replace function public.definir_responsavel(p_solicitacao bigint, p_usuario uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text not in ('admin','operador') then
    raise exception 'O responsável precisa ser administrador ou operador ativo';
  end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $$;

-- ---------------------------------------------------------------- atender_solicitacao
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb; v_falta text;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
  v_rastreio text := nullif(btrim(p->>'codigo_rastreio'), '');
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  if s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  -- Só o responsável encerra. Sem responsável (antigas): quem encerra vira o responsável.
  if s.responsavel_id is null then
    update solicitacao set responsavel_id = auth.uid() where id = p_id;
    s.responsavel_id := auth.uid();
  elsif s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode encerrar. Assuma a solicitação para encerrar.' using errcode = '42501';
  end if;

  -- Envio de dispositivo: rastreio e endereço completos para encerrar.
  if s.tipo = 'envio_dispositivo' then
    if v_rastreio is null then raise exception 'Informe o código de rastreio'; end if;
    if coalesce(s.endereco_indefinido, false) then
      update solicitacao set
        endereco_indefinido = false,
        envio_remetente = nullif(btrim(p->>'envio_remetente'), ''), envio_cep = nullif(btrim(p->>'envio_cep'), ''),
        envio_rua = nullif(btrim(p->>'envio_rua'), ''), envio_numero = nullif(btrim(p->>'envio_numero'), ''),
        envio_complemento = nullif(btrim(p->>'envio_complemento'), ''), envio_bairro = nullif(btrim(p->>'envio_bairro'), ''),
        envio_cidade = nullif(btrim(p->>'envio_cidade'), ''), envio_uf = upper(nullif(btrim(p->>'envio_uf'), ''))
       where id = p_id
      returning * into s;
    end if;
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', s.envio_remetente), ('CEP', s.envio_cep), ('rua', s.envio_rua), ('número', s.envio_numero),
      ('cidade', s.envio_cidade), ('UF', s.envio_uf)) as c(r, v)
     where c.v is null;
    if v_falta is not null then raise exception 'Preencha o endereço de entrega (%) para encerrar o envio', v_falta; end if;
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id;
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id;

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'tecnico',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data', 'modo_envio', 'tecnico', 'tecnico_nao_cadastrado', true, 'tecnico_nome', s.retirada_tecnico_nome,
        'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || coalesce(s.retirada_tecnico_nome || ' (sem cadastro)', 'técnico não cadastrado'),
                                s.observacao, v_obs),
        'itens', v_itens));

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data',
        'modo_envio', case when s.tipo = 'envio_dispositivo' then coalesce(nullif(p->>'modo_envio',''), 'correios') else p->>'modo_envio' end,
        'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Views
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra pelo admin)' else '' end, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))
          and (fn_perfil()::text = 'admin' or fn_itens_faltando(s) = '[]'::jsonb)) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

grant execute on function public.aceitar_solicitacao(bigint), public.definir_responsavel(bigint, uuid),
  public.atender_solicitacao(bigint, jsonb) to authenticated;


-- ================================================================ atualizar_senha_temporaria
-- Senha temporária definida pelo administrador + troca obrigatória no próximo acesso.
-- Rode uma vez depois de atualizar_ajustes7.sql. Idempotente.
--  - usuario.deve_trocar_senha; minha_visualizacao expõe a coluna (no fim).
--  - definir_senha_temporaria(p_usuario, p_senha): só admin, não em si mesmo, mínimo 6 caracteres.
--    Grava a senha (bcrypt) em auth.users e marca deve_trocar_senha. A auditoria não guarda a senha.
--  - senha_trocada(): o usuário logado limpa o próprio flag depois de criar a senha nova.

alter table usuario add column if not exists deve_trocar_senha boolean not null default false;

create or replace function public.definir_senha_temporaria(p_usuario uuid, p_senha text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if fn_perfil() is null or fn_perfil()::text <> 'admin' then
    raise exception 'Só o administrador define senha temporária' using errcode = '42501';
  end if;
  if p_usuario is null or not exists (select 1 from usuario where id = p_usuario) then
    raise exception 'Usuário não encontrado';
  end if;
  if p_usuario = auth.uid() then
    raise exception 'Use Mudar senha para trocar a sua própria senha';
  end if;
  if length(coalesce(p_senha, '')) < 6 then
    raise exception 'A senha precisa ter pelo menos 6 caracteres';
  end if;
  update auth.users set encrypted_password = extensions.crypt(p_senha, extensions.gen_salt('bf')), updated_at = now()
   where id = p_usuario;
  update usuario set deve_trocar_senha = true where id = p_usuario;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'usuario', p_usuario::text, 'SENHA_TEMPORARIA', null,
          jsonb_build_object('por', auth.uid(), 'para', p_usuario));
end $$;

create or replace function public.senha_trocada() returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Faça login' using errcode = '42501'; end if;
  update usuario set deve_trocar_senha = false where id = auth.uid();
end $$;

revoke execute on function public.definir_senha_temporaria(uuid, text), public.senha_trocada() from public, anon;
grant execute on function public.definir_senha_temporaria(uuid, text), public.senha_trocada() to authenticated;

-- minha_visualizacao: + deve_trocar_senha (no fim).
create or replace view minha_visualizacao with (security_invoker = true) as
select u.id as usuario_id,
       u.perfil::text as perfil_real,
       fn_perfil()::text as perfil,
       (u.perfil = 'admin' and u.ativo and v.usuario_id is not null) as simulando,
       case when u.perfil = 'admin' and u.ativo then v.local_id end as local_id,
       case when u.perfil = 'admin' and u.ativo then l.nome end as local_nome,
       case when u.perfil = 'admin' and u.ativo then v.tecnico_id end as tecnico_id,
       case when u.perfil = 'admin' and u.ativo then t.nome end as tecnico_nome,
       array(select x.id from local x where fn_pode_operar_local(x.id) order by x.id) as locais_operaveis,
       u.deve_trocar_senha
  from usuario u
  left join visualizacao v on v.usuario_id = u.id
  left join local l on l.id = v.local_id
  left join tecnico t on t.id = v.tecnico_id
 where u.id = auth.uid();
revoke all on minha_visualizacao from public, anon, authenticated;
grant select on minha_visualizacao to authenticated;


-- ================================================================ atualizar_ajustes8
-- Ajustes 8: cancelar só pelo responsável ou admin; perfil "Líder de estoque"; etapa "Aguardando NF" no envio,
-- com a NF anexada no Storage e concluir_envio; dados da Declaração de Conteúdo (empresa_config, valor/peso do item,
-- CPF/CNPJ do destinatário e atualizar_dados_envio).
-- Rode uma vez depois de atualizar_senha_temporaria.sql. Idempotente.
--  - Os valores novos dos tipos (lider_estoque, aguardando_nf) entram antes do begin: o Postgres só deixa usar
--    um valor novo de enum depois que ele foi gravado (commit).
--  - fn_perfil() devolve 'operador' para o líder: ele passa em toda regra de operador. fn_perfil_efetivo() devolve
--    o perfil sem esse mapeamento (a tela e as regras próprias do líder usam este).
--  - Envio de dispositivo: em produção -> concluir_separacao (responsável) -> aguardando_nf -> concluir_envio
--    (líder ou admin, com NF anexada no bucket notas-fiscais, número da NF e rastreio), que debita o estoque.
--    atender_solicitacao não encerra mais envio. A separação para retirada continua igual.
alter type perfil_acesso add value if not exists 'lider_estoque';
alter type status_solicitacao add value if not exists 'aguardando_nf' before 'atendida';


-- ---------------------------------------------------------------- Colunas
alter table solicitacao add column if not exists separado_por uuid;
alter table solicitacao add column if not exists separado_em timestamptz;
alter table solicitacao add column if not exists nf_numero text;
alter table solicitacao add column if not exists nf_arquivo text;
alter table solicitacao add column if not exists nf_anexada_por uuid;
alter table solicitacao add column if not exists nf_anexada_em timestamptz;
alter table solicitacao add column if not exists destinatario_documento text;
alter table movimentacao add column if not exists nf_arquivo text;
alter table produto add column if not exists valor_unitario numeric(12,2) check (valor_unitario >= 0);
alter table produto add column if not exists peso_kg numeric(10,3) check (peso_kg >= 0);

-- ---------------------------------------------------------------- Perfil: líder de estoque = operador + concluir envio
-- Perfil efetivo (com o "Ver como"), sem mapear o líder.
create or replace function public.fn_perfil_efetivo() returns perfil_acesso
language sql stable security definer set search_path = public as $$
  select case when r.perfil = 'admin'
              then coalesce((select v.perfil from visualizacao v where v.usuario_id = auth.uid()), r.perfil)
              else r.perfil end
    from (select fn_perfil_real() as perfil) r
$$;

-- Perfil das regras: o líder de estoque vale como operador em todas as funções e policies.
create or replace function public.fn_perfil() returns perfil_acesso
language sql stable security definer set search_path = public as $$
  select case when fn_perfil_efetivo()::text = 'lider_estoque' then 'operador'::perfil_acesso else fn_perfil_efetivo() end
$$;

create or replace function public.definir_visualizacao(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_perfil text := nullif(btrim(coalesce(p->>'perfil','')), '');
  v_local integer := nullif(p->>'local_id','')::int;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
begin
  if fn_perfil_real() is distinct from 'admin' then
    raise exception 'Só o administrador pode ver como outro perfil' using errcode = '42501';
  end if;

  if v_perfil is null or v_perfil = 'admin' then
    delete from visualizacao where usuario_id = auth.uid();
    insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
    values (auth.uid(), 'visualizacao', auth.uid()::text, 'VER_COMO', jsonb_build_object('perfil', 'admin'));
    return;
  end if;

  if v_perfil not in ('operador','lider_estoque','tecnico','consulta','agendamento') then
    raise exception 'Perfil inválido: use operador, lider_estoque, tecnico, consulta ou agendamento';
  end if;
  if v_perfil in ('operador','lider_estoque','agendamento') then
    if v_local is null or not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'Escolha o estoque fixo (por exemplo, Nova Lima ou SBC)';
    end if;
    v_tec := null;
  elsif v_perfil = 'tecnico' then
    if v_tec is null or not exists (select 1 from tecnico where id = v_tec) then raise exception 'Escolha o técnico'; end if;
    if not exists (select 1 from local where tecnico_id = v_tec) then
      raise exception 'Este técnico não tem estoque (carro) cadastrado';
    end if;
    select l.base_id into v_local from local l where l.tecnico_id = v_tec order by l.id limit 1;
  else  -- consulta
    if v_local is not null and not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'Escolha um estoque fixo';
    end if;
    v_tec := null;
  end if;

  insert into visualizacao (usuario_id, perfil, local_id, tecnico_id, atualizado_em)
  values (auth.uid(), v_perfil::perfil_acesso, v_local, v_tec, now())
  on conflict (usuario_id) do update
    set perfil = excluded.perfil, local_id = excluded.local_id, tecnico_id = excluded.tecnico_id, atualizado_em = now();
  insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
  values (auth.uid(), 'visualizacao', auth.uid()::text, 'VER_COMO',
          jsonb_build_object('perfil', v_perfil, 'local_id', v_local, 'tecnico_id', v_tec));
end $$;

create or replace function public.fn_usuario_estoque_auto() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_local integer;
begin
  if not new.ativo or new.perfil::text not in ('operador', 'lider_estoque', 'agendamento') then return new; end if;
  if (select count(*) from local where tipo = 'estoque' and ativo) <> 1 then return new; end if;
  select id into v_local from local where tipo = 'estoque' and ativo;
  insert into usuario_local (usuario_id, local_id) values (new.id, v_local) on conflict do nothing;
  return new;
end $$;

create or replace function public.definir_responsavel(p_solicitacao bigint, p_usuario uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text not in ('admin','operador','lider_estoque') then
    raise exception 'O responsável precisa ser administrador, operador ou líder de estoque ativo';
  end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $$;

-- ---------------------------------------------------------------- Cancelar: só o responsável ou o administrador
create or replace function public.fn_pode_cancelar(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.status::text in ('aberta','em_producao','aguardando_nf')
    and (fn_perfil()::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = auth.uid())), false)
$$;

create or replace function public.cancelar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = p_id for update;
  if not found or s.status::text not in ('aberta','em_producao','aguardando_nf') then
    raise exception 'Solicitação não está em andamento';
  end if;
  if not fn_pode_cancelar(s) then
    raise exception 'Só o responsável ou o administrador pode cancelar.' using errcode = '42501';
  end if;
  update solicitacao set status = 'cancelada' where id = p_id;
end $$;

-- ---------------------------------------------------------------- criar_solicitacao (+ destinatario_documento)
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer := nullif(p->>'origem_id','')::int; v_id bigint; v_v text;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
  v_prazo date; v_total integer; v_sla jsonb;
  v_indef boolean := coalesce(nullif(p->>'endereco_indefinido','')::boolean, false);
  v_tec integer := nullif(p->>'retirada_tecnico_id','')::int;
  v_tec_nome text := nullif(btrim(p->>'retirada_tecnico_nome'), '');
  v_tec_nc boolean := coalesce(nullif(p->>'tecnico_nao_cadastrado','')::boolean, false);
  v_avulso text := nullif(btrim(p->>'cliente_avulso'), '');
begin
  if fn_perfil() is null or fn_perfil()::text not in ('agendamento','admin') then
    raise exception 'Só o agendamento e o administrador criam solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  if v_tipo is null or v_tipo not in ('envio_dispositivo','separacao_retirada') then
    raise exception 'Tipo de solicitação inválido: use envio_dispositivo ou separacao_retirada';
  end if;
  if v_un is null and v_avulso is null then raise exception 'Informe o cliente'; end if;
  if v_un is not null then
    if not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;
    v_avulso := null;
  end if;
  if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
    raise exception 'Informe o estoque de onde sai';
  end if;
  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;
  if v_chamado is not null and v_chamado !~* '^https?://' then
    raise exception 'O link do chamado deve começar com http:// ou https://';
  end if;
  if v_n = 0 then raise exception 'Informe ao menos um item'; end if;

  begin
    v_prazo := nullif(p->>'prazo','')::date;
  exception when others then raise exception 'Prazo inválido';
  end;
  if v_prazo is null then raise exception 'Informe o prazo'; end if;
  if v_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;

  if v_tipo = 'envio_dispositivo' then
    if not v_indef then
      select string_agg(r, ', ') into v_v from (values
        ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
        ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
       where nullif(btrim(p->>c.k), '') is null;
      if v_v is not null then
        raise exception 'Preencha os dados de envio (%) ou marque "Endereço ainda não definido"', v_v;
      end if;
    end if;
    v_tec := null; v_tec_nome := null; v_tec_nc := false;
  else
    v_indef := null;
    if v_tec is not null then
      if not exists (select 1 from tecnico where id = v_tec and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = v_tec and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_tec_nome := null; v_tec_nc := false;
    elsif v_tec_nome is null and not v_tec_nc then
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    else
      v_tec_nc := true;
    end if;
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                           endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                           envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                           cliente_avulso, tecnico_nao_cadastrado, destinatario_documento)
  select v_tipo, auth.uid(), v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
         case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
         case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
         case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
         case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
         v_tec, v_tec_nome, v_avulso, v_tec_nc, case when e then nullif(btrim(p->>'destinatario_documento'), '') end
    from (select v_tipo = 'envio_dispositivo' as e) x
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);

  select string_agg(distinct pr.nome, ', ') into v_v
    from solicitacao_item i join produto pr on pr.id = i.produto_id
   where i.solicitacao_id = v_id and pr.usa_chip and i.condicao is null;
  if v_v is not null then raise exception 'Escolha o chip de: %', v_v; end if;

  select sum(quantidade) into v_total from solicitacao_item where solicitacao_id = v_id;
  v_sla := calcular_sla(v_total);
  update solicitacao set sla_dias = (v_sla->>'sla_dias')::int, sla_data = (v_sla->>'sla_data')::date where id = v_id;
  return v_id;
end $$;

-- ---------------------------------------------------------------- atender_solicitacao (envio só por concluir_envio)
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb; v_falta text;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
  v_rastreio text := nullif(btrim(p->>'codigo_rastreio'), '');
  v_concluir boolean := coalesce(current_setting('estoque.concluir_envio', true), '') = 'on';
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  -- Envio de dispositivo só encerra por concluir_envio (líder de estoque ou administrador, com NF).
  if s.tipo = 'envio_dispositivo' and not v_concluir then
    raise exception 'Envio de dispositivo: use Separação concluída e depois Concluir envio (líder de estoque ou administrador)';
  end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf') then raise exception 'Solicitação já encerrada'; end if;
  if v_concluir then
    if s.status::text <> 'aguardando_nf' then raise exception 'A separação ainda não foi concluída'; end if;
  elsif s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  -- Só o responsável encerra. Sem responsável (antigas): quem encerra vira o responsável.
  if v_concluir then
    null;  -- concluir_envio: líder de estoque ou administrador
  elsif s.responsavel_id is null then
    update solicitacao set responsavel_id = auth.uid() where id = p_id;
    s.responsavel_id := auth.uid();
  elsif s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode encerrar. Assuma a solicitação para encerrar.' using errcode = '42501';
  end if;

  -- Envio de dispositivo: rastreio e endereço completos para encerrar.
  if s.tipo = 'envio_dispositivo' then
    if v_rastreio is null then raise exception 'Informe o código de rastreio'; end if;
    if coalesce(s.endereco_indefinido, false) then
      update solicitacao set
        endereco_indefinido = false,
        envio_remetente = nullif(btrim(p->>'envio_remetente'), ''), envio_cep = nullif(btrim(p->>'envio_cep'), ''),
        envio_rua = nullif(btrim(p->>'envio_rua'), ''), envio_numero = nullif(btrim(p->>'envio_numero'), ''),
        envio_complemento = nullif(btrim(p->>'envio_complemento'), ''), envio_bairro = nullif(btrim(p->>'envio_bairro'), ''),
        envio_cidade = nullif(btrim(p->>'envio_cidade'), ''), envio_uf = upper(nullif(btrim(p->>'envio_uf'), ''))
       where id = p_id
      returning * into s;
    end if;
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', s.envio_remetente), ('CEP', s.envio_cep), ('rua', s.envio_rua), ('número', s.envio_numero),
      ('cidade', s.envio_cidade), ('UF', s.envio_uf)) as c(r, v)
     where c.v is null;
    if v_falta is not null then raise exception 'Preencha o endereço de entrega (%) para encerrar o envio', v_falta; end if;
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id;
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id;

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'tecnico',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data', 'modo_envio', 'tecnico', 'tecnico_nao_cadastrado', true, 'tecnico_nome', s.retirada_tecnico_nome,
        'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || coalesce(s.retirada_tecnico_nome || ' (sem cadastro)', 'técnico não cadastrado'),
                                s.observacao, v_obs),
        'itens', v_itens));

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data',
        'modo_envio', case when s.tipo = 'envio_dispositivo' then coalesce(nullif(p->>'modo_envio',''), 'correios') else p->>'modo_envio' end,
        'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Separação concluída (responsável)
create or replace function public.concluir_separacao(p_solicitacao bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador, operador ou líder de estoque concluem a separação' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'envio_dispositivo' then raise exception 'Só envio de dispositivo tem a etapa Separação concluída'; end if;
  if s.status::text <> 'em_producao' then raise exception 'A solicitação não está em produção'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de origem (%) dá andamento a esta solicitação',
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  if s.responsavel_id is not null and s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode concluir a separação. Assuma a solicitação.' using errcode = '42501';
  end if;
  update solicitacao set status = 'aguardando_nf', separado_por = auth.uid(), separado_em = now(),
                         responsavel_id = coalesce(responsavel_id, auth.uid())
   where id = p_solicitacao;
end $$;

-- ---------------------------------------------------------------- Concluir envio (líder de estoque ou administrador)
-- p_endereco (opcional): envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento, envio_bairro,
-- envio_cidade, envio_uf; usado quando o endereço estava indefinido. Debita o estoque (saída para o cliente).
create or replace function public.concluir_envio(p_solicitacao bigint, p_nf_numero text, p_nf_arquivo text,
                                                 p_rastreio text, p_endereco jsonb default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint;
  v_nf text := nullif(btrim(p_nf_numero), '');
  v_arq text := nullif(btrim(p_nf_arquivo), '');
  v_ras text := nullif(btrim(p_rastreio), '');
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque') then
    raise exception 'Só o líder de estoque ou o administrador conclui o envio' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'envio_dispositivo' then raise exception 'Só envio de dispositivo é concluído com NF'; end if;
  if s.status::text <> 'aguardando_nf' then raise exception 'A solicitação não está aguardando NF'; end if;
  if v_nf is null then raise exception 'Informe o número da NF'; end if;
  if v_ras is null then raise exception 'Informe o código de rastreio'; end if;
  if v_arq is null or v_arq not like 'solicitacao/' || s.id || '/%'
     or not exists (select 1 from storage.objects o where o.bucket_id = 'notas-fiscais' and o.name = v_arq) then
    raise exception 'Anexe a NF (PDF ou imagem) antes de concluir';
  end if;

  perform set_config('estoque.concluir_envio', 'on', true);
  v_mov := atender_solicitacao(p_solicitacao, coalesce(p_endereco, '{}'::jsonb) || jsonb_build_object('codigo_rastreio', v_ras));
  perform set_config('estoque.concluir_envio', '', true);

  update solicitacao set nf_numero = v_nf, nf_arquivo = v_arq, nf_anexada_por = auth.uid(), nf_anexada_em = now()
   where id = p_solicitacao;
  update movimentacao set numero_nf = v_nf, nf_arquivo = v_arq where id = v_mov;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Dados de envio (DC): responsável, líder ou admin
create or replace function public.fn_pode_editar_envio(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.tipo = 'envio_dispositivo' and s.status::text in ('aberta','em_producao','aguardando_nf')
    and (fn_perfil_efetivo()::text in ('admin','lider_estoque')
         or (fn_perfil()::text = 'operador' and s.responsavel_id = auth.uid())), false)
$$;

-- p: só as chaves enviadas mudam (envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
-- envio_bairro, envio_cidade, envio_uf, destinatario_documento). Endereço completo: deixa de ser indefinido.
create or replace function public.atualizar_dados_envio(p_solicitacao bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'envio_dispositivo' then raise exception 'Só solicitação de envio tem dados de envio'; end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf') then raise exception 'Solicitação já concluída'; end if;
  if not fn_pode_editar_envio(s) then
    raise exception 'Só o responsável, o líder de estoque ou o administrador edita os dados de envio' using errcode = '42501';
  end if;
  p := coalesce(p, '{}'::jsonb);
  update solicitacao set
    envio_remetente   = case when p ? 'envio_remetente'   then nullif(btrim(p->>'envio_remetente'), '')   else envio_remetente end,
    envio_cep         = case when p ? 'envio_cep'         then nullif(btrim(p->>'envio_cep'), '')         else envio_cep end,
    envio_rua         = case when p ? 'envio_rua'         then nullif(btrim(p->>'envio_rua'), '')         else envio_rua end,
    envio_numero      = case when p ? 'envio_numero'      then nullif(btrim(p->>'envio_numero'), '')      else envio_numero end,
    envio_complemento = case when p ? 'envio_complemento' then nullif(btrim(p->>'envio_complemento'), '') else envio_complemento end,
    envio_bairro      = case when p ? 'envio_bairro'      then nullif(btrim(p->>'envio_bairro'), '')      else envio_bairro end,
    envio_cidade      = case when p ? 'envio_cidade'      then nullif(btrim(p->>'envio_cidade'), '')      else envio_cidade end,
    envio_uf          = case when p ? 'envio_uf'          then upper(nullif(btrim(p->>'envio_uf'), ''))   else envio_uf end,
    destinatario_documento = case when p ? 'destinatario_documento' then nullif(btrim(p->>'destinatario_documento'), '')
                                  else destinatario_documento end
   where id = p_solicitacao
  returning * into s;
  if s.envio_remetente is not null and s.envio_cep is not null and s.envio_rua is not null and s.envio_numero is not null
     and s.envio_cidade is not null and s.envio_uf is not null then
    update solicitacao set endereco_indefinido = false where id = p_solicitacao and endereco_indefinido;
  end if;
end $$;

-- ---------------------------------------------------------------- Dados da empresa (remetente da DC): uma linha só
create table if not exists empresa_config (
  id        integer primary key default 1 check (id = 1),
  nome      text not null default '',
  endereco  text not null default '',
  cidade    text not null default '',
  uf        text not null default '',
  cep       text not null default '',
  cnpj      text not null default ''
);
insert into empresa_config (id) values (1) on conflict (id) do nothing;
alter table empresa_config enable row level security;
drop policy if exists empresa_config_ler on empresa_config;
create policy empresa_config_ler on empresa_config for select using (fn_perfil() is not null);
drop policy if exists empresa_config_admin on empresa_config;
create policy empresa_config_admin on empresa_config for update using (fn_perfil() = 'admin') with check (fn_perfil() = 'admin');
revoke all on empresa_config from public, anon, authenticated;
grant select, update on empresa_config to authenticated;

-- ---------------------------------------------------------------- Storage: bucket privado das notas fiscais
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('notas-fiscais', 'notas-fiscais', false, 10485760,
        array['application/pdf','image/jpeg','image/png','image/webp'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit,
                               allowed_mime_types = excluded.allowed_mime_types;
-- Upload: líder de estoque ou administrador, no caminho solicitacao/<id>/<arquivo>.
drop policy if exists notas_fiscais_upload on storage.objects;
create policy notas_fiscais_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'notas-fiscais' and name like 'solicitacao/%/%'
              and coalesce(public.fn_perfil_efetivo()::text in ('admin','lider_estoque'), false));
-- Leitura: usuários do app que não são técnico.
drop policy if exists notas_fiscais_ler on storage.objects;
create policy notas_fiscais_ler on storage.objects for select to authenticated
  using (bucket_id = 'notas-fiscais' and coalesce(public.fn_perfil()::text <> 'tecnico', false));

-- ---------------------------------------------------------------- minha_visualizacao (perfil efetivo, com o líder)
create or replace view minha_visualizacao with (security_invoker = true) as
select u.id as usuario_id,
       u.perfil::text as perfil_real,
       fn_perfil_efetivo()::text as perfil,
       (u.perfil = 'admin' and u.ativo and v.usuario_id is not null) as simulando,
       case when u.perfil = 'admin' and u.ativo then v.local_id end as local_id,
       case when u.perfil = 'admin' and u.ativo then l.nome end as local_nome,
       case when u.perfil = 'admin' and u.ativo then v.tecnico_id end as tecnico_id,
       case when u.perfil = 'admin' and u.ativo then t.nome end as tecnico_nome,
       array(select x.id from local x where fn_pode_operar_local(x.id) order by x.id) as locais_operaveis,
       u.deve_trocar_senha
  from usuario u
  left join visualizacao v on v.usuario_id = u.id
  left join local l on l.id = v.local_id
  left join tecnico t on t.id = v.tecnico_id
 where u.id = auth.uid();
revoke all on minha_visualizacao from public, anon, authenticated;
grant select on minha_visualizacao to authenticated;

-- ---------------------------------------------------------------- Views (colunas novas no fim)
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra pelo admin)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','aguardando_nf','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))
          and (fn_perfil()::text = 'admin' or fn_itens_faltando(s) = '[]'::jsonb)) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid()) and s.tipo <> 'envio_dispositivo') as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','aguardando_nf') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       fn_pode_editar_envio(s) as pode_editar_envio
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_perfil_efetivo(), public.fn_pode_editar_envio(solicitacao),
  public.concluir_separacao(bigint), public.concluir_envio(bigint, text, text, text, jsonb),
  public.atualizar_dados_envio(bigint, jsonb) from public, anon;
grant execute on function public.fn_perfil_efetivo(), public.fn_pode_editar_envio(solicitacao),
  public.concluir_separacao(bigint), public.concluir_envio(bigint, text, text, text, jsonb),
  public.atualizar_dados_envio(bigint, jsonb), public.cancelar_solicitacao(bigint), public.fn_pode_cancelar(solicitacao),
  public.criar_solicitacao(jsonb), public.atender_solicitacao(bigint, jsonb), public.definir_responsavel(bigint, uuid),
  public.definir_visualizacao(jsonb) to authenticated;
revoke execute on function public.fn_usuario_estoque_auto() from public, anon, authenticated;

-- ---------------------------------------------------------------- Líder atual: o usuário cujo nome começa com Maurer
do $$
declare v text; n integer;
begin
  select string_agg(nome, ', ') into v from usuario where nome ilike 'Maurer%';
  update usuario set perfil = 'lider_estoque' where nome ilike 'Maurer%' and perfil::text <> 'lider_estoque';
  get diagnostics n = row_count;
  raise notice 'Líder de estoque: % (alterados agora: %)', coalesce(v, 'nenhum usuário com nome começando por Maurer'), n;
end $$;


-- ================================================================ atualizar_checklist_separacao
-- Checklist de separação por item: o responsável marca cada item como separado.
-- Rode uma vez depois de atualizar_ajustes8.sql. Idempotente.
--  - solicitacao_item: separado, separado_por, separado_em.
--  - marcar_item_separado(p_item, p_marcado): responsável ou admin, com a solicitação em produção.
--  - concluir_separacao (envio) e atender_solicitacao da separacao_retirada exigem todos os itens marcados.
--  - solicitacao_acoes: + itens_separados, itens_total (no fim).

alter table solicitacao_item add column if not exists separado boolean not null default false;
alter table solicitacao_item add column if not exists separado_por uuid references usuario(id);
alter table solicitacao_item add column if not exists separado_em timestamptz;

create or replace function public.marcar_item_separado(p_item bigint, p_marcado boolean) returns void
language plpgsql security definer set search_path = public as $$
declare i solicitacao_item; s solicitacao; v_marca boolean := coalesce(p_marcado, false);
begin
  select * into i from solicitacao_item where id = p_item;
  if not found then raise exception 'Item não encontrado'; end if;
  select * into s from solicitacao where id = i.solicitacao_id for update;
  if fn_perfil() is null or not (fn_perfil()::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o responsável marca os itens separados. Assuma a solicitação.' using errcode = '42501';
  end if;
  if s.status::text <> 'em_producao' then raise exception 'A separação só é marcada com a solicitação em produção'; end if;
  update solicitacao_item set separado = v_marca,
         separado_por = case when v_marca then auth.uid() end,
         separado_em  = case when v_marca then now() end
   where id = p_item;
end $$;

-- ---------------------------------------------------------------- concluir_separacao (envio): todos marcados
create or replace function public.concluir_separacao(p_solicitacao bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador, operador ou líder de estoque concluem a separação' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'envio_dispositivo' then raise exception 'Só envio de dispositivo tem a etapa Separação concluída'; end if;
  if s.status::text <> 'em_producao' then raise exception 'A solicitação não está em produção'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de origem (%) dá andamento a esta solicitação',
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  if s.responsavel_id is not null and s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode concluir a separação. Assuma a solicitação.' using errcode = '42501';
  end if;
  if exists (select 1 from solicitacao_item where solicitacao_id = p_solicitacao and not separado) then
    raise exception 'Marque todos os itens como separados antes de concluir';
  end if;
  update solicitacao set status = 'aguardando_nf', separado_por = auth.uid(), separado_em = now(),
                         responsavel_id = coalesce(responsavel_id, auth.uid())
   where id = p_solicitacao;
end $$;

-- ---------------------------------------------------------------- atender_solicitacao (retirada): todos marcados
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb; v_falta text;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
  v_rastreio text := nullif(btrim(p->>'codigo_rastreio'), '');
  v_concluir boolean := coalesce(current_setting('estoque.concluir_envio', true), '') = 'on';
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  -- Envio de dispositivo só encerra por concluir_envio (líder de estoque ou administrador, com NF).
  if s.tipo = 'envio_dispositivo' and not v_concluir then
    raise exception 'Envio de dispositivo: use Separação concluída e depois Concluir envio (líder de estoque ou administrador)';
  end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf') then raise exception 'Solicitação já encerrada'; end if;
  if v_concluir then
    if s.status::text <> 'aguardando_nf' then raise exception 'A separação ainda não foi concluída'; end if;
  elsif s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  -- Só o responsável encerra. Sem responsável (antigas): quem encerra vira o responsável.
  if v_concluir then
    null;  -- concluir_envio: líder de estoque ou administrador
  elsif s.responsavel_id is null then
    update solicitacao set responsavel_id = auth.uid() where id = p_id;
    s.responsavel_id := auth.uid();
  elsif s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode encerrar. Assuma a solicitação para encerrar.' using errcode = '42501';
  end if;

  -- Separação para retirada: todos os itens marcados no checklist.
  if s.tipo = 'separacao_retirada' then
    if exists (select 1 from solicitacao_item where solicitacao_id = p_id and not separado) then
      raise exception 'Marque todos os itens como separados antes de concluir';
    end if;
end if;

  -- Envio de dispositivo: rastreio e endereço completos para encerrar.
  if s.tipo = 'envio_dispositivo' then
    if v_rastreio is null then raise exception 'Informe o código de rastreio'; end if;
    if coalesce(s.endereco_indefinido, false) then
      update solicitacao set
        endereco_indefinido = false,
        envio_remetente = nullif(btrim(p->>'envio_remetente'), ''), envio_cep = nullif(btrim(p->>'envio_cep'), ''),
        envio_rua = nullif(btrim(p->>'envio_rua'), ''), envio_numero = nullif(btrim(p->>'envio_numero'), ''),
        envio_complemento = nullif(btrim(p->>'envio_complemento'), ''), envio_bairro = nullif(btrim(p->>'envio_bairro'), ''),
        envio_cidade = nullif(btrim(p->>'envio_cidade'), ''), envio_uf = upper(nullif(btrim(p->>'envio_uf'), ''))
       where id = p_id
      returning * into s;
    end if;
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', s.envio_remetente), ('CEP', s.envio_cep), ('rua', s.envio_rua), ('número', s.envio_numero),
      ('cidade', s.envio_cidade), ('UF', s.envio_uf)) as c(r, v)
     where c.v is null;
    if v_falta is not null then raise exception 'Preencha o endereço de entrega (%) para encerrar o envio', v_falta; end if;
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id;
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id;

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'tecnico',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data', 'modo_envio', 'tecnico', 'tecnico_nao_cadastrado', true, 'tecnico_nome', s.retirada_tecnico_nome,
        'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || coalesce(s.retirada_tecnico_nome || ' (sem cadastro)', 'técnico não cadastrado'),
                                s.observacao, v_obs),
        'itens', v_itens));

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data',
        'modo_envio', case when s.tipo = 'envio_dispositivo' then coalesce(nullif(p->>'modo_envio',''), 'correios') else p->>'modo_envio' end,
        'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- solicitacao_acoes: + contador (no fim)
create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','aguardando_nf','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))
          and (fn_perfil()::text = 'admin' or fn_itens_faltando(s) = '[]'::jsonb)) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid()) and s.tipo <> 'envio_dispositivo') as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','aguardando_nf') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       fn_pode_editar_envio(s) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.marcar_item_separado(bigint, boolean) from public, anon;
grant execute on function public.marcar_item_separado(bigint, boolean), public.concluir_separacao(bigint),
  public.atender_solicitacao(bigint, jsonb) to authenticated;


-- ================================================================ atualizar_ajustes9
-- Ajustes 9: o líder de estoque assume na etapa final; voltar etapa; retirada com "Aguardando retirada".
-- Rode uma vez depois de atualizar_checklist_separacao.sql. Idempotente.
--  - O valor novo do status (aguardando_retirada) entra antes do begin: o Postgres só usa valor novo de enum depois do commit.
--  - concluir_separacao vale para envio e retirada: envio -> aguardando_nf, retirada -> aguardando_retirada, e o
--    responsável passa a ser o líder de estoque ativo (o primeiro por nome; sem líder, fica quem era).
--  - confirmar_retirada (líder ou admin): corrige o técnico, se preciso, e só então debita o estoque.
--  - voltar_etapa (líder, admin ou responsável): aguardando_* -> em_producao; em_producao -> aberta.
--  - Trajeto: troca para o líder, "Voltou para ..." e "Retirada confirmada por X (técnico Y)".
alter type status_solicitacao add value if not exists 'aguardando_retirada' before 'atendida';


-- ---------------------------------------------------------------- Líder de estoque ativo (o primeiro por nome)
create or replace function public.fn_lider_estoque() returns uuid
language sql stable security definer set search_path = public as $$
  select id from usuario where ativo and perfil::text = 'lider_estoque' order by nome, id limit 1
$$;

-- Eventos da auditoria que entram no trajeto (troca para o líder e voltar etapa).
create or replace function public.fn_eventos_solicitacao(p_sol bigint)
returns table (quando timestamptz, usuario_id uuid, acao text, antes jsonb, depois jsonb)
language sql stable security definer set search_path = public as $$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA')
$$;

-- ---------------------------------------------------------------- Responsável e cancelar: + aguardando_retirada
create or replace function public.definir_responsavel(p_solicitacao bigint, p_usuario uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf','aguardando_retirada') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text not in ('admin','operador','lider_estoque') then
    raise exception 'O responsável precisa ser administrador, operador ou líder de estoque ativo';
  end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $$;

create or replace function public.fn_pode_cancelar(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.status::text in ('aberta','em_producao','aguardando_nf','aguardando_retirada')
    and (fn_perfil()::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = auth.uid())), false)
$$;

create or replace function public.cancelar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = p_id for update;
  if not found or s.status::text not in ('aberta','em_producao','aguardando_nf','aguardando_retirada') then
    raise exception 'Solicitação não está em andamento';
  end if;
  if not fn_pode_cancelar(s) then
    raise exception 'Só o responsável ou o administrador pode cancelar.' using errcode = '42501';
  end if;
  update solicitacao set status = 'cancelada' where id = p_id;
end $$;

-- ---------------------------------------------------------------- Separação concluída (envio e retirada)
create or replace function public.concluir_separacao(p_solicitacao bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer; v_antes uuid; v_novo uuid;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador, operador ou líder de estoque concluem a separação' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo not in ('envio_dispositivo','separacao_retirada') then
    raise exception 'Só envio de dispositivo e separação para retirada têm a etapa Separação concluída';
  end if;
  if s.status::text <> 'em_producao' then raise exception 'A solicitação não está em produção'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de origem (%) dá andamento a esta solicitação',
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  if s.responsavel_id is not null and s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode concluir a separação. Assuma a solicitação.' using errcode = '42501';
  end if;
  if exists (select 1 from solicitacao_item where solicitacao_id = p_solicitacao and not separado) then
    raise exception 'Marque todos os itens como separados antes de concluir';
  end if;

  v_antes := coalesce(s.responsavel_id, auth.uid());
  v_novo := coalesce(fn_lider_estoque(), v_antes);
  update solicitacao
     set status = (case when s.tipo = 'envio_dispositivo' then 'aguardando_nf' else 'aguardando_retirada' end)::status_solicitacao,
         separado_por = auth.uid(), separado_em = now(), responsavel_id = v_novo
   where id = p_solicitacao;
  if v_novo is distinct from v_antes then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL_LIDER',
            jsonb_build_object('responsavel_id', v_antes), jsonb_build_object('responsavel_id', v_novo));
  end if;
end $$;

-- ---------------------------------------------------------------- Confirmar retirada (líder de estoque ou administrador)
-- Técnico opcional: p_tecnico_id (cadastrado, ativo e com carro) ou p_tecnico_nao_cadastrado=true com nome opcional.
-- Sem nenhum dos dois, vale o técnico da solicitação. Debita o estoque e encerra (atendida).
create or replace function public.confirmar_retirada(p_solicitacao bigint, p_tecnico_id integer default null,
                                                     p_tecnico_nome text default null, p_tecnico_nao_cadastrado boolean default null)
returns bigint
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_mov bigint; v_nome text := nullif(btrim(p_tecnico_nome), '');
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque') then
    raise exception 'Só o líder de estoque ou o administrador confirma a retirada' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'separacao_retirada' then raise exception 'Só separação para retirada tem Confirmar retirada'; end if;
  if s.status::text <> 'aguardando_retirada' then raise exception 'A solicitação não está aguardando retirada'; end if;

  if p_tecnico_id is not null then
    if not exists (select 1 from tecnico where id = p_tecnico_id and ativo) then raise exception 'Técnico inválido'; end if;
    if not exists (select 1 from local where tecnico_id = p_tecnico_id and tipo = 'tecnico') then
      raise exception 'Este técnico não tem estoque (carro) cadastrado';
    end if;
    update solicitacao set retirada_tecnico_id = p_tecnico_id, retirada_tecnico_nome = null, tecnico_nao_cadastrado = false
     where id = p_solicitacao;
  elsif coalesce(p_tecnico_nao_cadastrado, false) or v_nome is not null then
    update solicitacao set retirada_tecnico_id = null, retirada_tecnico_nome = v_nome, tecnico_nao_cadastrado = true
     where id = p_solicitacao;
  end if;

  perform set_config('estoque.confirmar_retirada', 'on', true);
  v_mov := atender_solicitacao(p_solicitacao, '{}'::jsonb);
  perform set_config('estoque.confirmar_retirada', '', true);
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Voltar uma etapa (líder, admin ou responsável)
create or replace function public.voltar_etapa(p_solicitacao bigint, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_para text; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text in ('atendida','cancelada') then raise exception 'Solicitação encerrada não volta etapa'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável volta a etapa' using errcode = '42501';
  end if;

  if s.status::text in ('aguardando_nf','aguardando_retirada') then
    -- Volta para a separação: o responsável volta a ser quem separou; o checklist continua marcado.
    -- A NF já anexada continua no Storage, mas sai da solicitação.
    v_para := 'em_producao';
    v_resp := coalesce(s.separado_por, s.responsavel_id);
    update solicitacao set status = 'em_producao', responsavel_id = v_resp, separado_por = null, separado_em = null,
                           nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null
     where id = p_solicitacao;
  elsif s.status::text = 'em_producao' then
    -- Desfaz o aceite: sem responsável e com o checklist desmarcado.
    v_para := 'aberta';
    v_resp := null;
    update solicitacao set status = 'aberta', responsavel_id = null, aceito_por = null, aceito_em = null,
                           prazo_producao = null, aceita_em_compra = false
     where id = p_solicitacao;
    update solicitacao_item set separado = false, separado_por = null, separado_em = null where solicitacao_id = p_solicitacao;
  else
    raise exception 'A solicitação já está na primeira etapa';
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'VOLTAR_ETAPA',
          jsonb_build_object('status', s.status::text, 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', v_para, 'responsavel_id', v_resp, 'motivo', nullif(btrim(p_motivo), '')));
end $$;

-- ---------------------------------------------------------------- atender_solicitacao (retirada só por confirmar_retirada)
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb; v_falta text;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
  v_rastreio text := nullif(btrim(p->>'codigo_rastreio'), '');
  v_concluir boolean := coalesce(current_setting('estoque.concluir_envio', true), '') = 'on'
                        or coalesce(current_setting('estoque.confirmar_retirada', true), '') = 'on';
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  -- Envio de dispositivo só encerra por concluir_envio (líder de estoque ou administrador, com NF).
  if s.tipo = 'envio_dispositivo' and not v_concluir then
    raise exception 'Envio de dispositivo: use Separação concluída e depois Concluir envio (líder de estoque ou administrador)';
  end if;
  -- Separação para retirada só encerra por confirmar_retirada (líder de estoque ou administrador).
  if s.tipo = 'separacao_retirada' and not v_concluir then
    raise exception 'Retirada: use Separação concluída e depois Confirmar retirada (líder de estoque ou administrador)';
  end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf','aguardando_retirada') then raise exception 'Solicitação já encerrada'; end if;
  if v_concluir then
    if s.status::text not in ('aguardando_nf','aguardando_retirada') then raise exception 'A separação ainda não foi concluída'; end if;
  elsif s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  -- Só o responsável encerra. Sem responsável (antigas): quem encerra vira o responsável.
  if v_concluir then
    null;  -- concluir_envio: líder de estoque ou administrador
  elsif s.responsavel_id is null then
    update solicitacao set responsavel_id = auth.uid() where id = p_id;
    s.responsavel_id := auth.uid();
  elsif s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode encerrar. Assuma a solicitação para encerrar.' using errcode = '42501';
  end if;

  -- Separação para retirada: todos os itens marcados no checklist.
  if s.tipo = 'separacao_retirada' then
    if exists (select 1 from solicitacao_item where solicitacao_id = p_id and not separado) then
      raise exception 'Marque todos os itens como separados antes de concluir';
    end if;
end if;

  -- Envio de dispositivo: rastreio e endereço completos para encerrar.
  if s.tipo = 'envio_dispositivo' then
    if v_rastreio is null then raise exception 'Informe o código de rastreio'; end if;
    if coalesce(s.endereco_indefinido, false) then
      update solicitacao set
        endereco_indefinido = false,
        envio_remetente = nullif(btrim(p->>'envio_remetente'), ''), envio_cep = nullif(btrim(p->>'envio_cep'), ''),
        envio_rua = nullif(btrim(p->>'envio_rua'), ''), envio_numero = nullif(btrim(p->>'envio_numero'), ''),
        envio_complemento = nullif(btrim(p->>'envio_complemento'), ''), envio_bairro = nullif(btrim(p->>'envio_bairro'), ''),
        envio_cidade = nullif(btrim(p->>'envio_cidade'), ''), envio_uf = upper(nullif(btrim(p->>'envio_uf'), ''))
       where id = p_id
      returning * into s;
    end if;
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', s.envio_remetente), ('CEP', s.envio_cep), ('rua', s.envio_rua), ('número', s.envio_numero),
      ('cidade', s.envio_cidade), ('UF', s.envio_uf)) as c(r, v)
     where c.v is null;
    if v_falta is not null then raise exception 'Preencha o endereço de entrega (%) para encerrar o envio', v_falta; end if;
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id;
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id;

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'tecnico',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data', 'modo_envio', 'tecnico', 'tecnico_nao_cadastrado', true, 'tecnico_nome', s.retirada_tecnico_nome,
        'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || coalesce(s.retirada_tecnico_nome || ' (sem cadastro)', 'técnico não cadastrado'),
                                s.observacao, v_obs),
        'itens', v_itens));

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data',
        'modo_envio', case when s.tipo = 'envio_dispositivo' then coalesce(nullif(p->>'modo_envio',''), 'correios') else p->>'modo_envio' end,
        'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  update solicitacao set status = 'atendida', movimentacao_id = v_mov where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Views (colunas novas no fim)
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra pelo admin)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case when e.acao = 'VOLTAR_ETAPA' then 'voltou_etapa' else 'responsavel_trocado' end, e.quando,
         case when e.acao = 'VOLTAR_ETAPA' then 7 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','aguardando_nf','aguardando_retirada','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))
          and (fn_perfil()::text = 'admin' or fn_itens_faltando(s) = '[]'::jsonb)) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid()) and s.tipo not in ('envio_dispositivo','separacao_retirada')) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','aguardando_nf','aguardando_retirada') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       fn_pode_editar_envio(s) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','aguardando_nf','aguardando_retirada') and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_voltar
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_lider_estoque() from public, anon, authenticated;
revoke execute on function public.fn_eventos_solicitacao(bigint), public.confirmar_retirada(bigint, integer, text, boolean),
  public.voltar_etapa(bigint, text) from public, anon;
grant execute on function public.fn_eventos_solicitacao(bigint), public.confirmar_retirada(bigint, integer, text, boolean),
  public.voltar_etapa(bigint, text), public.concluir_separacao(bigint), public.atender_solicitacao(bigint, jsonb),
  public.definir_responsavel(bigint, uuid), public.cancelar_solicitacao(bigint), public.fn_pode_cancelar(solicitacao)
  to authenticated;

-- ================================================================ atualizar_ajustes10
-- Ajustes 10: marcação "NF solicitada" em Aguardando NF; em Aguardando NF o responsável é sempre um líder de estoque.
-- Rode uma vez depois de atualizar_ajustes9.sql. Idempotente.
--  - solicitacao.nf_solicitada/_por/_em e a RPC marcar_nf_solicitada (líder, admin ou responsável; só em aguardando_nf).
--  - voltar_etapa que sai de aguardando_nf limpa a marcação.
--  - definir_responsavel em aguardando_nf só aceita líder de estoque.
--  - Trajeto: "NF solicitada, por X" / "NF solicitada desmarcada, por X".
--  - concluir_envio já recusa sem o arquivo no bucket notas-fiscais (sem mudança).

alter table public.solicitacao add column if not exists nf_solicitada boolean not null default false;
alter table public.solicitacao add column if not exists nf_solicitada_por uuid;
alter table public.solicitacao add column if not exists nf_solicitada_em timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'solicitacao_nf_solicitada_por_fkey') then
    alter table public.solicitacao add constraint solicitacao_nf_solicitada_por_fkey
      foreign key (nf_solicitada_por) references public.usuario(id);
  end if;
end $$;

-- ---------------------------------------------------------------- Marcar / desmarcar "NF solicitada"
create or replace function public.marcar_nf_solicitada(p_solicitacao bigint, p_valor boolean) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v boolean := coalesce(p_valor, false);
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aguardando_nf' then raise exception 'Só em Aguardando NF dá para marcar NF solicitada'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável marca NF solicitada' using errcode = '42501';
  end if;
  if s.nf_solicitada = v then return; end if;
  update solicitacao
     set nf_solicitada = v,
         nf_solicitada_por = case when v then auth.uid() end,
         nf_solicitada_em = case when v then now() end
   where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'NF_SOLICITADA',
          jsonb_build_object('nf_solicitada', s.nf_solicitada), jsonb_build_object('nf_solicitada', v));
end $$;

create or replace function public.fn_eventos_solicitacao(p_sol bigint)
returns table (quando timestamptz, usuario_id uuid, acao text, antes jsonb, depois jsonb)
language sql stable security definer set search_path = public as $$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA','NF_SOLICITADA')
$$;

create or replace function public.definir_responsavel(p_solicitacao bigint, p_usuario uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf','aguardando_retirada') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text not in ('admin','operador','lider_estoque') then
    raise exception 'O responsável precisa ser administrador, operador ou líder de estoque ativo';
  end if;
  if s.status::text = 'aguardando_nf' and u.perfil::text <> 'lider_estoque' then
    raise exception 'Em Aguardando NF o responsável é o líder de estoque.';
  end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $$;

create or replace function public.voltar_etapa(p_solicitacao bigint, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_para text; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text in ('atendida','cancelada') then raise exception 'Solicitação encerrada não volta etapa'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável volta a etapa' using errcode = '42501';
  end if;

  if s.status::text in ('aguardando_nf','aguardando_retirada') then
    -- Volta para a separação: o responsável volta a ser quem separou; o checklist continua marcado.
    -- A NF já anexada continua no Storage, mas sai da solicitação.
    v_para := 'em_producao';
    v_resp := coalesce(s.separado_por, s.responsavel_id);
    update solicitacao set status = 'em_producao', responsavel_id = v_resp, separado_por = null, separado_em = null,
                           nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                           nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null
     where id = p_solicitacao;
  elsif s.status::text = 'em_producao' then
    -- Desfaz o aceite: sem responsável e com o checklist desmarcado.
    v_para := 'aberta';
    v_resp := null;
    update solicitacao set status = 'aberta', responsavel_id = null, aceito_por = null, aceito_em = null,
                           prazo_producao = null, aceita_em_compra = false
     where id = p_solicitacao;
    update solicitacao_item set separado = false, separado_por = null, separado_em = null where solicitacao_id = p_solicitacao;
  else
    raise exception 'A solicitação já está na primeira etapa';
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'VOLTAR_ETAPA',
          jsonb_build_object('status', s.status::text, 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', v_para, 'responsavel_id', v_resp, 'motivo', nullif(btrim(p_motivo), '')));
end $$;

create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra pelo admin)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'NF_SOLICITADA' then 5 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','aguardando_nf','aguardando_retirada','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))
          and (fn_perfil()::text = 'admin' or fn_itens_faltando(s) = '[]'::jsonb)) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid()) and s.tipo not in ('envio_dispositivo','separacao_retirada')) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','aguardando_nf','aguardando_retirada') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       fn_pode_editar_envio(s) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','aguardando_nf','aguardando_retirada') and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_marcar_nf_solicitada
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.marcar_nf_solicitada(bigint, boolean) from public, anon;
grant execute on function public.marcar_nf_solicitada(bigint, boolean), public.fn_eventos_solicitacao(bigint),
  public.definir_responsavel(bigint, uuid), public.voltar_etapa(bigint, text) to authenticated;

-- ================================================================ atualizar_ajustes11
-- Ajustes 11: Encerrar parcialmente. O responsável segue só com os itens marcados; ao concluir, debita só eles
-- e a solicitação fica "Encerrada parcialmente" até alguém retomar o restante.
-- Rode uma vez depois de atualizar_ajustes10.sql. Idempotente.
--  - O valor novo do status (encerrada_parcial) entra antes do begin: o Postgres só usa valor novo de enum depois do commit.
--  - solicitacao_item.atendido/atendido_em/atendido_movimentacao_id: linha já debitada em alguma entrega.
--  - solicitacao.parcial (a entrega atual leva só os marcados) e primeira_separacao_em (SLA pela primeira separação).
--  - solicitacao_entrega: uma linha por entrega (envio ou retirada), com a NF e o rastreio de cada uma.
--  - concluir_separacao_parcial e retomar_restante; concluir_envio/confirmar_retirada debitam só o separado e não atendido.
alter type status_solicitacao add value if not exists 'encerrada_parcial' before 'atendida';


alter table public.solicitacao_item add column if not exists atendido boolean not null default false;
alter table public.solicitacao_item add column if not exists atendido_em timestamptz;
alter table public.solicitacao_item add column if not exists atendido_movimentacao_id bigint references public.movimentacao(id);
alter table public.solicitacao add column if not exists parcial boolean not null default false;
alter table public.solicitacao add column if not exists primeira_separacao_em timestamptz;

-- Já atendidas: todas as linhas contam como entregues. Antigas: primeira separação = separado_em.
update public.solicitacao_item i set atendido = true, atendido_em = s.finalizado_em, atendido_movimentacao_id = s.movimentacao_id
  from public.solicitacao s
 where s.id = i.solicitacao_id and s.status::text = 'atendida' and not i.atendido;
update public.solicitacao set primeira_separacao_em = separado_em where primeira_separacao_em is null and separado_em is not null;

create table if not exists public.solicitacao_entrega (
  id              bigint generated by default as identity primary key,
  solicitacao_id  bigint not null references public.solicitacao(id),
  movimentacao_id bigint references public.movimentacao(id),
  itens           integer not null,
  total           integer not null,
  parcial         boolean not null default false,
  nf_numero       text,
  nf_arquivo      text,
  codigo_rastreio text,
  por             uuid references public.usuario(id),
  em              timestamptz not null default now()
);
create index if not exists solicitacao_entrega_sol_idx on public.solicitacao_entrega (solicitacao_id);
create index if not exists solicitacao_entrega_mov_idx on public.solicitacao_entrega (movimentacao_id);
alter table public.solicitacao_entrega enable row level security;
drop policy if exists solicitacao_entrega_ler on public.solicitacao_entrega;
create policy solicitacao_entrega_ler on public.solicitacao_entrega for select to authenticated
  using (exists (select 1 from public.solicitacao s where s.id = solicitacao_id));
revoke all on public.solicitacao_entrega from public, anon, authenticated;
grant select on public.solicitacao_entrega to authenticated;

-- ---------------------------------------------------------------- Cancelar: + encerrada_parcial (cancela só o restante)
create or replace function public.fn_pode_cancelar(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.status::text in ('aberta','em_producao','aguardando_nf','aguardando_retirada','encerrada_parcial')
    and (fn_perfil()::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = auth.uid())), false)
$$;

create or replace function public.cancelar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = p_id for update;
  if not found or s.status::text not in ('aberta','em_producao','aguardando_nf','aguardando_retirada','encerrada_parcial') then
    raise exception 'Solicitação não está em andamento';
  end if;
  if not fn_pode_cancelar(s) then
    raise exception 'Só o responsável ou o administrador pode cancelar.' using errcode = '42501';
  end if;
  update solicitacao set status = 'cancelada' where id = p_id;
end $$;

-- ---------------------------------------------------------------- Separação concluída: normal e parcial
create or replace function public.fn_concluir_separacao(p_solicitacao bigint, p_parcial boolean, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer; v_antes uuid; v_novo uuid; v_total integer; v_marc integer;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador, operador ou líder de estoque concluem a separação' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo not in ('envio_dispositivo','separacao_retirada') then
    raise exception 'Só envio de dispositivo e separação para retirada têm a etapa Separação concluída';
  end if;
  if s.status::text <> 'em_producao' then raise exception 'A solicitação não está em produção'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de origem (%) dá andamento a esta solicitação',
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  if s.responsavel_id is not null and s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode concluir a separação. Assuma a solicitação.' using errcode = '42501';
  end if;
  -- Linhas já entregues (atendido) ficam fora: valem só as pendentes.
  select count(*), count(*) filter (where separado) into v_total, v_marc
    from solicitacao_item where solicitacao_id = p_solicitacao and not atendido;
  if p_parcial then
    if v_marc = 0 then raise exception 'Marque pelo menos 1 item para encerrar parcialmente'; end if;
    if v_marc = v_total then raise exception 'Todos os itens estão marcados: use Separação concluída'; end if;
  elsif v_marc < v_total then
    raise exception 'Marque todos os itens como separados antes de concluir';
  end if;

  v_antes := coalesce(s.responsavel_id, auth.uid());
  v_novo := coalesce(fn_lider_estoque(), v_antes);
  update solicitacao
     set status = (case when s.tipo = 'envio_dispositivo' then 'aguardando_nf' else 'aguardando_retirada' end)::status_solicitacao,
         separado_por = auth.uid(), separado_em = now(), responsavel_id = v_novo,
         parcial = p_parcial, primeira_separacao_em = coalesce(primeira_separacao_em, now())
   where id = p_solicitacao;
  if p_parcial then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_solicitacao::text, 'SEPARACAO_PARCIAL', null,
            jsonb_build_object('itens', v_marc, 'total', v_total, 'motivo', nullif(btrim(p_motivo), '')));
  end if;
  if v_novo is distinct from v_antes then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL_LIDER',
            jsonb_build_object('responsavel_id', v_antes), jsonb_build_object('responsavel_id', v_novo));
  end if;
end $$;

create or replace function public.concluir_separacao(p_solicitacao bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform fn_concluir_separacao(p_solicitacao, false, null);
end $$;

-- Segue só com os itens marcados (pelo menos 1 marcado e pelo menos 1 sem marcar, entre os não entregues).
create or replace function public.concluir_separacao_parcial(p_solicitacao bigint, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform fn_concluir_separacao(p_solicitacao, true, p_motivo);
end $$;

-- ---------------------------------------------------------------- Retomar o restante (líder, admin ou responsável)
create or replace function public.retomar_restante(p_solicitacao bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'encerrada_parcial' then raise exception 'A solicitação não está encerrada parcialmente'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável retoma o restante' using errcode = '42501';
  end if;
  -- As entregas anteriores (movimentações, NFs e rastreios) ficam em solicitacao_entrega e na auditoria.
  v_resp := coalesce(s.separado_por, auth.uid());
  update solicitacao set status = 'em_producao', responsavel_id = v_resp, parcial = false, movimentacao_id = null,
                         separado_por = null, separado_em = null,
                         nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                         nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null
   where id = p_solicitacao;
  update solicitacao_item set separado = false, separado_por = null, separado_em = null
   where solicitacao_id = p_solicitacao and not atendido;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RETOMAR_RESTANTE',
          jsonb_build_object('status', 'encerrada_parcial', 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', 'em_producao', 'responsavel_id', v_resp));
end $$;

-- ---------------------------------------------------------------- Checklist: linha entregue não é remarcada
create or replace function public.marcar_item_separado(p_item bigint, p_marcado boolean) returns void
language plpgsql security definer set search_path = public as $$
declare i solicitacao_item; s solicitacao; v_marca boolean := coalesce(p_marcado, false);
begin
  select * into i from solicitacao_item where id = p_item;
  if not found then raise exception 'Item não encontrado'; end if;
  select * into s from solicitacao where id = i.solicitacao_id for update;
  if fn_perfil() is null or not (fn_perfil()::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o responsável marca os itens separados. Assuma a solicitação.' using errcode = '42501';
  end if;
  if s.status::text <> 'em_producao' then raise exception 'A separação só é marcada com a solicitação em produção'; end if;
  if i.atendido then raise exception 'Este item já foi entregue'; end if;
  update solicitacao_item set separado = v_marca,
         separado_por = case when v_marca then auth.uid() end,
         separado_em  = case when v_marca then now() end
   where id = p_item;
end $$;

-- ---------------------------------------------------------------- atender_solicitacao: só o separado e não entregue
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_status text; v_qtd integer; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb; v_falta text;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
  v_rastreio text := nullif(btrim(p->>'codigo_rastreio'), '');
  v_concluir boolean := coalesce(current_setting('estoque.concluir_envio', true), '') = 'on'
                        or coalesce(current_setting('estoque.confirmar_retirada', true), '') = 'on';
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  -- Envio de dispositivo só encerra por concluir_envio (líder de estoque ou administrador, com NF).
  if s.tipo = 'envio_dispositivo' and not v_concluir then
    raise exception 'Envio de dispositivo: use Separação concluída e depois Concluir envio (líder de estoque ou administrador)';
  end if;
  -- Separação para retirada só encerra por confirmar_retirada (líder de estoque ou administrador).
  if s.tipo = 'separacao_retirada' and not v_concluir then
    raise exception 'Retirada: use Separação concluída e depois Confirmar retirada (líder de estoque ou administrador)';
  end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf','aguardando_retirada') then raise exception 'Solicitação já encerrada'; end if;
  if v_concluir then
    if s.status::text not in ('aguardando_nf','aguardando_retirada') then raise exception 'A separação ainda não foi concluída'; end if;
  elsif s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  -- Só o responsável encerra. Sem responsável (antigas): quem encerra vira o responsável.
  if v_concluir then
    null;  -- concluir_envio: líder de estoque ou administrador
  elsif s.responsavel_id is null then
    update solicitacao set responsavel_id = auth.uid() where id = p_id;
    s.responsavel_id := auth.uid();
  elsif s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode encerrar. Assuma a solicitação para encerrar.' using errcode = '42501';
  end if;

  -- Separação para retirada: todos os itens marcados no checklist.
  if s.tipo = 'separacao_retirada' then
    if not s.parcial and exists (select 1 from solicitacao_item where solicitacao_id = p_id and not separado and not atendido) then
      raise exception 'Marque todos os itens como separados antes de concluir';
    end if;
end if;

  -- Envio de dispositivo: rastreio e endereço completos para encerrar.
  if s.tipo = 'envio_dispositivo' then
    if v_rastreio is null then raise exception 'Informe o código de rastreio'; end if;
    if coalesce(s.endereco_indefinido, false) then
      update solicitacao set
        endereco_indefinido = false,
        envio_remetente = nullif(btrim(p->>'envio_remetente'), ''), envio_cep = nullif(btrim(p->>'envio_cep'), ''),
        envio_rua = nullif(btrim(p->>'envio_rua'), ''), envio_numero = nullif(btrim(p->>'envio_numero'), ''),
        envio_complemento = nullif(btrim(p->>'envio_complemento'), ''), envio_bairro = nullif(btrim(p->>'envio_bairro'), ''),
        envio_cidade = nullif(btrim(p->>'envio_cidade'), ''), envio_uf = upper(nullif(btrim(p->>'envio_uf'), ''))
       where id = p_id
      returning * into s;
    end if;
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', s.envio_remetente), ('CEP', s.envio_cep), ('rua', s.envio_rua), ('número', s.envio_numero),
      ('cidade', s.envio_cidade), ('UF', s.envio_uf)) as c(r, v)
     where c.v is null;
    if v_falta is not null then raise exception 'Preencha o endereço de entrega (%) para encerrar o envio', v_falta; end if;
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id
         and not atendido and (not v_concluir or separado);
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id
         and not atendido and (not v_concluir or separado);

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'tecnico',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data', 'modo_envio', 'tecnico', 'tecnico_nao_cadastrado', true, 'tecnico_nome', s.retirada_tecnico_nome,
        'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || coalesce(s.retirada_tecnico_nome || ' (sem cadastro)', 'técnico não cadastrado'),
                                s.observacao, v_obs),
        'itens', v_itens));

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data',
        'modo_envio', case when s.tipo = 'envio_dispositivo' then coalesce(nullif(p->>'modo_envio',''), 'correios') else p->>'modo_envio' end,
        'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  -- Marca as linhas entregues; sobrando alguma, fica encerrada parcialmente.
  update solicitacao_item set atendido = true, atendido_em = now(), atendido_movimentacao_id = v_mov
   where solicitacao_id = p_id and not atendido and (not v_concluir or separado);
  get diagnostics v_qtd = row_count;
  if v_concluir and v_qtd = 0 then raise exception 'Nenhum item separado para entregar'; end if;
  v_status := case when exists (select 1 from solicitacao_item where solicitacao_id = p_id and not atendido)
                   then 'encerrada_parcial' else 'atendida' end;
  if v_concluir then
    insert into solicitacao_entrega (solicitacao_id, movimentacao_id, itens, total, parcial, por)
    values (p_id, v_mov, v_qtd, (select count(*) from solicitacao_item where solicitacao_id = p_id),
            v_status = 'encerrada_parcial', auth.uid());
  end if;
  update solicitacao set status = v_status::status_solicitacao, movimentacao_id = v_mov, parcial = false where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- concluir_envio: NF e rastreio também na entrega
create or replace function public.concluir_envio(p_solicitacao bigint, p_nf_numero text, p_nf_arquivo text,
                                                 p_rastreio text, p_endereco jsonb default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint;
  v_nf text := nullif(btrim(p_nf_numero), '');
  v_arq text := nullif(btrim(p_nf_arquivo), '');
  v_ras text := nullif(btrim(p_rastreio), '');
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque') then
    raise exception 'Só o líder de estoque ou o administrador conclui o envio' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'envio_dispositivo' then raise exception 'Só envio de dispositivo é concluído com NF'; end if;
  if s.status::text <> 'aguardando_nf' then raise exception 'A solicitação não está aguardando NF'; end if;
  if v_nf is null then raise exception 'Informe o número da NF'; end if;
  if v_ras is null then raise exception 'Informe o código de rastreio'; end if;
  if v_arq is null or v_arq not like 'solicitacao/' || s.id || '/%'
     or not exists (select 1 from storage.objects o where o.bucket_id = 'notas-fiscais' and o.name = v_arq) then
    raise exception 'Anexe a NF (PDF ou imagem) antes de concluir';
  end if;

  perform set_config('estoque.concluir_envio', 'on', true);
  v_mov := atender_solicitacao(p_solicitacao, coalesce(p_endereco, '{}'::jsonb) || jsonb_build_object('codigo_rastreio', v_ras));
  perform set_config('estoque.concluir_envio', '', true);

  update solicitacao set nf_numero = v_nf, nf_arquivo = v_arq, nf_anexada_por = auth.uid(), nf_anexada_em = now()
   where id = p_solicitacao;
  update movimentacao set numero_nf = v_nf, nf_arquivo = v_arq where id = v_mov;
  update solicitacao_entrega set nf_numero = v_nf, nf_arquivo = v_arq, codigo_rastreio = v_ras where movimentacao_id = v_mov;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- voltar_etapa: limpa parcial; não volta de encerrada_parcial
create or replace function public.voltar_etapa(p_solicitacao bigint, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_para text; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text = 'encerrada_parcial' then raise exception 'Encerrada parcialmente: use Retomar restante'; end if;
  if s.status::text in ('atendida','cancelada') then raise exception 'Solicitação encerrada não volta etapa'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável volta a etapa' using errcode = '42501';
  end if;

  if s.status::text in ('aguardando_nf','aguardando_retirada') then
    -- Volta para a separação: o responsável volta a ser quem separou; o checklist continua marcado.
    -- A NF já anexada continua no Storage, mas sai da solicitação.
    v_para := 'em_producao';
    v_resp := coalesce(s.separado_por, s.responsavel_id);
    update solicitacao set status = 'em_producao', responsavel_id = v_resp, separado_por = null, separado_em = null,
                           nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                           nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null, parcial = false,
                           primeira_separacao_em = case when exists (select 1 from solicitacao_item where solicitacao_id = p_solicitacao and atendido)
                                                        then primeira_separacao_em end
     where id = p_solicitacao;
  elsif s.status::text = 'em_producao' then
    -- Desfaz o aceite: sem responsável e com o checklist desmarcado.
    v_para := 'aberta';
    v_resp := null;
    update solicitacao set status = 'aberta', responsavel_id = null, aceito_por = null, aceito_em = null,
                           prazo_producao = null, aceita_em_compra = false
     where id = p_solicitacao;
    update solicitacao_item set separado = false, separado_por = null, separado_em = null where solicitacao_id = p_solicitacao and not atendido;
  else
    raise exception 'A solicitação já está na primeira etapa';
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'VOLTAR_ETAPA',
          jsonb_build_object('status', s.status::text, 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', v_para, 'responsavel_id', v_resp, 'motivo', nullif(btrim(p_motivo), '')));
end $$;

create or replace function public.fn_eventos_solicitacao(p_sol bigint)
returns table (quando timestamptz, usuario_id uuid, acao text, antes jsonb, depois jsonb)
language sql stable security definer set search_path = public as $$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA','NF_SOLICITADA','SEPARACAO_PARCIAL','RETOMAR_RESTANTE')
$$;

-- ---------------------------------------------------------------- Views (colunas novas no fim)
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra pelo admin)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
                            or s.id = (select e.solicitacao_id from solicitacao_entrega e where e.movimentacao_id = m.id)
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null and not s.parcial and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada'
              when 'SEPARACAO_PARCIAL' then 'separacao_parcial' when 'RETOMAR_RESTANTE' then 'restante_retomado' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'NF_SOLICITADA' then 5 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'RETOMAR_RESTANTE'
              then 'Restante retomado, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, e.movimentacao_id, 'entrega_parcial', e.em, 6, e.por, fn_nome_usuario(e.por),
         'Entrega parcial: ' || e.itens || ' de ' || e.total || ' itens'
           || coalesce(' · NF nº ' || e.nf_numero, '') || ', por ' || coalesce(fn_nome_usuario(e.por), '?'),
         null, null, null, null, e.codigo_rastreio, null, e.nf_arquivo
    from solicitacao_entrega e join solicitacao s on s.id = e.solicitacao_id where e.parcial
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','aguardando_nf','aguardando_retirada','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))
          and (fn_perfil()::text = 'admin' or fn_itens_faltando(s) = '[]'::jsonb)) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid()) and s.tipo not in ('envio_dispositivo','separacao_retirada')) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','aguardando_nf','aguardando_retirada') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       fn_pode_editar_envio(s) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','aguardando_nf','aguardando_retirada') and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_concluir_separacao(bigint, boolean, text) from public, anon, authenticated;
revoke execute on function public.concluir_separacao_parcial(bigint, text), public.retomar_restante(bigint) from public, anon;
grant execute on function public.concluir_separacao_parcial(bigint, text), public.retomar_restante(bigint),
  public.concluir_separacao(bigint), public.atender_solicitacao(bigint, jsonb), public.marcar_item_separado(bigint, boolean),
  public.concluir_envio(bigint, text, text, text, jsonb), public.voltar_etapa(bigint, text), public.fn_eventos_solicitacao(bigint),
  public.cancelar_solicitacao(bigint), public.fn_pode_cancelar(solicitacao) to authenticated;

-- ================================================================ atualizar_ajustes12
-- Ajustes 12: tipo Separação (etapa Separados e definir_destino), Em compra aceito por admin/líder/operador,
-- perfil ServiceDesk (= agendamento + definir destino), rótulos Envio/Retirada/Separação.
-- Rode uma vez depois de atualizar_ajustes11.sql. Idempotente.
--  - Valores novos de enum (servicedesk, separado) entram antes do begin: o Postgres só usa valor novo depois do commit.
--  - solicitacao.origem_separacao: a solicitação nasceu como Separação (o tipo efetivo muda no definir_destino).
--  - Técnico: o banco continua aceitando o perfil (técnicos existentes e testes); só a tela deixa de oferecer.
--  - Saldo 0: a view saldo não esconde linhas zeradas; item que nunca teve movimento não tem linha (a tela junta com o catálogo).
alter type perfil_acesso add value if not exists 'servicedesk';
alter type status_solicitacao add value if not exists 'separado' before 'aguardando_nf';


alter table public.solicitacao add column if not exists origem_separacao boolean not null default false;
alter table public.solicitacao drop constraint if exists solicitacao_tipo_valido;
alter table public.solicitacao add constraint solicitacao_tipo_valido
  check (tipo in ('transferencia', 'enviar_cliente', 'enviar_dedicado', 'retirar_dedicado', 'legado',
                  'envio_dispositivo', 'separacao_retirada', 'separacao'));

create or replace function public.fn_rotulo_tipo_solicitacao(p text) returns text
language sql immutable set search_path = public as $$
  select case p when 'envio_dispositivo' then 'Envio' when 'separacao_retirada' then 'Retirada' when 'separacao' then 'Separação'
                when 'enviar_cliente' then 'Enviar ao cliente' when 'enviar_dedicado' then 'Enviar dedicado'
                when 'retirar_dedicado' then 'Retirar dedicado' when 'transferencia' then 'Pedido de transferência'
                else 'Solicitação' end
$$;

-- ---------------------------------------------------------------- Perfis: ServiceDesk vale como agendamento nas regras
create or replace function public.fn_perfil() returns perfil_acesso
language sql stable security definer set search_path = public as $$
  select case fn_perfil_efetivo()::text when 'lider_estoque' then 'operador'::perfil_acesso
                                      when 'servicedesk' then 'agendamento'::perfil_acesso
              else fn_perfil_efetivo() end
$$;

create or replace function public.definir_visualizacao(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_perfil text := nullif(btrim(coalesce(p->>'perfil','')), '');
  v_local integer := nullif(p->>'local_id','')::int;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
begin
  if fn_perfil_real() is distinct from 'admin' then
    raise exception 'Só o administrador pode ver como outro perfil' using errcode = '42501';
  end if;

  if v_perfil is null or v_perfil = 'admin' then
    delete from visualizacao where usuario_id = auth.uid();
    insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
    values (auth.uid(), 'visualizacao', auth.uid()::text, 'VER_COMO', jsonb_build_object('perfil', 'admin'));
    return;
  end if;

  if v_perfil not in ('operador','lider_estoque','tecnico','consulta','agendamento','servicedesk') then
    raise exception 'Perfil inválido: use operador, lider_estoque, consulta, agendamento ou servicedesk';
  end if;
  if v_perfil in ('operador','lider_estoque','agendamento','servicedesk') then
    if v_local is null or not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'Escolha o estoque fixo (por exemplo, Nova Lima ou SBC)';
    end if;
    v_tec := null;
  elsif v_perfil = 'tecnico' then
    if v_tec is null or not exists (select 1 from tecnico where id = v_tec) then raise exception 'Escolha o técnico'; end if;
    if not exists (select 1 from local where tecnico_id = v_tec) then
      raise exception 'Este técnico não tem estoque (carro) cadastrado';
    end if;
    select l.base_id into v_local from local l where l.tecnico_id = v_tec order by l.id limit 1;
  else  -- consulta
    if v_local is not null and not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'Escolha um estoque fixo';
    end if;
    v_tec := null;
  end if;

  insert into visualizacao (usuario_id, perfil, local_id, tecnico_id, atualizado_em)
  values (auth.uid(), v_perfil::perfil_acesso, v_local, v_tec, now())
  on conflict (usuario_id) do update
    set perfil = excluded.perfil, local_id = excluded.local_id, tecnico_id = excluded.tecnico_id, atualizado_em = now();
  insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
  values (auth.uid(), 'visualizacao', auth.uid()::text, 'VER_COMO',
          jsonb_build_object('perfil', v_perfil, 'local_id', v_local, 'tecnico_id', v_tec));
end $$;

create or replace function public.fn_usuario_estoque_auto() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_local integer;
begin
  if not new.ativo or new.perfil::text not in ('operador', 'lider_estoque', 'agendamento', 'servicedesk') then return new; end if;
  if (select count(*) from local where tipo = 'estoque' and ativo) <> 1 then return new; end if;
  select id into v_local from local where tipo = 'estoque' and ativo;
  insert into usuario_local (usuario_id, local_id) values (new.id, v_local) on conflict do nothing;
  return new;
end $$;

-- ---------------------------------------------------------------- Em compra (inclui Separação) e itens sem estoque no checklist
create or replace function public.fn_itens_faltando(s solicitacao) returns jsonb
language sql stable security definer set search_path = public as $$
  with ped as (
    select produto_id, condicao::text as condicao, sum(quantidade) as q
      from solicitacao_item where solicitacao_id = s.id and reservado_unidade_id is null
     group by 1, 2
  ), liv as (
    select p.produto_id, p.condicao, p.q,
           coalesce((select sum(e.delta) from efeito_estoque e
                      where e.local_id = s.origem_id and e.produto_id = p.produto_id and e.reservado_unidade_id is null
                        and (p.condicao is null or e.condicao::text = p.condicao)), 0) as livre
      from ped p
  )
  select coalesce(jsonb_agg(jsonb_build_object('produto_id', l.produto_id, 'nome', pr.nome, 'condicao', l.condicao,
                                               'pedido', l.q, 'livre', greatest(l.livre, 0), 'falta', l.q - greatest(l.livre, 0))
                            order by pr.nome, l.condicao), '[]'::jsonb)
    from liv l join produto pr on pr.id = l.produto_id
   where s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'aberta'
     and s.origem_id is not null and l.livre < l.q
$$;

create or replace function public.fn_marcar_em_compra() returns trigger
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = new.solicitacao_id;
  if s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'aberta' then
    update solicitacao set em_compra_na_criacao = (fn_itens_faltando(s) <> '[]'::jsonb) where id = s.id;
  end if;
  return null;
end $$;

-- Itens pendentes (não entregues) sem saldo livre na origem, em aberta ou em produção (aviso "sem estoque" no checklist).
create or replace function public.fn_itens_sem_estoque(s solicitacao) returns jsonb
language sql stable security definer set search_path = public as $$
  with ped as (
    select produto_id, condicao::text as condicao, sum(quantidade) as q
      from solicitacao_item where solicitacao_id = s.id and reservado_unidade_id is null and not atendido
     group by 1, 2
  ), liv as (
    select p.produto_id, p.condicao, p.q,
           coalesce((select sum(e.delta) from efeito_estoque e
                      where e.local_id = s.origem_id and e.produto_id = p.produto_id and e.reservado_unidade_id is null
                        and (p.condicao is null or e.condicao::text = p.condicao)), 0) as livre
      from ped p
  )
  select coalesce(jsonb_agg(jsonb_build_object('produto_id', l.produto_id, 'nome', pr.nome, 'condicao', l.condicao,
                                               'pedido', l.q, 'livre', greatest(l.livre, 0), 'falta', l.q - greatest(l.livre, 0))
                            order by pr.nome, l.condicao), '[]'::jsonb)
    from liv l join produto pr on pr.id = l.produto_id
   where s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text in ('aberta','em_producao')
     and s.origem_id is not null and l.livre < l.q
$$;

create or replace function public.aceitar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer; v_falta jsonb; v_em_compra boolean;
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador aceitam solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aberta' then raise exception 'Só dá para aceitar solicitação aberta'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  -- Em compra: admin, líder e operador aceitam; segue com o que tem (Encerrar parcialmente). O atender confere o saldo.
  v_falta := fn_itens_faltando(s);
  v_em_compra := v_falta <> '[]'::jsonb;
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day', responsavel_id = auth.uid(),
                         aceita_em_compra = v_em_compra
   where id = p_id;
  if v_em_compra then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_id::text, 'ACEITA_EM_COMPRA', null, jsonb_build_object('itens_faltando', v_falta));
  end if;
end $$;

-- ---------------------------------------------------------------- Criar: + Separação (sem endereço e sem técnico)
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer := nullif(p->>'origem_id','')::int; v_id bigint; v_v text;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
  v_prazo date; v_total integer; v_sla jsonb;
  v_indef boolean := coalesce(nullif(p->>'endereco_indefinido','')::boolean, false);
  v_tec integer := nullif(p->>'retirada_tecnico_id','')::int;
  v_tec_nome text := nullif(btrim(p->>'retirada_tecnico_nome'), '');
  v_tec_nc boolean := coalesce(nullif(p->>'tecnico_nao_cadastrado','')::boolean, false);
  v_avulso text := nullif(btrim(p->>'cliente_avulso'), '');
begin
  if fn_perfil() is null or fn_perfil()::text not in ('agendamento','admin') then
    raise exception 'Só o agendamento e o administrador criam solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  if v_tipo is null or v_tipo not in ('envio_dispositivo','separacao_retirada','separacao') then
    raise exception 'Tipo de solicitação inválido: use envio_dispositivo, separacao_retirada ou separacao';
  end if;
  if v_un is null and v_avulso is null then raise exception 'Informe o cliente'; end if;
  if v_un is not null then
    if not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;
    v_avulso := null;
  end if;
  if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
    raise exception 'Informe o estoque de onde sai';
  end if;
  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;
  if v_chamado is not null and v_chamado !~* '^https?://' then
    raise exception 'O link do chamado deve começar com http:// ou https://';
  end if;
  if v_n = 0 then raise exception 'Informe ao menos um item'; end if;

  begin
    v_prazo := nullif(p->>'prazo','')::date;
  exception when others then raise exception 'Prazo inválido';
  end;
  if v_prazo is null then raise exception 'Informe o prazo'; end if;
  if v_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;

  if v_tipo = 'envio_dispositivo' then
    if not v_indef then
      select string_agg(r, ', ') into v_v from (values
        ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
        ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
       where nullif(btrim(p->>c.k), '') is null;
      if v_v is not null then
        raise exception 'Preencha os dados de envio (%) ou marque "Endereço ainda não definido"', v_v;
      end if;
    end if;
    v_tec := null; v_tec_nome := null; v_tec_nc := false;
  elsif v_tipo = 'separacao' then
    -- Separação: o destino (envio ou retirada) é definido depois, em definir_destino.
    v_indef := null; v_tec := null; v_tec_nome := null; v_tec_nc := false;
  else
    v_indef := null;
    if v_tec is not null then
      if not exists (select 1 from tecnico where id = v_tec and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = v_tec and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_tec_nome := null; v_tec_nc := false;
    elsif v_tec_nome is null and not v_tec_nc then
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    else
      v_tec_nc := true;
    end if;
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                           endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                           envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                           cliente_avulso, tecnico_nao_cadastrado, destinatario_documento, origem_separacao)
  select v_tipo, auth.uid(), v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
         case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
         case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
         case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
         case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
         v_tec, v_tec_nome, v_avulso, v_tec_nc, case when e then nullif(btrim(p->>'destinatario_documento'), '') end,
         v_tipo = 'separacao'
    from (select v_tipo = 'envio_dispositivo' as e) x
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);

  select string_agg(distinct pr.nome, ', ') into v_v
    from solicitacao_item i join produto pr on pr.id = i.produto_id
   where i.solicitacao_id = v_id and pr.usa_chip and i.condicao is null;
  if v_v is not null then raise exception 'Escolha o chip de: %', v_v; end if;

  select sum(quantidade) into v_total from solicitacao_item where solicitacao_id = v_id;
  v_sla := calcular_sla(v_total);
  update solicitacao set sla_dias = (v_sla->>'sla_dias')::int, sla_data = (v_sla->>'sla_data')::date where id = v_id;
  return v_id;
end $$;

-- ---------------------------------------------------------------- Separação concluída: Separação -> Separados
create or replace function public.fn_concluir_separacao(p_solicitacao bigint, p_parcial boolean, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer; v_antes uuid; v_novo uuid; v_total integer; v_marc integer;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador, operador ou líder de estoque concluem a separação' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo not in ('envio_dispositivo','separacao_retirada','separacao') then
    raise exception 'Só Envio, Retirada e Separação têm a etapa Separação concluída';
  end if;
  if s.status::text <> 'em_producao' then raise exception 'A solicitação não está em produção'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de origem (%) dá andamento a esta solicitação',
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  if s.responsavel_id is not null and s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode concluir a separação. Assuma a solicitação.' using errcode = '42501';
  end if;
  -- Linhas já entregues (atendido) ficam fora: valem só as pendentes.
  select count(*), count(*) filter (where separado) into v_total, v_marc
    from solicitacao_item where solicitacao_id = p_solicitacao and not atendido;
  if p_parcial then
    if v_marc = 0 then raise exception 'Marque pelo menos 1 item para encerrar parcialmente'; end if;
    if v_marc = v_total then raise exception 'Todos os itens estão marcados: use Separação concluída'; end if;
  elsif v_marc < v_total then
    raise exception 'Marque todos os itens como separados antes de concluir';
  end if;

  v_antes := coalesce(s.responsavel_id, auth.uid());
  v_novo := coalesce(fn_lider_estoque(), v_antes);
  update solicitacao
     set status = (case s.tipo when 'envio_dispositivo' then 'aguardando_nf' when 'separacao' then 'separado' else 'aguardando_retirada' end)::status_solicitacao,
         separado_por = auth.uid(), separado_em = now(), responsavel_id = v_novo,
         parcial = p_parcial, primeira_separacao_em = coalesce(primeira_separacao_em, now())
   where id = p_solicitacao;
  if p_parcial then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_solicitacao::text, 'SEPARACAO_PARCIAL', null,
            jsonb_build_object('itens', v_marc, 'total', v_total, 'motivo', nullif(btrim(p_motivo), '')));
  end if;
  if v_novo is distinct from v_antes then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL_LIDER',
            jsonb_build_object('responsavel_id', v_antes), jsonb_build_object('responsavel_id', v_novo));
  end if;
end $$;

-- ---------------------------------------------------------------- Definir destino (agendamento, ServiceDesk, líder ou admin)
-- p_destino 'retirada': técnico (p_tecnico_id cadastrado com carro, ou não cadastrado com nome opcional) e prazo obrigatórios
--   -> tipo separacao_retirada, aguardando_retirada.
-- p_destino 'envio': p_endereco {envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento?, envio_bairro?,
--   envio_cidade, envio_uf, destinatario_documento?} obrigatório -> tipo envio_dispositivo, aguardando_nf. p_prazo opcional.
create or replace function public.definir_destino(p_solicitacao bigint, p_destino text, p_tecnico_id integer default null,
                                                  p_tecnico_nome text default null, p_tecnico_nao_cadastrado boolean default false,
                                                  p_prazo date default null, p_endereco jsonb default null) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_dest text := lower(nullif(btrim(p_destino), '')); v_nome text := nullif(btrim(p_tecnico_nome), '');
        v_e jsonb := coalesce(p_endereco, '{}'::jsonb); v_falta text; v_nc boolean;
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque','agendamento','servicedesk') then
    raise exception 'Só agendamento, ServiceDesk, líder de estoque ou administrador definem o destino' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'separacao' or s.status::text <> 'separado' then raise exception 'A solicitação não está em Separados'; end if;
  if p_prazo is not null and p_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;

  if v_dest = 'retirada' then
    if p_tecnico_id is not null then
      if not exists (select 1 from tecnico where id = p_tecnico_id and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = p_tecnico_id and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_nome := null; v_nc := false;
    elsif coalesce(p_tecnico_nao_cadastrado, false) or v_nome is not null then
      v_nc := true;
    else
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    end if;
    if p_prazo is null then raise exception 'Informe o prazo da retirada'; end if;
    update solicitacao set tipo = 'separacao_retirada', status = 'aguardando_retirada', prazo = p_prazo,
                           retirada_tecnico_id = p_tecnico_id, retirada_tecnico_nome = v_nome, tecnico_nao_cadastrado = v_nc,
                           endereco_indefinido = null
     where id = p_solicitacao;
  elsif v_dest = 'envio' then
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
      ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
     where nullif(btrim(v_e->>c.k), '') is null;
    if v_falta is not null then raise exception 'Preencha o endereço de envio (%)', v_falta; end if;
    update solicitacao set tipo = 'envio_dispositivo', status = 'aguardando_nf', prazo = coalesce(p_prazo, prazo),
                           endereco_indefinido = false,
                           envio_remetente = btrim(v_e->>'envio_remetente'), envio_cep = btrim(v_e->>'envio_cep'),
                           envio_rua = btrim(v_e->>'envio_rua'), envio_numero = btrim(v_e->>'envio_numero'),
                           envio_complemento = nullif(btrim(v_e->>'envio_complemento'), ''),
                           envio_bairro = nullif(btrim(v_e->>'envio_bairro'), ''),
                           envio_cidade = btrim(v_e->>'envio_cidade'), envio_uf = upper(btrim(v_e->>'envio_uf')),
                           destinatario_documento = nullif(btrim(v_e->>'destinatario_documento'), ''),
                           retirada_tecnico_id = null, retirada_tecnico_nome = null, tecnico_nao_cadastrado = false
     where id = p_solicitacao;
  else
    raise exception 'Destino inválido: use retirada ou envio';
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'DESTINO_DEFINIDO', jsonb_build_object('status', 'separado'),
          jsonb_build_object('destino', v_dest, 'tecnico_id', p_tecnico_id, 'tecnico_nome', v_nome, 'prazo', p_prazo));
end $$;

-- ---------------------------------------------------------------- atender: Separação não encerra direto
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_status text; v_qtd integer; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb; v_falta text;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
  v_rastreio text := nullif(btrim(p->>'codigo_rastreio'), '');
  v_concluir boolean := coalesce(current_setting('estoque.concluir_envio', true), '') = 'on'
                        or coalesce(current_setting('estoque.confirmar_retirada', true), '') = 'on';
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo = 'separacao' then
    raise exception 'Separação: conclua a separação e defina o destino (envio ou retirada)';
  end if;
  -- Envio de dispositivo só encerra por concluir_envio (líder de estoque ou administrador, com NF).
  if s.tipo = 'envio_dispositivo' and not v_concluir then
    raise exception 'Envio de dispositivo: use Separação concluída e depois Concluir envio (líder de estoque ou administrador)';
  end if;
  -- Separação para retirada só encerra por confirmar_retirada (líder de estoque ou administrador).
  if s.tipo = 'separacao_retirada' and not v_concluir then
    raise exception 'Retirada: use Separação concluída e depois Confirmar retirada (líder de estoque ou administrador)';
  end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf','aguardando_retirada') then raise exception 'Solicitação já encerrada'; end if;
  if v_concluir then
    if s.status::text not in ('aguardando_nf','aguardando_retirada') then raise exception 'A separação ainda não foi concluída'; end if;
  elsif s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  -- Só o responsável encerra. Sem responsável (antigas): quem encerra vira o responsável.
  if v_concluir then
    null;  -- concluir_envio: líder de estoque ou administrador
  elsif s.responsavel_id is null then
    update solicitacao set responsavel_id = auth.uid() where id = p_id;
    s.responsavel_id := auth.uid();
  elsif s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode encerrar. Assuma a solicitação para encerrar.' using errcode = '42501';
  end if;

  -- Separação para retirada: todos os itens marcados no checklist.
  if s.tipo = 'separacao_retirada' then
    if not s.parcial and exists (select 1 from solicitacao_item where solicitacao_id = p_id and not separado and not atendido) then
      raise exception 'Marque todos os itens como separados antes de concluir';
    end if;
end if;

  -- Envio de dispositivo: rastreio e endereço completos para encerrar.
  if s.tipo = 'envio_dispositivo' then
    if v_rastreio is null then raise exception 'Informe o código de rastreio'; end if;
    if coalesce(s.endereco_indefinido, false) then
      update solicitacao set
        endereco_indefinido = false,
        envio_remetente = nullif(btrim(p->>'envio_remetente'), ''), envio_cep = nullif(btrim(p->>'envio_cep'), ''),
        envio_rua = nullif(btrim(p->>'envio_rua'), ''), envio_numero = nullif(btrim(p->>'envio_numero'), ''),
        envio_complemento = nullif(btrim(p->>'envio_complemento'), ''), envio_bairro = nullif(btrim(p->>'envio_bairro'), ''),
        envio_cidade = nullif(btrim(p->>'envio_cidade'), ''), envio_uf = upper(nullif(btrim(p->>'envio_uf'), ''))
       where id = p_id
      returning * into s;
    end if;
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', s.envio_remetente), ('CEP', s.envio_cep), ('rua', s.envio_rua), ('número', s.envio_numero),
      ('cidade', s.envio_cidade), ('UF', s.envio_uf)) as c(r, v)
     where c.v is null;
    if v_falta is not null then raise exception 'Preencha o endereço de entrega (%) para encerrar o envio', v_falta; end if;
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id
         and not atendido and (not v_concluir or separado);
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id
         and not atendido and (not v_concluir or separado);

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'tecnico',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data', 'modo_envio', 'tecnico', 'tecnico_nao_cadastrado', true, 'tecnico_nome', s.retirada_tecnico_nome,
        'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || coalesce(s.retirada_tecnico_nome || ' (sem cadastro)', 'técnico não cadastrado'),
                                s.observacao, v_obs),
        'itens', v_itens));

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data',
        'modo_envio', case when s.tipo = 'envio_dispositivo' then coalesce(nullif(p->>'modo_envio',''), 'correios') else p->>'modo_envio' end,
        'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  -- Marca as linhas entregues; sobrando alguma, fica encerrada parcialmente.
  update solicitacao_item set atendido = true, atendido_em = now(), atendido_movimentacao_id = v_mov
   where solicitacao_id = p_id and not atendido and (not v_concluir or separado);
  get diagnostics v_qtd = row_count;
  if v_concluir and v_qtd = 0 then raise exception 'Nenhum item separado para entregar'; end if;
  v_status := case when exists (select 1 from solicitacao_item where solicitacao_id = p_id and not atendido)
                   then 'encerrada_parcial' else 'atendida' end;
  if v_concluir then
    insert into solicitacao_entrega (solicitacao_id, movimentacao_id, itens, total, parcial, por)
    values (p_id, v_mov, v_qtd, (select count(*) from solicitacao_item where solicitacao_id = p_id),
            v_status = 'encerrada_parcial', auth.uid());
  end if;
  update solicitacao set status = v_status::status_solicitacao, movimentacao_id = v_mov, parcial = false where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Voltar etapa: Separados -> em produção; destino desfeito -> Separados
create or replace function public.voltar_etapa(p_solicitacao bigint, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_para text; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text = 'encerrada_parcial' then raise exception 'Encerrada parcialmente: use Retomar restante'; end if;
  if s.status::text in ('atendida','cancelada') then raise exception 'Solicitação encerrada não volta etapa'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())
          or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
              and coalesce(fn_perfil_efetivo()::text in ('agendamento','servicedesk'), false))) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável volta a etapa' using errcode = '42501';
  end if;

  if s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada') then
    -- Nasceu como Separação: desfaz o destino e volta para Separados (a separação e o responsável continuam).
    v_para := 'separado';
    v_resp := s.responsavel_id;
    update solicitacao set status = 'separado', tipo = 'separacao',
                           nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                           nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null
     where id = p_solicitacao;
  elsif s.status::text in ('separado','aguardando_nf','aguardando_retirada') then
    -- Volta para a separação: o responsável volta a ser quem separou; o checklist continua marcado.
    -- A NF já anexada continua no Storage, mas sai da solicitação.
    v_para := 'em_producao';
    v_resp := coalesce(s.separado_por, s.responsavel_id);
    update solicitacao set status = 'em_producao', responsavel_id = v_resp, separado_por = null, separado_em = null,
                           nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                           nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null, parcial = false,
                           primeira_separacao_em = case when exists (select 1 from solicitacao_item where solicitacao_id = p_solicitacao and atendido)
                                                        then primeira_separacao_em end
     where id = p_solicitacao;
  elsif s.status::text = 'em_producao' then
    -- Desfaz o aceite: sem responsável e com o checklist desmarcado.
    v_para := 'aberta';
    v_resp := null;
    update solicitacao set status = 'aberta', responsavel_id = null, aceito_por = null, aceito_em = null,
                           prazo_producao = null, aceita_em_compra = false
     where id = p_solicitacao;
    update solicitacao_item set separado = false, separado_por = null, separado_em = null where solicitacao_id = p_solicitacao and not atendido;
  else
    raise exception 'A solicitação já está na primeira etapa';
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'VOLTAR_ETAPA',
          jsonb_build_object('status', s.status::text, 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', v_para, 'responsavel_id', v_resp, 'motivo', nullif(btrim(p_motivo), '')));
end $$;

create or replace function public.fn_eventos_solicitacao(p_sol bigint)
returns table (quando timestamptz, usuario_id uuid, acao text, antes jsonb, depois jsonb)
language sql stable security definer set search_path = public as $$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA','NF_SOLICITADA','SEPARACAO_PARCIAL','RETOMAR_RESTANTE','DESTINO_DEFINIDO')
$$;

-- Retomar o restante de uma Separação: o restante volta a ser Separação (o destino é definido de novo).
create or replace function public.retomar_restante(p_solicitacao bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'encerrada_parcial' then raise exception 'A solicitação não está encerrada parcialmente'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável retoma o restante' using errcode = '42501';
  end if;
  -- As entregas anteriores (movimentações, NFs e rastreios) ficam em solicitacao_entrega e na auditoria.
  v_resp := coalesce(s.separado_por, auth.uid());
  update solicitacao set status = 'em_producao', responsavel_id = v_resp,
                         tipo = case when origem_separacao then 'separacao' else tipo end, parcial = false, movimentacao_id = null,
                         separado_por = null, separado_em = null,
                         nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                         nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null
   where id = p_solicitacao;
  update solicitacao_item set separado = false, separado_por = null, separado_em = null
   where solicitacao_id = p_solicitacao and not atendido;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RETOMAR_RESTANTE',
          jsonb_build_object('status', 'encerrada_parcial', 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', 'em_producao', 'responsavel_id', v_resp));
end $$;

-- ---------------------------------------------------------------- Cancelar e trocar responsável: + separado
create or replace function public.fn_pode_cancelar(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial')
    and (fn_perfil()::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = auth.uid())), false)
$$;

create or replace function public.cancelar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = p_id for update;
  if not found or s.status::text not in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial') then
    raise exception 'Solicitação não está em andamento';
  end if;
  if not fn_pode_cancelar(s) then
    raise exception 'Só o responsável ou o administrador pode cancelar.' using errcode = '42501';
  end if;
  update solicitacao set status = 'cancelada' where id = p_id;
end $$;

create or replace function public.definir_responsavel(p_solicitacao bigint, p_usuario uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text not in ('admin','operador','lider_estoque') then
    raise exception 'O responsável precisa ser administrador, operador ou líder de estoque ativo';
  end if;
  if s.status::text = 'aguardando_nf' and u.perfil::text <> 'lider_estoque' then
    raise exception 'Em Aguardando NF o responsável é o líder de estoque.';
  end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $$;

-- ---------------------------------------------------------------- Views (colunas novas no fim)
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
                            or s.id = (select e.solicitacao_id from solicitacao_entrega e where e.movimentacao_id = m.id)
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null and not s.parcial and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada'
              when 'SEPARACAO_PARCIAL' then 'separacao_parcial' when 'RETOMAR_RESTANTE' then 'restante_retomado'
              when 'DESTINO_DEFINIDO' then 'destino_definido' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'DESTINO_DEFINIDO' then 5 when 'NF_SOLICITADA' then 5 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'DESTINO_DEFINIDO'
              then 'Destino definido: ' || case e.depois->>'destino' when 'retirada' then 'Retirada' else 'Envio' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'RETOMAR_RESTANTE'
              then 'Restante retomado, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção' when 'separado' then 'Separados'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, e.movimentacao_id, 'entrega_parcial', e.em, 6, e.por, fn_nome_usuario(e.por),
         'Entrega parcial: ' || e.itens || ' de ' || e.total || ' itens'
           || coalesce(' · NF nº ' || e.nf_numero, '') || ', por ' || coalesce(fn_nome_usuario(e.por), '?'),
         null, null, null, null, e.codigo_rastreio, null, e.nf_arquivo
    from solicitacao_entrega e join solicitacao s on s.id = e.solicitacao_id where e.parcial
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid()) and s.tipo not in ('envio_dispositivo','separacao_retirada','separacao')) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       fn_pode_editar_envio(s) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid())
               or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
                   and coalesce(fn_perfil_efetivo()::text in ('agendamento','servicedesk'), false)))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos,
       (s.status::text = 'separado'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque','agendamento','servicedesk'), false)) as pode_definir_destino,
       s.origem_separacao,
       fn_itens_sem_estoque(s) as itens_sem_estoque
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_itens_sem_estoque(solicitacao), public.definir_destino(bigint, text, integer, text, boolean, date, jsonb)
  from public, anon;
grant execute on function public.fn_itens_sem_estoque(solicitacao), public.definir_destino(bigint, text, integer, text, boolean, date, jsonb),
  public.fn_itens_faltando(solicitacao), public.aceitar_solicitacao(bigint), public.criar_solicitacao(jsonb),
  public.atender_solicitacao(bigint, jsonb), public.voltar_etapa(bigint, text), public.fn_eventos_solicitacao(bigint),
  public.retomar_restante(bigint), public.cancelar_solicitacao(bigint), public.fn_pode_cancelar(solicitacao),
  public.definir_responsavel(bigint, uuid), public.definir_visualizacao(jsonb), public.concluir_separacao(bigint),
  public.concluir_separacao_parcial(bigint, text) to authenticated;
revoke execute on function public.fn_concluir_separacao(bigint, boolean, text) from public, anon, authenticated;

-- ================================================================ atualizar_ajustes13
-- Ajustes 13: atualização automática das listas (Supabase Realtime).
-- Rode uma vez depois de atualizar_ajustes12.sql. Idempotente.
--  - Põe solicitacao, solicitacao_item e movimentacao na publicação supabase_realtime (só as que ainda não estão,
--    e só se a publicação existir; num Postgres sem Supabase, como o local de testes, não faz nada).
--  - O Realtime (postgres_changes) respeita as policies de SELECT do usuário logado: sol_ler, sol_item_ler e
--    mov_ler continuam valendo; cada um só recebe evento do que já pode ler.

do $$
declare t text;
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    raise notice 'Publicação supabase_realtime não existe: nada a fazer';
    return;
  end if;
  foreach t in array array['solicitacao', 'solicitacao_item', 'movimentacao'] loop
    if not exists (select 1 from pg_publication_tables
                    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- ================================================================ atualizar_ajustes14
-- Ajustes 14: observação do estoque na separação (texto livre de quem separa: operador, líder ou admin).
-- Rode uma vez depois de atualizar_ajustes13.sql. Idempotente.

alter table public.solicitacao add column if not exists obs_estoque text;
alter table public.solicitacao add column if not exists obs_estoque_por uuid;
alter table public.solicitacao add column if not exists obs_estoque_em timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'solicitacao_obs_estoque_por_fkey') then
    alter table public.solicitacao add constraint solicitacao_obs_estoque_por_fkey
      foreign key (obs_estoque_por) references public.usuario(id);
  end if;
end $$;

-- Operador, líder (vale como operador) ou admin; em produção e nas etapas seguintes (para corrigir). Texto vazio limpa.
create or replace function public.salvar_obs_estoque(p_solicitacao bigint, p_texto text) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v text := nullif(btrim(p_texto), '');
begin
  if coalesce(fn_perfil()::text, '') not in ('admin','operador') then
    raise exception 'Só operador, líder de estoque ou administrador escrevem a observação do estoque' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial') then
    raise exception 'A observação do estoque só pode ser editada a partir de Em produção, antes de encerrar';
  end if;
  if char_length(v) > 1000 then raise exception 'A observação do estoque tem no máximo 1000 caracteres'; end if;
  if s.obs_estoque is not distinct from v then return; end if;
  update solicitacao set obs_estoque = v,
                         obs_estoque_por = case when v is null then null else auth.uid() end,
                         obs_estoque_em = case when v is null then null else now() end
   where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'OBS_ESTOQUE',
          jsonb_build_object('obs_estoque', s.obs_estoque), jsonb_build_object('obs_estoque', v));
end $$;

create or replace function public.fn_eventos_solicitacao(p_sol bigint)
returns table (quando timestamptz, usuario_id uuid, acao text, antes jsonb, depois jsonb)
language sql stable security definer set search_path = public as $$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA','NF_SOLICITADA','SEPARACAO_PARCIAL','RETOMAR_RESTANTE','DESTINO_DEFINIDO','OBS_ESTOQUE')
$$;

create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
                            or s.id = (select e.solicitacao_id from solicitacao_entrega e where e.movimentacao_id = m.id)
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null and not s.parcial and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada'
              when 'SEPARACAO_PARCIAL' then 'separacao_parcial' when 'RETOMAR_RESTANTE' then 'restante_retomado'
              when 'DESTINO_DEFINIDO' then 'destino_definido' when 'OBS_ESTOQUE' then 'obs_estoque' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'DESTINO_DEFINIDO' then 5 when 'OBS_ESTOQUE' then 5 when 'NF_SOLICITADA' then 5 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'OBS_ESTOQUE'
              then case when nullif(e.depois->>'obs_estoque', '') is null then 'Obs. do estoque removida, por '
                        else 'Obs. do estoque, por ' end || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(': ' || nullif(e.depois->>'obs_estoque', ''), '')
              when e.acao = 'DESTINO_DEFINIDO'
              then 'Destino definido: ' || case e.depois->>'destino' when 'retirada' then 'Retirada' else 'Envio' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'RETOMAR_RESTANTE'
              then 'Restante retomado, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção' when 'separado' then 'Separados'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, e.movimentacao_id, 'entrega_parcial', e.em, 6, e.por, fn_nome_usuario(e.por),
         'Entrega parcial: ' || e.itens || ' de ' || e.total || ' itens'
           || coalesce(' · NF nº ' || e.nf_numero, '') || ', por ' || coalesce(fn_nome_usuario(e.por), '?'),
         null, null, null, null, e.codigo_rastreio, null, e.nf_arquivo
    from solicitacao_entrega e join solicitacao s on s.id = e.solicitacao_id where e.parcial
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid()) and s.tipo not in ('envio_dispositivo','separacao_retirada','separacao')) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       fn_pode_editar_envio(s) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid())
               or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
                   and coalesce(fn_perfil_efetivo()::text in ('agendamento','servicedesk'), false)))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos,
       (s.status::text = 'separado'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque','agendamento','servicedesk'), false)) as pode_definir_destino,
       s.origem_separacao,
       fn_itens_sem_estoque(s) as itens_sem_estoque,
       s.obs_estoque, fn_nome_usuario(s.obs_estoque_por) as obs_estoque_por_nome, s.obs_estoque_em,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial') and coalesce(fn_perfil()::text in ('admin','operador'), false)) as pode_editar_obs_estoque
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.salvar_obs_estoque(bigint, text) from public, anon;
grant execute on function public.salvar_obs_estoque(bigint, text), public.fn_eventos_solicitacao(bigint) to authenticated;

-- ===== ajustes15: replica identity do solicitacao_item (Realtime) =====
alter table public.solicitacao_item replica identity full;

-- ================================================================ atualizar_ajustes16
-- Ajustes 16: editar a solicitação enquanto não foi aceita (aberta, inclusive em compra).
-- Rode uma vez depois de atualizar_ajustes15.sql. Idempotente.
--  - fn_gravar_solicitacao (interna): as validações e a gravação do criar; com p_id, atualiza e regrava os itens.
--  - editar_solicitacao(p_solicitacao, p): o mesmo jsonb do criar_solicitacao. Quem pode: o criador, o admin e
--    quem cria solicitação hoje (agendamento e ServiceDesk).
--  - Em compra (o trigger dos itens) e SLA recalculados como no criar; auditoria SOLICITACAO_EDITADA; trajeto 'Editada, por X'.

-- ---------------------------------------------------------------- Gravação (criar e editar)
create or replace function public.fn_gravar_solicitacao(p jsonb, p_id bigint) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer := nullif(p->>'origem_id','')::int; v_id bigint; v_v text;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
  v_prazo date; v_total integer; v_sla jsonb;
  v_indef boolean := coalesce(nullif(p->>'endereco_indefinido','')::boolean, false);
  v_tec integer := nullif(p->>'retirada_tecnico_id','')::int;
  v_tec_nome text := nullif(btrim(p->>'retirada_tecnico_nome'), '');
  v_tec_nc boolean := coalesce(nullif(p->>'tecnico_nao_cadastrado','')::boolean, false);
  v_avulso text := nullif(btrim(p->>'cliente_avulso'), '');
begin
  if v_tipo is null or v_tipo not in ('envio_dispositivo','separacao_retirada','separacao') then
    raise exception 'Tipo de solicitação inválido: use envio_dispositivo, separacao_retirada ou separacao';
  end if;
  if v_un is null and v_avulso is null then raise exception 'Informe o cliente'; end if;
  if v_un is not null then
    if not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;
    v_avulso := null;
  end if;
  if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
    raise exception 'Informe o estoque de onde sai';
  end if;
  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;
  if v_chamado is not null and v_chamado !~* '^https?://' then
    raise exception 'O link do chamado deve começar com http:// ou https://';
  end if;
  if v_n = 0 then raise exception 'Informe ao menos um item'; end if;

  begin
    v_prazo := nullif(p->>'prazo','')::date;
  exception when others then raise exception 'Prazo inválido';
  end;
  if v_prazo is null then raise exception 'Informe o prazo'; end if;
  if v_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;

  if v_tipo = 'envio_dispositivo' then
    if not v_indef then
      select string_agg(r, ', ') into v_v from (values
        ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
        ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
       where nullif(btrim(p->>c.k), '') is null;
      if v_v is not null then
        raise exception 'Preencha os dados de envio (%) ou marque "Endereço ainda não definido"', v_v;
      end if;
    end if;
    v_tec := null; v_tec_nome := null; v_tec_nc := false;
  elsif v_tipo = 'separacao' then
    -- Separação: o destino (envio ou retirada) é definido depois, em definir_destino.
    v_indef := null; v_tec := null; v_tec_nome := null; v_tec_nc := false;
  else
    v_indef := null;
    if v_tec is not null then
      if not exists (select 1 from tecnico where id = v_tec and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = v_tec and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_tec_nome := null; v_tec_nc := false;
    elsif v_tec_nome is null and not v_tec_nc then
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    else
      v_tec_nc := true;
    end if;
  end if;

  if p_id is null then
    insert into solicitacao (tipo, tecnico_id, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                             endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                             envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                             cliente_avulso, tecnico_nao_cadastrado, destinatario_documento, origem_separacao)
    select v_tipo, auth.uid(), v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
           case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
           case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
           case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
           case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
           v_tec, v_tec_nome, v_avulso, v_tec_nc, case when e then nullif(btrim(p->>'destinatario_documento'), '') end,
           v_tipo = 'separacao'
      from (select v_tipo = 'envio_dispositivo' as e) x
    returning id into v_id;
  else
    -- Edição: os mesmos campos do criar; os itens são apagados e gravados de novo.
    update solicitacao set (tipo, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                             endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                             envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                             cliente_avulso, tecnico_nao_cadastrado, destinatario_documento, origem_separacao) = (
    select v_tipo, v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
           case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
           case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
           case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
           case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
           v_tec, v_tec_nome, v_avulso, v_tec_nc, case when e then nullif(btrim(p->>'destinatario_documento'), '') end,
           v_tipo = 'separacao'
      from (select v_tipo = 'envio_dispositivo' as e) x)
       where id = p_id;
    v_id := p_id;
    delete from solicitacao_item where solicitacao_id = p_id;
  end if;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);

  select string_agg(distinct pr.nome, ', ') into v_v
    from solicitacao_item i join produto pr on pr.id = i.produto_id
   where i.solicitacao_id = v_id and pr.usa_chip and i.condicao is null;
  if v_v is not null then raise exception 'Escolha o chip de: %', v_v; end if;

  select sum(quantidade) into v_total from solicitacao_item where solicitacao_id = v_id;
  v_sla := calcular_sla(v_total);
  update solicitacao set sla_dias = (v_sla->>'sla_dias')::int, sla_data = (v_sla->>'sla_data')::date where id = v_id;
  return v_id;
end $$;

create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
begin
  if fn_perfil() is null or fn_perfil()::text not in ('agendamento','admin') then
    raise exception 'Só o agendamento e o administrador criam solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  return fn_gravar_solicitacao(p, null);
end $$;

-- ---------------------------------------------------------------- Editar
create or replace function public.fn_pode_editar_solicitacao(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.status::text = 'aberta' and s.aceito_em is null
    and s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
    and (fn_perfil()::text in ('admin','agendamento') or s.tecnico_id = auth.uid()), false)
$$;

-- Resumo para a auditoria (antes e depois).
create or replace function public.fn_resumo_solicitacao(p_id bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('tipo', s.tipo, 'origem_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
           'finalidade', s.finalidade, 'prazo', s.prazo, 'chamado_url', s.chamado_url, 'observacao', s.observacao,
           'endereco_indefinido', s.endereco_indefinido, 'envio_cep', s.envio_cep, 'envio_numero', s.envio_numero,
           'retirada_tecnico_id', s.retirada_tecnico_id, 'retirada_tecnico_nome', s.retirada_tecnico_nome,
           'itens', (select coalesce(jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'quantidade', i.quantidade,
                                                                  'condicao', i.condicao) order by i.produto_id, i.condicao), '[]'::jsonb)
                       from solicitacao_item i where i.solicitacao_id = s.id))
    from solicitacao s where s.id = p_id
$$;

-- p: o mesmo jsonb do criar_solicitacao (tipo, origem_id, unidade_id/cliente_avulso, itens, chamado_url, finalidade, prazo,
--    endereço/destinatario_documento ou técnico, observacao). O criador continua o mesmo.
create or replace function public.editar_solicitacao(p_solicitacao bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_antes jsonb;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aberta' or s.aceito_em is not null then
    raise exception 'Só dá para editar a solicitação antes de ser aceita';
  end if;
  if s.tipo not in ('envio_dispositivo','separacao_retirada','separacao') then
    raise exception 'Este tipo de solicitação não pode ser editado';
  end if;
  if not fn_pode_editar_solicitacao(s) then
    raise exception 'Só quem criou, o agendamento, o ServiceDesk ou o administrador editam a solicitação' using errcode = '42501';
  end if;
  v_antes := fn_resumo_solicitacao(p_solicitacao);
  perform fn_gravar_solicitacao(p, p_solicitacao);
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'SOLICITACAO_EDITADA', v_antes, fn_resumo_solicitacao(p_solicitacao));
end $$;

create or replace function public.fn_eventos_solicitacao(p_sol bigint)
returns table (quando timestamptz, usuario_id uuid, acao text, antes jsonb, depois jsonb)
language sql stable security definer set search_path = public as $$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA','NF_SOLICITADA','SEPARACAO_PARCIAL','RETOMAR_RESTANTE','DESTINO_DEFINIDO','OBS_ESTOQUE','SOLICITACAO_EDITADA')
$$;

-- ---------------------------------------------------------------- Views (coluna nova no fim)
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
                            or s.id = (select e.solicitacao_id from solicitacao_entrega e where e.movimentacao_id = m.id)
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null and not s.parcial and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada'
              when 'SEPARACAO_PARCIAL' then 'separacao_parcial' when 'RETOMAR_RESTANTE' then 'restante_retomado'
              when 'DESTINO_DEFINIDO' then 'destino_definido' when 'OBS_ESTOQUE' then 'obs_estoque'
              when 'SOLICITACAO_EDITADA' then 'editada' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'DESTINO_DEFINIDO' then 5 when 'OBS_ESTOQUE' then 5 when 'SOLICITACAO_EDITADA' then 2 when 'NF_SOLICITADA' then 5 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'SOLICITACAO_EDITADA' then 'Editada, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'OBS_ESTOQUE'
              then case when nullif(e.depois->>'obs_estoque', '') is null then 'Obs. do estoque removida, por '
                        else 'Obs. do estoque, por ' end || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(': ' || nullif(e.depois->>'obs_estoque', ''), '')
              when e.acao = 'DESTINO_DEFINIDO'
              then 'Destino definido: ' || case e.depois->>'destino' when 'retirada' then 'Retirada' else 'Envio' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'RETOMAR_RESTANTE'
              then 'Restante retomado, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção' when 'separado' then 'Separados'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, e.movimentacao_id, 'entrega_parcial', e.em, 6, e.por, fn_nome_usuario(e.por),
         'Entrega parcial: ' || e.itens || ' de ' || e.total || ' itens'
           || coalesce(' · NF nº ' || e.nf_numero, '') || ', por ' || coalesce(fn_nome_usuario(e.por), '?'),
         null, null, null, null, e.codigo_rastreio, null, e.nf_arquivo
    from solicitacao_entrega e join solicitacao s on s.id = e.solicitacao_id where e.parcial
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid()) and s.tipo not in ('envio_dispositivo','separacao_retirada','separacao')) as pode_atender,
       fn_pode_cancelar(s) as pode_cancelar,
       fn_itens_faltando(s) <> '[]'::jsonb as em_compra,
       fn_itens_faltando(s) as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       fn_pode_editar_envio(s) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid())
               or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
                   and coalesce(fn_perfil_efetivo()::text in ('agendamento','servicedesk'), false)))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos,
       (s.status::text = 'separado'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque','agendamento','servicedesk'), false)) as pode_definir_destino,
       s.origem_separacao,
       fn_itens_sem_estoque(s) as itens_sem_estoque,
       s.obs_estoque, fn_nome_usuario(s.obs_estoque_por) as obs_estoque_por_nome, s.obs_estoque_em,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial') and coalesce(fn_perfil()::text in ('admin','operador'), false)) as pode_editar_obs_estoque,
       fn_pode_editar_solicitacao(s) as pode_editar
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_gravar_solicitacao(jsonb, bigint), public.fn_resumo_solicitacao(bigint)
  from public, anon, authenticated;
revoke execute on function public.editar_solicitacao(bigint, jsonb), public.fn_pode_editar_solicitacao(solicitacao) from public, anon;
grant execute on function public.editar_solicitacao(bigint, jsonb), public.fn_pode_editar_solicitacao(solicitacao),
  public.criar_solicitacao(jsonb), public.fn_eventos_solicitacao(bigint) to authenticated;

-- ================================================================ atualizar_ajustes17
-- Ajustes 17: prazo não definido, um chamado por solicitação e desempenho (índices, RLS e views).
-- Rode uma vez depois de atualizar_ajustes16.sql. Idempotente.
--  - solicitacao.prazo_indefinido: criar/editar (p.prazo_indefinido) e definir_destino (p_prazo_indefinido) aceitam prazo nulo.
--  - solicitacao.chamado_chave (gerada da chamado_url: "HW-9760") e índice único parcial (fora as canceladas).
--    Se já houver chamados repetidos, o arquivo NÃO falha: lista os pares num NOTICE e deixa o índice para depois.
--  - chamado_em_uso(p_chave, p_ignorar): a tela confere o chamado ao digitar.
--  - Desempenho: índices nas FKs e filtros; policies com (select fn_perfil()) / (select auth.uid()), avaliados uma vez
--    por consulta e não por linha; saldo, solicitacao_acoes e operacao_linha_tempo sem chamadas de função por linha.

-- ---------------------------------------------------------------- 1. Prazo não definido
alter table public.solicitacao add column if not exists prazo_indefinido boolean not null default false;

-- ---------------------------------------------------------------- 3. Chamado único
-- Chave do chamado: o número do Jira (ex.: HW-9760), em maiúsculas, tirado da URL ou do texto. Sem número: o texto todo.
create or replace function public.fn_chamado_chave(p text) returns text
language sql immutable parallel safe set search_path = pg_catalog as $$
  select case when nullif(btrim(p), '') is null then null
              else coalesce((regexp_match(upper(p), 'BROWSE/([A-Z][A-Z0-9]*-[0-9]+)'))[1],
                            (regexp_match(upper(p), 'SELECTEDISSUE=([A-Z][A-Z0-9]*-[0-9]+)'))[1],
                            (regexp_match(regexp_replace(upper(btrim(p)), '^[A-Z]+://[^/]*', ''),
                                          '(?:^|[^A-Z0-9])([A-Z][A-Z0-9]*-[0-9]+)(?![0-9])'))[1],
                            upper(btrim(p))) end
$$;

alter table public.solicitacao add column if not exists chamado_chave text
  generated always as (public.fn_chamado_chave(chamado_url)) stored;
create index if not exists solicitacao_chamado_chave_idx on public.solicitacao (chamado_chave);

-- Índice único só quando não há repetidos; se houver, avisa (NOTICE) com os pares e não cria.
do $$
declare v text;
begin
  if to_regclass('public.solicitacao_chamado_unico') is not null then return; end if;
  select string_agg(format('%s: #%s', chamado_chave, ids), '; ' order by chamado_chave) into v
    from (select chamado_chave, string_agg(id::text, ', #' order by id) as ids
            from public.solicitacao
           where status <> 'cancelada' and chamado_chave is not null
           group by chamado_chave having count(*) > 1) d;
  if v is not null then
    raise notice 'Chamados repetidos (o índice único NÃO foi criado; cancele ou corrija e rode de novo): %', v;
  else
    create unique index solicitacao_chamado_unico on public.solicitacao (chamado_chave)
      where status <> 'cancelada' and chamado_chave is not null;
  end if;
end $$;

-- A tela confere ao digitar: devolve a solicitação (não cancelada) que já usa o chamado, ignorando p_ignorar (a própria, no Editar).
create or replace function public.chamado_em_uso(p_chave text, p_ignorar bigint default null)
returns table (id bigint, status text, tipo text, chamado_chave text)
language sql stable security definer set search_path = public as $$
  select s.id, s.status::text, s.tipo, s.chamado_chave
    from solicitacao s
   where fn_perfil() is not null and s.chamado_chave = fn_chamado_chave(p_chave)
     and s.status <> 'cancelada' and s.id is distinct from p_ignorar
   order by s.id
   limit 1
$$;

-- ---------------------------------------------------------------- Gravação (criar e editar) e definir destino
create or replace function public.fn_gravar_solicitacao(p jsonb, p_id bigint) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer := nullif(p->>'origem_id','')::int; v_id bigint; v_v text;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
  v_prazo date; v_total integer; v_sla jsonb;
  v_indef boolean := coalesce(nullif(p->>'endereco_indefinido','')::boolean, false);
  v_tec integer := nullif(p->>'retirada_tecnico_id','')::int;
  v_tec_nome text := nullif(btrim(p->>'retirada_tecnico_nome'), '');
  v_tec_nc boolean := coalesce(nullif(p->>'tecnico_nao_cadastrado','')::boolean, false);
  v_avulso text := nullif(btrim(p->>'cliente_avulso'), '');
  v_prazo_indef boolean := coalesce(nullif(p->>'prazo_indefinido','')::boolean, false); v_dup bigint;
begin
  if v_tipo is null or v_tipo not in ('envio_dispositivo','separacao_retirada','separacao') then
    raise exception 'Tipo de solicitação inválido: use envio_dispositivo, separacao_retirada ou separacao';
  end if;
  if v_un is null and v_avulso is null then raise exception 'Informe o cliente'; end if;
  if v_un is not null then
    if not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;
    v_avulso := null;
  end if;
  if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
    raise exception 'Informe o estoque de onde sai';
  end if;
  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;
  if v_chamado is not null and v_chamado !~* '^https?://' then
    raise exception 'O link do chamado deve começar com http:// ou https://';
  end if;
  if v_n = 0 then raise exception 'Informe ao menos um item'; end if;

  -- Prazo não definido: o prazo fica nulo (e vale). Sem ele, o prazo é obrigatório e não pode ser no passado.
  if not v_prazo_indef then
    begin
      v_prazo := nullif(p->>'prazo','')::date;
    exception when others then raise exception 'Prazo inválido';
    end;
    if v_prazo is null then raise exception 'Informe o prazo (ou marque Prazo não definido)'; end if;
    if v_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;
  end if;

  -- Um chamado não pode estar em duas solicitações que não estejam canceladas.
  if v_chamado is not null then
    select s2.id into v_dup from solicitacao s2
     where s2.chamado_chave = fn_chamado_chave(v_chamado) and s2.status <> 'cancelada' and s2.id is distinct from p_id
     order by s2.id limit 1;
    if v_dup is not null then
      raise exception 'Já existe a solicitação #% com o chamado %.', v_dup, fn_chamado_chave(v_chamado) using errcode = '23505';
    end if;
  end if;

  if v_tipo = 'envio_dispositivo' then
    if not v_indef then
      select string_agg(r, ', ') into v_v from (values
        ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
        ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
       where nullif(btrim(p->>c.k), '') is null;
      if v_v is not null then
        raise exception 'Preencha os dados de envio (%) ou marque "Endereço ainda não definido"', v_v;
      end if;
    end if;
    v_tec := null; v_tec_nome := null; v_tec_nc := false;
  elsif v_tipo = 'separacao' then
    -- Separação: o destino (envio ou retirada) é definido depois, em definir_destino.
    v_indef := null; v_tec := null; v_tec_nome := null; v_tec_nc := false;
  else
    v_indef := null;
    if v_tec is not null then
      if not exists (select 1 from tecnico where id = v_tec and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = v_tec and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_tec_nome := null; v_tec_nc := false;
    elsif v_tec_nome is null and not v_tec_nc then
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    else
      v_tec_nc := true;
    end if;
  end if;

  if p_id is null then
    insert into solicitacao (tipo, tecnico_id, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                             endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                             envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                             cliente_avulso, tecnico_nao_cadastrado, destinatario_documento, origem_separacao, prazo_indefinido)
    select v_tipo, auth.uid(), v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
           case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
           case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
           case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
           case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
           v_tec, v_tec_nome, v_avulso, v_tec_nc, case when e then nullif(btrim(p->>'destinatario_documento'), '') end,
           v_tipo = 'separacao', v_prazo_indef
      from (select v_tipo = 'envio_dispositivo' as e) x
    returning id into v_id;
  else
    -- Edição: os mesmos campos do criar; os itens são apagados e gravados de novo.
    update solicitacao set (tipo, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                             endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                             envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                             cliente_avulso, tecnico_nao_cadastrado, destinatario_documento, origem_separacao, prazo_indefinido) = (
    select v_tipo, v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
           case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
           case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
           case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
           case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
           v_tec, v_tec_nome, v_avulso, v_tec_nc, case when e then nullif(btrim(p->>'destinatario_documento'), '') end,
           v_tipo = 'separacao', v_prazo_indef
      from (select v_tipo = 'envio_dispositivo' as e) x)
       where id = p_id;
    v_id := p_id;
    delete from solicitacao_item where solicitacao_id = p_id;
  end if;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);

  select string_agg(distinct pr.nome, ', ') into v_v
    from solicitacao_item i join produto pr on pr.id = i.produto_id
   where i.solicitacao_id = v_id and pr.usa_chip and i.condicao is null;
  if v_v is not null then raise exception 'Escolha o chip de: %', v_v; end if;

  select sum(quantidade) into v_total from solicitacao_item where solicitacao_id = v_id;
  v_sla := calcular_sla(v_total);
  update solicitacao set sla_dias = (v_sla->>'sla_dias')::int, sla_data = (v_sla->>'sla_data')::date where id = v_id;
  return v_id;
end $$;

create or replace function public.fn_resumo_solicitacao(p_id bigint) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('tipo', s.tipo, 'origem_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
           'finalidade', s.finalidade, 'prazo', s.prazo, 'prazo_indefinido', s.prazo_indefinido, 'chamado_url', s.chamado_url, 'observacao', s.observacao,
           'endereco_indefinido', s.endereco_indefinido, 'envio_cep', s.envio_cep, 'envio_numero', s.envio_numero,
           'retirada_tecnico_id', s.retirada_tecnico_id, 'retirada_tecnico_nome', s.retirada_tecnico_nome,
           'itens', (select coalesce(jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'quantidade', i.quantidade,
                                                                  'condicao', i.condicao) order by i.produto_id, i.condicao), '[]'::jsonb)
                       from solicitacao_item i where i.solicitacao_id = s.id))
    from solicitacao s where s.id = p_id
$$;

drop function if exists public.definir_destino(bigint, text, integer, text, boolean, date, jsonb);
create or replace function public.definir_destino(p_solicitacao bigint, p_destino text, p_tecnico_id integer default null,
                                                  p_tecnico_nome text default null, p_tecnico_nao_cadastrado boolean default false,
                                                  p_prazo date default null, p_endereco jsonb default null,
                                                  p_prazo_indefinido boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_dest text := lower(nullif(btrim(p_destino), '')); v_nome text := nullif(btrim(p_tecnico_nome), '');
        v_e jsonb := coalesce(p_endereco, '{}'::jsonb); v_falta text; v_nc boolean;
        v_pi boolean := coalesce(p_prazo_indefinido, false);
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque','agendamento','servicedesk') then
    raise exception 'Só agendamento, ServiceDesk, líder de estoque ou administrador definem o destino' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'separacao' or s.status::text <> 'separado' then raise exception 'A solicitação não está em Separados'; end if;
  if v_pi then p_prazo := null; end if;
  if p_prazo is not null and p_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;

  if v_dest = 'retirada' then
    if p_tecnico_id is not null then
      if not exists (select 1 from tecnico where id = p_tecnico_id and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = p_tecnico_id and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_nome := null; v_nc := false;
    elsif coalesce(p_tecnico_nao_cadastrado, false) or v_nome is not null then
      v_nc := true;
    else
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    end if;
    if p_prazo is null and not v_pi then raise exception 'Informe o prazo da retirada (ou marque Prazo não definido)'; end if;
    update solicitacao set tipo = 'separacao_retirada', status = 'aguardando_retirada', prazo = p_prazo, prazo_indefinido = v_pi,
                           retirada_tecnico_id = p_tecnico_id, retirada_tecnico_nome = v_nome, tecnico_nao_cadastrado = v_nc,
                           endereco_indefinido = null
     where id = p_solicitacao;
  elsif v_dest = 'envio' then
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
      ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
     where nullif(btrim(v_e->>c.k), '') is null;
    if v_falta is not null then raise exception 'Preencha o endereço de envio (%)', v_falta; end if;
    update solicitacao set tipo = 'envio_dispositivo', status = 'aguardando_nf', prazo = case when v_pi then null else coalesce(p_prazo, prazo) end,
                           prazo_indefinido = case when v_pi then true when p_prazo is not null then false else prazo_indefinido end,
                           endereco_indefinido = false,
                           envio_remetente = btrim(v_e->>'envio_remetente'), envio_cep = btrim(v_e->>'envio_cep'),
                           envio_rua = btrim(v_e->>'envio_rua'), envio_numero = btrim(v_e->>'envio_numero'),
                           envio_complemento = nullif(btrim(v_e->>'envio_complemento'), ''),
                           envio_bairro = nullif(btrim(v_e->>'envio_bairro'), ''),
                           envio_cidade = btrim(v_e->>'envio_cidade'), envio_uf = upper(btrim(v_e->>'envio_uf')),
                           destinatario_documento = nullif(btrim(v_e->>'destinatario_documento'), ''),
                           retirada_tecnico_id = null, retirada_tecnico_nome = null, tecnico_nao_cadastrado = false
     where id = p_solicitacao;
  else
    raise exception 'Destino inválido: use retirada ou envio';
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'DESTINO_DEFINIDO', jsonb_build_object('status', 'separado'),
          jsonb_build_object('destino', v_dest, 'tecnico_id', p_tecnico_id, 'tecnico_nome', v_nome, 'prazo', p_prazo, 'prazo_indefinido', v_pi));
end $$;

-- ---------------------------------------------------------------- 4. Desempenho: índices
create index if not exists movimentacao_item_mov_idx         on public.movimentacao_item (movimentacao_id);
create index if not exists movimentacao_origem_idx           on public.movimentacao (local_origem_id);
create index if not exists movimentacao_destino_idx          on public.movimentacao (local_destino_id);
create index if not exists solicitacao_status_idx            on public.solicitacao (status);
create index if not exists solicitacao_responsavel_idx       on public.solicitacao (responsavel_id);
create index if not exists solicitacao_tecnico_idx           on public.solicitacao (tecnico_id);
create index if not exists solicitacao_origem_idx            on public.solicitacao (origem_id);
create index if not exists solicitacao_item_produto_idx      on public.solicitacao_item (produto_id);
create index if not exists solicitacao_item_atendido_mov_idx on public.solicitacao_item (atendido_movimentacao_id);
create index if not exists usuario_local_local_idx           on public.usuario_local (local_id);
create index if not exists auditoria_em_idx                  on public.auditoria (em);

-- ---------------------------------------------------------------- 4. Desempenho: perfil e locais visíveis
-- fn_perfil chamava fn_perfil_efetivo duas vezes.
create or replace function public.fn_perfil() returns perfil_acesso
language sql stable security definer set search_path = public as $$
  select case p::text when 'lider_estoque' then 'operador'::perfil_acesso
                      when 'servicedesk' then 'agendamento'::perfil_acesso
                      else p end
    from (select fn_perfil_efetivo() as p) x
$$;

-- Os locais que o usuário vê / opera, de uma vez (para usar com = any((select ...)) e avaliar uma vez por consulta).
create or replace function public.fn_locais_visiveis() returns integer[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(l.id), '{}') from local l where fn_pode_ver_local(l.id)
$$;
create or replace function public.fn_locais_operaveis() returns integer[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(l.id), '{}') from local l where fn_pode_operar_local(l.id)
$$;

-- ---------------------------------------------------------------- 4. Desempenho: policies (uma avaliação por consulta)
alter policy categoria_admin on public.categoria using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy cliente_admin on public.cliente using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy item_associado_admin on public.item_associado using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy local_admin on public.local using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy produto_admin on public.produto using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy tecnico_admin on public.tecnico using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy unidade_admin on public.unidade_cliente using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy usuario_admin on public.usuario using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy usuario_local_admin on public.usuario_local using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy empresa_config_admin on public.empresa_config using ((select fn_perfil()) = 'admin') with check ((select fn_perfil()) = 'admin');
alter policy categoria_ler on public.categoria using ((select fn_perfil()) is not null);
alter policy cliente_ler on public.cliente using ((select fn_perfil()) is not null);
alter policy empresa_config_ler on public.empresa_config using ((select fn_perfil()) is not null);
alter policy item_associado_ler on public.item_associado using ((select fn_perfil()) is not null);
alter policy local_ler on public.local using ((select fn_perfil()) is not null);
alter policy produto_ler on public.produto using ((select fn_perfil()) is not null);
alter policy tecnico_ler on public.tecnico using ((select fn_perfil()) is not null);
alter policy unidade_ler on public.unidade_cliente using ((select fn_perfil()) is not null);
alter policy auditoria_ler on public.auditoria using ((select fn_perfil()) = 'admin');
alter policy pedido_escrever on public.pedido_compra using ((select fn_perfil()) in ('admin','operador')) with check ((select fn_perfil()) in ('admin','operador'));
alter policy pedido_ler on public.pedido_compra using ((select fn_perfil()) in ('admin','operador','consulta'));
alter policy mov_ler on public.movimentacao
  using (local_origem_id = any ((select fn_locais_visiveis())::integer[]) or local_destino_id = any ((select fn_locais_visiveis())::integer[]));
alter policy sol_ler on public.solicitacao
  using (tecnico_id = (select auth.uid()) or (select fn_perfil())::text in ('admin','operador','consulta','agendamento')
         or ((select fn_perfil())::text = 'tecnico' and destino_id = any ((select fn_locais_visiveis())::integer[])));
alter policy sol_item_ler on public.solicitacao_item
  using ((select fn_perfil())::text in ('admin','operador','consulta','agendamento') or exists (select 1 from solicitacao s where s.id = solicitacao_item.solicitacao_id));
alter policy sol_ded_ler on public.solicitacao_dedicado
  using ((select fn_perfil())::text in ('admin','operador','consulta','agendamento') or exists (select 1 from solicitacao s where s.id = solicitacao_dedicado.solicitacao_id));
alter policy solicitacao_entrega_ler on public.solicitacao_entrega
  using ((select fn_perfil())::text in ('admin','operador','consulta','agendamento') or exists (select 1 from solicitacao s where s.id = solicitacao_entrega.solicitacao_id));
alter policy usuario_ler on public.usuario using (id = (select auth.uid()) or (select fn_perfil())::text in ('admin','operador','consulta','agendamento'));
alter policy usuario_local_ler on public.usuario_local using (usuario_id = (select auth.uid()) or (select fn_perfil()) in ('admin','consulta'));
alter policy visualizacao_ler on public.visualizacao using (usuario_id = (select auth.uid()));

-- ---------------------------------------------------------------- 4. Desempenho: saldo livre calculado uma vez por item
create or replace function public.fn_itens_faltando(s solicitacao) returns jsonb
language sql stable security definer set search_path = public as $$
  with ped as (
    select produto_id, condicao::text as condicao, sum(quantidade) as q
      from solicitacao_item where solicitacao_id = s.id and reservado_unidade_id is null
     group by 1, 2
  ), liv as materialized (
    select p.produto_id, p.condicao, p.q,
           coalesce((select sum(e.delta) from efeito_estoque e
                      where e.local_id = s.origem_id and e.produto_id = p.produto_id and e.reservado_unidade_id is null
                        and (p.condicao is null or e.condicao::text = p.condicao)), 0) as livre
      from ped p
  )
  select coalesce(jsonb_agg(jsonb_build_object('produto_id', l.produto_id, 'nome', pr.nome, 'condicao', l.condicao,
                                               'pedido', l.q, 'livre', greatest(l.livre, 0), 'falta', l.q - greatest(l.livre, 0))
                            order by pr.nome, l.condicao), '[]'::jsonb)
    from liv l join produto pr on pr.id = l.produto_id
   where s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'aberta'
     and s.origem_id is not null and l.livre < l.q
$$;

create or replace function public.fn_itens_sem_estoque(s solicitacao) returns jsonb
language sql stable security definer set search_path = public as $$
  with ped as (
    select produto_id, condicao::text as condicao, sum(quantidade) as q
      from solicitacao_item where solicitacao_id = s.id and reservado_unidade_id is null and not atendido
     group by 1, 2
  ), liv as materialized (
    select p.produto_id, p.condicao, p.q,
           coalesce((select sum(e.delta) from efeito_estoque e
                      where e.local_id = s.origem_id and e.produto_id = p.produto_id and e.reservado_unidade_id is null
                        and (p.condicao is null or e.condicao::text = p.condicao)), 0) as livre
      from ped p
  )
  select coalesce(jsonb_agg(jsonb_build_object('produto_id', l.produto_id, 'nome', pr.nome, 'condicao', l.condicao,
                                               'pedido', l.q, 'livre', greatest(l.livre, 0), 'falta', l.q - greatest(l.livre, 0))
                            order by pr.nome, l.condicao), '[]'::jsonb)
    from liv l join produto pr on pr.id = l.produto_id
   where s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text in ('aberta','em_producao')
     and s.origem_id is not null and l.livre < l.q
$$;

-- Saldo livre (sem reserva) de cada estoque/item das solicitações abertas e em produção, numa passada só
-- (a solicitacao_acoes usa no lugar de chamar fn_itens_faltando / fn_itens_sem_estoque por linha).
create or replace function public.fn_livre_pedidos()
returns table (local_id integer, produto_id integer, condicao text, livre bigint)
language sql stable security definer set search_path = public as $$
  select e.local_id, e.produto_id, e.condicao::text, sum(e.delta)::bigint
    from efeito_estoque e
   where e.reservado_unidade_id is null
     and (e.local_id, e.produto_id) in (select s.origem_id, i.produto_id
                                          from solicitacao s join solicitacao_item i on i.solicitacao_id = s.id
                                         where s.status::text in ('aberta','em_producao')
                                           and s.tipo in ('envio_dispositivo','separacao_retirada','separacao'))
   group by 1, 2, 3
$$;

-- ---------------------------------------------------------------- Views
create or replace view saldo with (security_invoker = true) as
  select local_id, produto_id, condicao, reservado_unidade_id, sum(delta) as quantidade
    from efeito_estoque
   where local_id = any ((select fn_locais_visiveis())::integer[])
   group by local_id, produto_id, condicao, reservado_unidade_id;

create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    join (select s0.id as sid, s0.movimentacao_id as mid from solicitacao s0 where s0.movimentacao_id is not null
          union
          select e.solicitacao_id, e.movimentacao_id from solicitacao_entrega e where e.movimentacao_id is not null) x on x.mid = m.id
    join solicitacao s on s.id = x.sid
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  -- Movimento sem solicitação.
  select null::bigint, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
   where not exists (select 1 from solicitacao s where s.movimentacao_id = m.id)
     and not exists (select 1 from solicitacao_entrega e where e.movimentacao_id = m.id)
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null and not s.parcial and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada'
              when 'SEPARACAO_PARCIAL' then 'separacao_parcial' when 'RETOMAR_RESTANTE' then 'restante_retomado'
              when 'DESTINO_DEFINIDO' then 'destino_definido' when 'OBS_ESTOQUE' then 'obs_estoque'
              when 'SOLICITACAO_EDITADA' then 'editada' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'DESTINO_DEFINIDO' then 5 when 'OBS_ESTOQUE' then 5 when 'SOLICITACAO_EDITADA' then 2 when 'NF_SOLICITADA' then 5 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'SOLICITACAO_EDITADA' then 'Editada, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'OBS_ESTOQUE'
              then case when nullif(e.depois->>'obs_estoque', '') is null then 'Obs. do estoque removida, por '
                        else 'Obs. do estoque, por ' end || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(': ' || nullif(e.depois->>'obs_estoque', ''), '')
              when e.acao = 'DESTINO_DEFINIDO'
              then 'Destino definido: ' || case e.depois->>'destino' when 'retirada' then 'Retirada' else 'Envio' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'RETOMAR_RESTANTE'
              then 'Restante retomado, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção' when 'separado' then 'Separados'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, e.movimentacao_id, 'entrega_parcial', e.em, 6, e.por, fn_nome_usuario(e.por),
         'Entrega parcial: ' || e.itens || ' de ' || e.total || ' itens'
           || coalesce(' · NF nº ' || e.nf_numero, '') || ', por ' || coalesce(fn_nome_usuario(e.por), '?'),
         null, null, null, null, e.codigo_rastreio, null, e.nf_arquivo
    from solicitacao_entrega e join solicitacao s on s.id = e.solicitacao_id where e.parcial
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
with lv as materialized (select * from fn_livre_pedidos())
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and f.itens_faltando <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and (select fn_perfil())::text in ('admin','operador')
          and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and (select fn_perfil())::text in ('admin','operador') and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid())) and s.tipo not in ('envio_dispositivo','separacao_retirada','separacao')) as pode_atender,
       coalesce(s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial')
          and ((select fn_perfil())::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))), false) as pode_cancelar,
       f.itens_faltando <> '[]'::jsonb as em_compra,
       f.itens_faltando as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada') and (select fn_perfil())::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       coalesce(s.tipo = 'envio_dispositivo' and s.status::text in ('aberta','em_producao','aguardando_nf')
          and ((select fn_perfil_efetivo())::text in ('admin','lider_estoque')
               or ((select fn_perfil())::text = 'operador' and s.responsavel_id = (select auth.uid()))), false) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))
               or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
                   and coalesce((select fn_perfil_efetivo())::text in ('agendamento','servicedesk'), false)))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos,
       (s.status::text = 'separado'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque','agendamento','servicedesk'), false)) as pode_definir_destino,
       s.origem_separacao,
       f.itens_sem_estoque as itens_sem_estoque,
       s.obs_estoque, fn_nome_usuario(s.obs_estoque_por) as obs_estoque_por_nome, s.obs_estoque_em,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial') and coalesce((select fn_perfil())::text in ('admin','operador'), false)) as pode_editar_obs_estoque,
       coalesce(s.status::text = 'aberta' and s.aceito_em is null and s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
          and ((select fn_perfil())::text in ('admin','agendamento') or s.tecnico_id = (select auth.uid())), false) as pode_editar,
       s.prazo, s.prazo_indefinido, s.chamado_chave
  from solicitacao s
  -- Em compra e sem estoque: o saldo livre (lv) é calculado uma vez por consulta, e não uma vez por solicitação e item;
  -- o resultado é o mesmo de fn_itens_faltando / fn_itens_sem_estoque.
  cross join lateral (select case when s.status::text = 'aberta' and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_faltando,
                             case when s.status::text in ('aberta','em_producao') and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null and not i.atendido
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_sem_estoque
                      offset 0) f;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_gravar_solicitacao(jsonb, bigint), public.fn_resumo_solicitacao(bigint)
  from public, anon, authenticated;
revoke execute on function public.chamado_em_uso(text, bigint),
  public.definir_destino(bigint, text, integer, text, boolean, date, jsonb, boolean),
  public.fn_locais_visiveis(), public.fn_locais_operaveis(), public.fn_chamado_chave(text), public.fn_livre_pedidos() from public, anon;
grant execute on function public.chamado_em_uso(text, bigint),
  public.definir_destino(bigint, text, integer, text, boolean, date, jsonb, boolean),
  public.fn_locais_visiveis(), public.fn_locais_operaveis(), public.fn_chamado_chave(text), public.fn_livre_pedidos(),
  public.fn_perfil(), public.fn_itens_faltando(solicitacao), public.fn_itens_sem_estoque(solicitacao) to authenticated;

-- ================================================================ atualizar_ajustes18
-- Ajustes 18: trocar um item da solicitação por um equivalente (grupos de equivalência cadastráveis).
-- Rode uma vez depois de atualizar_ajustes17.sql. Idempotente.
--  - grupo_equivalencia (id, nome, ativo) e produto.grupo_equivalencia_id: produtos do mesmo grupo são equivalentes.
--    Edição só pelo admin: salvar_grupo_equivalencia e definir_grupo_produto. Seed: Cases de tablet, Carregadores, Módulos Pro5 / FMC650.
--  - solicitacao_item.produto_solicitado_id (o que foi pedido; null = não trocado), trocado_por, trocado_em e troca_motivo.
--    produto_solicitado_id NÃO tem FK para produto de propósito: uma 2ª FK para produto deixaria ambíguo o embed
--    solicitacao_item(... produto(nome)) do PostgREST e quebraria a tela. A RPC é a única que grava e valida.
--    Nomes para a tela: produto_solicitado_nome e trocado_por_nome (colunas calculadas do PostgREST) e tem_equivalente.
--  - trocar_item_equivalente(p_item, p_novo_produto, p_quantidade, p_motivo) e equivalentes_item(p_item) (com o saldo livre).
--  - O débito continua usando solicitacao_item.produto_id (o que vai de fato).

-- ---------------------------------------------------------------- Grupos de equivalência
create table if not exists public.grupo_equivalencia (
  id    integer generated by default as identity primary key,
  nome  text not null,
  ativo boolean not null default true
);
create unique index if not exists grupo_equivalencia_nome_unico on public.grupo_equivalencia (lower(nome));
alter table public.grupo_equivalencia enable row level security;
drop policy if exists grupo_equivalencia_ler on public.grupo_equivalencia;
create policy grupo_equivalencia_ler on public.grupo_equivalencia for select using ((select fn_perfil()) is not null);
revoke all on public.grupo_equivalencia from anon;
revoke insert, update, delete on public.grupo_equivalencia from authenticated;
grant select on public.grupo_equivalencia to authenticated;

alter table public.produto add column if not exists grupo_equivalencia_id integer;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'produto_grupo_equivalencia_id_fkey') then
    alter table public.produto add constraint produto_grupo_equivalencia_id_fkey
      foreign key (grupo_equivalencia_id) references public.grupo_equivalencia(id);
  end if;
end $$;
create index if not exists produto_grupo_equivalencia_idx on public.produto (grupo_equivalencia_id);

-- Criar (p_id null), renomear e ativar/desativar um grupo. Devolve o id.
create or replace function public.salvar_grupo_equivalencia(p_id integer, p_nome text, p_ativo boolean default true) returns integer
language plpgsql security definer set search_path = public as $$
declare v_nome text := nullif(btrim(p_nome), ''); v_id integer;
begin
  if coalesce(fn_perfil()::text, '') <> 'admin' then
    raise exception 'Só o administrador edita os itens equivalentes' using errcode = '42501';
  end if;
  if v_nome is null then raise exception 'Informe o nome do grupo'; end if;
  if exists (select 1 from grupo_equivalencia where lower(nome) = lower(v_nome) and id is distinct from p_id) then
    raise exception 'Já existe um grupo com esse nome';
  end if;
  if p_id is null then
    insert into grupo_equivalencia (nome, ativo) values (v_nome, coalesce(p_ativo, true)) returning id into v_id;
  else
    update grupo_equivalencia set nome = v_nome, ativo = coalesce(p_ativo, ativo) where id = p_id returning id into v_id;
    if v_id is null then raise exception 'Grupo não encontrado'; end if;
  end if;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'grupo_equivalencia', v_id::text, case when p_id is null then 'INSERT' else 'UPDATE' end, null,
          jsonb_build_object('nome', v_nome, 'ativo', coalesce(p_ativo, true)));
  return v_id;
end $$;

-- Pôr (p_grupo) ou tirar (p_grupo null) um produto de um grupo. Um produto fica em no máximo um grupo.
create or replace function public.definir_grupo_produto(p_produto integer, p_grupo integer) returns void
language plpgsql security definer set search_path = public as $$
declare v_antes integer;
begin
  if coalesce(fn_perfil()::text, '') <> 'admin' then
    raise exception 'Só o administrador edita os itens equivalentes' using errcode = '42501';
  end if;
  select grupo_equivalencia_id into v_antes from produto where id = p_produto;
  if not found then raise exception 'Item não encontrado'; end if;
  if p_grupo is not null and not exists (select 1 from grupo_equivalencia where id = p_grupo) then
    raise exception 'Grupo não encontrado';
  end if;
  update produto set grupo_equivalencia_id = p_grupo where id = p_produto;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'produto', p_produto::text, 'GRUPO_EQUIVALENCIA',
          jsonb_build_object('grupo_equivalencia_id', v_antes), jsonb_build_object('grupo_equivalencia_id', p_grupo));
end $$;

-- Seed: cria os grupos e põe só os produtos que ainda não têm grupo (não desfaz o que o admin mudou).
do $$
declare v_case integer; v_carr integer; v_mod integer; v text;
begin
  insert into grupo_equivalencia (nome) select 'Cases de tablet'
   where not exists (select 1 from grupo_equivalencia where lower(nome) = lower('Cases de tablet'));
  insert into grupo_equivalencia (nome) select 'Carregadores'
   where not exists (select 1 from grupo_equivalencia where lower(nome) = lower('Carregadores'));
  insert into grupo_equivalencia (nome) select 'Módulos Pro5 / FMC650'
   where not exists (select 1 from grupo_equivalencia where lower(nome) = lower('Módulos Pro5 / FMC650'));
  select id into v_case from grupo_equivalencia where lower(nome) = lower('Cases de tablet');
  select id into v_carr from grupo_equivalencia where lower(nome) = lower('Carregadores');
  select id into v_mod  from grupo_equivalencia where lower(nome) = lower('Módulos Pro5 / FMC650');
  -- Cases: "Case Tablet ..." (4 pinos, 10 pinos, Tipo C...).
  update produto set grupo_equivalencia_id = v_case where grupo_equivalencia_id is null and nome ilike 'case%tablet%';
  -- Carregadores: "Carregador ..." (o "Plug Carregador ..." é outra peça e fica de fora).
  update produto set grupo_equivalencia_id = v_carr where grupo_equivalencia_id is null and nome ilike 'carregador%';
  -- Módulos: "Módulo PRO5 ..." e "Módulo FMC 650" (os chicotes ficam de fora). O chip da linha é mantido na troca.
  update produto set grupo_equivalencia_id = v_mod where grupo_equivalencia_id is null
     and nome ~* '^m[óo]dulo' and nome ~* '(pro ?5|fmc ?650)';
  select string_agg(g.nome || ': ' || coalesce((select string_agg(p.nome, ', ' order by p.nome) from produto p
                                                  where p.grupo_equivalencia_id = g.id), '(nenhum)'), ' | ' order by g.id)
    into v from grupo_equivalencia g;
  raise notice 'Itens equivalentes: %', v;
end $$;

-- ---------------------------------------------------------------- A troca
alter table public.solicitacao_item add column if not exists produto_solicitado_id integer;
alter table public.solicitacao_item add column if not exists trocado_por uuid;
alter table public.solicitacao_item add column if not exists trocado_em timestamptz;
alter table public.solicitacao_item add column if not exists troca_motivo text;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'solicitacao_item_trocado_por_fkey') then
    alter table public.solicitacao_item add constraint solicitacao_item_trocado_por_fkey
      foreign key (trocado_por) references public.usuario(id);
  end if;
end $$;

-- Linha única por produto atual + produto pedido, só entre as linhas não entregues (as entregues não mudam mais).
drop index if exists public.solicitacao_item_unico;
create unique index solicitacao_item_unico
  on public.solicitacao_item (solicitacao_id, produto_id, condicao, coalesce(produto_solicitado_id, 0),
                              coalesce(reservar_para_unidade_id, 0), coalesce(reservado_unidade_id, 0))
  nulls not distinct where not atendido;

-- Colunas calculadas para o PostgREST: solicitacao_item(..., produto_solicitado_nome, trocado_por_nome, tem_equivalente).
create or replace function public.produto_solicitado_nome(i solicitacao_item) returns text
language sql stable security definer set search_path = public as $$
  select nome from produto where id = i.produto_solicitado_id
$$;
create or replace function public.trocado_por_nome(i solicitacao_item) returns text
language sql stable security definer set search_path = public as $$
  select nome from usuario where id = i.trocado_por
$$;
-- O produto pedido (o original) tem outro produto ativo no mesmo grupo ativo.
create or replace function public.tem_equivalente(i solicitacao_item) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from produto o join grupo_equivalencia g on g.id = o.grupo_equivalencia_id and g.ativo
                   join produto e on e.grupo_equivalencia_id = g.id and e.ativo and e.id <> o.id
                  where o.id = coalesce(i.produto_solicitado_id, i.produto_id))
$$;

-- Quem troca: admin, ou operador/líder que é o responsável ou opera o estoque da solicitação; etapas antes do débito.
create or replace function public.fn_pode_trocar_equivalente(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada')
    and s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
    and (fn_perfil()::text = 'admin'
         or (fn_perfil()::text = 'operador'
             and ((s.responsavel_id is not null and s.responsavel_id = auth.uid()) or fn_perfil_efetivo()::text = 'lider_estoque'
                  or fn_pode_operar_local(fn_local_responsavel(s))))), false)
$$;

-- Os equivalentes da linha (o grupo do produto pedido), com o saldo livre no estoque de origem e na condição da linha.
create or replace function public.equivalentes_item(p_item bigint)
returns table (produto_id integer, nome text, usa_chip boolean, livre bigint, atual boolean, original boolean)
language sql stable security definer set search_path = public as $$
  select e.id, e.nome, e.usa_chip,
         greatest(coalesce((select sum(x.delta) from efeito_estoque x
                             where x.local_id = s.origem_id and x.produto_id = e.id and x.reservado_unidade_id is null
                               and (i.condicao is null or x.condicao::text = i.condicao::text)), 0), 0)::bigint,
         e.id = i.produto_id, e.id = coalesce(i.produto_solicitado_id, i.produto_id)
    from solicitacao_item i
    join solicitacao s on s.id = i.solicitacao_id
    join produto o on o.id = coalesce(i.produto_solicitado_id, i.produto_id)
    join grupo_equivalencia g on g.id = o.grupo_equivalencia_id and g.ativo
    join produto e on e.grupo_equivalencia_id = g.id and (e.ativo or e.id = i.produto_id)
   where i.id = p_item and fn_perfil() is not null
   order by e.id <> coalesce(i.produto_solicitado_id, i.produto_id), e.nome
$$;

-- p_quantidade null (ou a da linha): troca a linha inteira; menor: divide a linha (a original fica com o restante).
-- Voltar ao produto pedido limpa a troca. Em produção a linha trocada fica desmarcada no checklist; nas etapas
-- seguintes (Separados, Aguardando NF/retirada) continua marcada, porque lá o checklist já está fechado.
create or replace function public.trocar_item_equivalente(p_item bigint, p_novo_produto integer, p_quantidade integer default null,
                                                          p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
declare
  i solicitacao_item; s solicitacao; v_orig integer; v_grupo integer; v_q integer; v_sol integer; v_t bigint;
  v_motivo text := nullif(btrim(p_motivo), ''); v_desmarca boolean; v_de text; v_para text;
begin
  select * into i from solicitacao_item where id = p_item;
  if not found then raise exception 'Item não encontrado'; end if;
  select * into s from solicitacao where id = i.solicitacao_id for update;
  select * into i from solicitacao_item where id = p_item;
  if s.status::text not in ('em_producao','separado','aguardando_nf','aguardando_retirada') then
    raise exception 'A troca por equivalente só vale da produção até antes da baixa do estoque';
  end if;
  if not fn_pode_trocar_equivalente(s) then
    raise exception 'Só o responsável, o operador, o líder de estoque ou o administrador trocam itens' using errcode = '42501';
  end if;
  if i.atendido then raise exception 'Este item já foi entregue'; end if;
  if char_length(v_motivo) > 500 then raise exception 'O motivo tem no máximo 500 caracteres'; end if;

  v_orig := coalesce(i.produto_solicitado_id, i.produto_id);
  select o.grupo_equivalencia_id into v_grupo
    from produto o join grupo_equivalencia g on g.id = o.grupo_equivalencia_id and g.ativo where o.id = v_orig;
  if p_novo_produto is null or p_novo_produto = i.produto_id or v_grupo is null
     or not exists (select 1 from produto where id = p_novo_produto and grupo_equivalencia_id = v_grupo
                                               and (ativo or id = v_orig)) then
    raise exception 'Esse item não é equivalente';
  end if;
  v_q := coalesce(p_quantidade, i.quantidade);
  if v_q < 1 or v_q > i.quantidade then raise exception 'Quantidade inválida: de 1 a %', i.quantidade; end if;

  v_sol := case when p_novo_produto = v_orig then null else v_orig end;
  v_desmarca := s.status::text = 'em_producao';
  -- Já existe uma linha igual (mesmo produto, pedido, condição e reserva) não entregue: junta nela.
  select t.id into v_t from solicitacao_item t
   where t.solicitacao_id = i.solicitacao_id and t.id <> i.id and not t.atendido and t.produto_id = p_novo_produto
     and t.condicao is not distinct from i.condicao and t.produto_solicitado_id is not distinct from v_sol
     and t.reservar_para_unidade_id is not distinct from i.reservar_para_unidade_id
     and t.reservado_unidade_id is not distinct from i.reservado_unidade_id;

  if v_q = i.quantidade then
    if v_t is not null then
      delete from solicitacao_item where id = i.id;
    else
      update solicitacao_item set produto_id = p_novo_produto, produto_solicitado_id = v_sol,
             trocado_por = case when v_sol is null then null else auth.uid() end,
             trocado_em = case when v_sol is null then null else now() end,
             troca_motivo = case when v_sol is null then null else v_motivo end,
             separado = case when v_desmarca then false else separado end,
             separado_por = case when v_desmarca then null else separado_por end,
             separado_em = case when v_desmarca then null else separado_em end
       where id = i.id;
    end if;
  else
    update solicitacao_item set quantidade = quantidade - v_q where id = i.id;
    if v_t is null then
      insert into solicitacao_item (solicitacao_id, produto_id, quantidade, condicao, reservar_para_unidade_id, reservado_unidade_id,
                                    separado, separado_por, separado_em, produto_solicitado_id, trocado_por, trocado_em, troca_motivo)
      values (i.solicitacao_id, p_novo_produto, v_q, i.condicao, i.reservar_para_unidade_id, i.reservado_unidade_id,
              not v_desmarca and i.separado, case when not v_desmarca then i.separado_por end,
              case when not v_desmarca then i.separado_em end, v_sol,
              case when v_sol is not null then auth.uid() end, case when v_sol is not null then now() end,
              case when v_sol is not null then v_motivo end);
    end if;
  end if;
  if v_t is not null then
    update solicitacao_item set quantidade = quantidade + v_q,
           trocado_por = case when v_sol is null then null else auth.uid() end,
           trocado_em = case when v_sol is null then null else now() end,
           troca_motivo = case when v_sol is null then null else coalesce(v_motivo, troca_motivo) end,
           separado = case when v_desmarca then false else separado and i.separado end,
           separado_por = case when v_desmarca then null else separado_por end,
           separado_em = case when v_desmarca then null else separado_em end
     where id = v_t;
  end if;

  select nome into v_de from produto where id = i.produto_id;
  select nome into v_para from produto where id = p_novo_produto;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', i.solicitacao_id::text, 'TROCA_EQUIVALENTE',
          jsonb_build_object('item_id', i.id, 'produto_id', i.produto_id, 'nome', v_de, 'quantidade', i.quantidade),
          jsonb_build_object('produto_id', p_novo_produto, 'nome', v_para, 'quantidade', v_q, 'motivo', v_motivo,
                             'original', v_sol is null, 'produto_solicitado_id', v_orig));
end $$;

-- ---------------------------------------------------------------- Trajeto e ações
create or replace function public.fn_eventos_solicitacao(p_sol bigint)
returns table (quando timestamptz, usuario_id uuid, acao text, antes jsonb, depois jsonb)
language sql stable security definer set search_path = public as $$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA','NF_SOLICITADA','SEPARACAO_PARCIAL','RETOMAR_RESTANTE','DESTINO_DEFINIDO','OBS_ESTOQUE','SOLICITACAO_EDITADA','TROCA_EQUIVALENTE')
$$;

create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    join (select s0.id as sid, s0.movimentacao_id as mid from solicitacao s0 where s0.movimentacao_id is not null
          union
          select e.solicitacao_id, e.movimentacao_id from solicitacao_entrega e where e.movimentacao_id is not null) x on x.mid = m.id
    join solicitacao s on s.id = x.sid
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  -- Movimento sem solicitação.
  select null::bigint, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
   where not exists (select 1 from solicitacao s where s.movimentacao_id = m.id)
     and not exists (select 1 from solicitacao_entrega e where e.movimentacao_id = m.id)
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null and not s.parcial and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada'
              when 'SEPARACAO_PARCIAL' then 'separacao_parcial' when 'RETOMAR_RESTANTE' then 'restante_retomado'
              when 'DESTINO_DEFINIDO' then 'destino_definido' when 'OBS_ESTOQUE' then 'obs_estoque'
              when 'SOLICITACAO_EDITADA' then 'editada' when 'TROCA_EQUIVALENTE' then 'item_trocado' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'DESTINO_DEFINIDO' then 5 when 'OBS_ESTOQUE' then 5 when 'SOLICITACAO_EDITADA' then 2 when 'TROCA_EQUIVALENTE' then 5 when 'NF_SOLICITADA' then 5 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'TROCA_EQUIVALENTE'
              then 'Item trocado: ' || coalesce(e.depois->>'quantidade', '?') || '× ' || coalesce(e.antes->>'nome', '?') || ' → '
                   || coalesce(e.depois->>'nome', '?')
                   || case when coalesce((e.depois->>'original')::boolean, false) then ' (voltou ao pedido)' else '' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'SOLICITACAO_EDITADA' then 'Editada, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'OBS_ESTOQUE'
              then case when nullif(e.depois->>'obs_estoque', '') is null then 'Obs. do estoque removida, por '
                        else 'Obs. do estoque, por ' end || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(': ' || nullif(e.depois->>'obs_estoque', ''), '')
              when e.acao = 'DESTINO_DEFINIDO'
              then 'Destino definido: ' || case e.depois->>'destino' when 'retirada' then 'Retirada' else 'Envio' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'RETOMAR_RESTANTE'
              then 'Restante retomado, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção' when 'separado' then 'Separados'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, e.movimentacao_id, 'entrega_parcial', e.em, 6, e.por, fn_nome_usuario(e.por),
         'Entrega parcial: ' || e.itens || ' de ' || e.total || ' itens'
           || coalesce(' · NF nº ' || e.nf_numero, '') || ', por ' || coalesce(fn_nome_usuario(e.por), '?'),
         null, null, null, null, e.codigo_rastreio, null, e.nf_arquivo
    from solicitacao_entrega e join solicitacao s on s.id = e.solicitacao_id where e.parcial
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
with lv as materialized (select * from fn_livre_pedidos())
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and f.itens_faltando <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and (select fn_perfil())::text in ('admin','operador')
          and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and (select fn_perfil())::text in ('admin','operador') and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid())) and s.tipo not in ('envio_dispositivo','separacao_retirada','separacao')) as pode_atender,
       coalesce(s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial')
          and ((select fn_perfil())::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))), false) as pode_cancelar,
       f.itens_faltando <> '[]'::jsonb as em_compra,
       f.itens_faltando as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada') and (select fn_perfil())::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       coalesce(s.tipo = 'envio_dispositivo' and s.status::text in ('aberta','em_producao','aguardando_nf')
          and ((select fn_perfil_efetivo())::text in ('admin','lider_estoque')
               or ((select fn_perfil())::text = 'operador' and s.responsavel_id = (select auth.uid()))), false) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))
               or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
                   and coalesce((select fn_perfil_efetivo())::text in ('agendamento','servicedesk'), false)))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos,
       (s.status::text = 'separado'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque','agendamento','servicedesk'), false)) as pode_definir_destino,
       s.origem_separacao,
       f.itens_sem_estoque as itens_sem_estoque,
       s.obs_estoque, fn_nome_usuario(s.obs_estoque_por) as obs_estoque_por_nome, s.obs_estoque_em,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial') and coalesce((select fn_perfil())::text in ('admin','operador'), false)) as pode_editar_obs_estoque,
       coalesce(s.status::text = 'aberta' and s.aceito_em is null and s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
          and ((select fn_perfil())::text in ('admin','agendamento') or s.tecnico_id = (select auth.uid())), false) as pode_editar,
       s.prazo, s.prazo_indefinido, s.chamado_chave,
       coalesce(s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
          and ((select fn_perfil())::text = 'admin'
               or ((select fn_perfil())::text = 'operador'
                   and ((s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))
                        or (select fn_perfil_efetivo())::text = 'lider_estoque'
                        or fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])))), false) as pode_trocar_equivalente,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.produto_solicitado_id is not null)::int as itens_trocados
  from solicitacao s
  -- Em compra e sem estoque: o saldo livre (lv) é calculado uma vez por consulta, e não uma vez por solicitação e item;
  -- o resultado é o mesmo de fn_itens_faltando / fn_itens_sem_estoque.
  cross join lateral (select case when s.status::text = 'aberta' and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_faltando,
                             case when s.status::text in ('aberta','em_producao') and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null and not i.atendido
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_sem_estoque
                      offset 0) f;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.salvar_grupo_equivalencia(integer, text, boolean), public.definir_grupo_produto(integer, integer),
  public.produto_solicitado_nome(solicitacao_item), public.trocado_por_nome(solicitacao_item), public.tem_equivalente(solicitacao_item),
  public.fn_pode_trocar_equivalente(solicitacao), public.equivalentes_item(bigint),
  public.trocar_item_equivalente(bigint, integer, integer, text) from public, anon;
grant execute on function public.salvar_grupo_equivalencia(integer, text, boolean), public.definir_grupo_produto(integer, integer),
  public.produto_solicitado_nome(solicitacao_item), public.trocado_por_nome(solicitacao_item), public.tem_equivalente(solicitacao_item),
  public.fn_pode_trocar_equivalente(solicitacao), public.equivalentes_item(bigint),
  public.trocar_item_equivalente(bigint, integer, integer, text), public.fn_eventos_solicitacao(bigint) to authenticated;

-- ================================================================ atualizar_ajustes19
-- Ajustes 19: a troca por equivalente leva o kit junto; o admin edita a solicitação em produção, com motivo.
-- Rode uma vez depois de atualizar_ajustes18.sql. Idempotente.
--  - Kit na troca: calculado pelo cadastro (item_associado), porque as linhas da solicitação são somadas (não há vínculo
--    pai → periférico). Sai o kit do item antigo e entra o do novo, na proporção da quantidade trocada; o que é comum
--    aos dois kits não muda. Não tira mais do que existe nas linhas não entregues.
--    * O que sai de uma linha pedida vai para solicitacao_item_removido (histórico "removido na troca"): não é mais linha,
--      então não tem débito, não entra no checklist nem no em compra. O que sai de uma linha que entrou numa troca
--      (kit da troca) é só tirado.
--    * O que entra: primeiro restaura o que foi removido na troca (voltar ao original restaura o kit); o resto vira linha
--      com solicitacao_item.kit_troca_item_id (a linha do item trocado): o selo "kit da troca". Entra no checklist e no débito.
--    * Kit do item antigo com grupo (ex.: case do tablet): vale a opção do grupo que está nas linhas.
--      Kit do novo com grupo: p_escolhas {"<grupo>": produto_id ou 0}; obrigatória quando o produto tem kit_escolha_obrigatoria.
--    * Opcionais do kit não entram nem saem (não dá para saber se foram pedidos).
--  - editar_solicitacao(p_solicitacao, p, p_motivo): também o admin em produção, com motivo (>= 5 caracteres).

-- ---------------------------------------------------------------- Kit na troca: estrutura
alter table public.solicitacao_item add column if not exists kit_troca_item_id bigint;

create table if not exists public.solicitacao_item_removido (
  id              bigint generated by default as identity primary key,
  solicitacao_id  bigint not null references public.solicitacao(id),
  produto_id      integer not null references public.produto(id),
  condicao        condicao_item,
  quantidade      integer not null check (quantidade > 0),
  item_trocado_id bigint,
  por             uuid references public.usuario(id),
  em              timestamptz not null default now()
);
create unique index if not exists solicitacao_item_removido_unico
  on public.solicitacao_item_removido (solicitacao_id, produto_id, condicao) nulls not distinct;
alter table public.solicitacao_item_removido enable row level security;
drop policy if exists solicitacao_item_removido_ler on public.solicitacao_item_removido;
create policy solicitacao_item_removido_ler on public.solicitacao_item_removido for select
  using ((select fn_perfil())::text in ('admin','operador','consulta','agendamento')
         or exists (select 1 from solicitacao s where s.id = solicitacao_item_removido.solicitacao_id));
revoke all on public.solicitacao_item_removido from anon;
revoke insert, update, delete on public.solicitacao_item_removido from authenticated;
grant select on public.solicitacao_item_removido to authenticated;

-- A linha do kit da troca não se junta com a linha pedida do mesmo item.
drop index if exists public.solicitacao_item_unico;
create unique index solicitacao_item_unico
  on public.solicitacao_item (solicitacao_id, produto_id, condicao, coalesce(produto_solicitado_id, 0), (kit_troca_item_id is not null),
                              coalesce(reservar_para_unidade_id, 0), coalesce(reservado_unidade_id, 0))
  nulls not distinct where not atendido;

-- Kit de uma unidade do produto (como a Nova solicitação monta o padrão): os não opcionais sem grupo, a opção escolhida
-- em cada grupo (p_escolhas {"grupo": produto_id}) e, um nível abaixo, os não opcionais de cada peça.
create or replace function public.fn_kit_produto(p_produto integer, p_escolhas jsonb default '{}'::jsonb)
returns table (produto_id integer, quantidade integer)
language sql stable security definer set search_path = public as $$
  with n0 as (
    select a.associado_id as pid, a.quantidade as q
      from item_associado a
     where a.produto_id = p_produto
       and ((a.grupo is null and not coalesce(a.opcional, false))
            or (a.grupo is not null and nullif(coalesce(p_escolhas, '{}'::jsonb)->>a.grupo, '')::int = a.associado_id))
  ), n1 as (
    select b.associado_id as pid, b.quantidade * n0.q as q
      from n0 join item_associado b on b.produto_id = n0.pid and b.grupo is null and not coalesce(b.opcional, false)
  )
  select pid, sum(q)::int from (select * from n0 union all select * from n1) x where pid <> p_produto group by pid
$$;

-- Opção de cada grupo do kit do produto que está nas linhas (não entregues) da solicitação.
create or replace function public.fn_kit_escolhas_linhas(p_sol bigint, p_produto integer) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(g, m), '{}'::jsonb)
    from (select a.grupo as g, min(a.associado_id) as m
            from item_associado a
           where a.produto_id = p_produto and a.grupo is not null
             and exists (select 1 from solicitacao_item x where x.solicitacao_id = p_sol and x.produto_id = a.associado_id and not x.atendido)
           group by a.grupo) z
$$;

-- Saldo livre (sem reserva) de um item num estoque.
create or replace function public.fn_livre_local(p_local integer, p_produto integer, p_condicao text default null) returns bigint
language sql stable security definer set search_path = public as $$
  select greatest(coalesce(sum(e.delta), 0), 0)::bigint from efeito_estoque e
   where e.local_id = p_local and e.produto_id = p_produto and e.reservado_unidade_id is null
     and (p_condicao is null or e.condicao::text = p_condicao)
$$;

-- ---------------------------------------------------------------- Equivalentes com a prévia do kit (por unidade trocada)
drop function if exists public.equivalentes_item(bigint);
-- kit_sai / kit_entra: [{produto_id, nome, quantidade (por unidade trocada), livre (só no entra)}], só a diferença entre os kits.
-- kit_grupos: [{grupo, obrigatorio, opcoes: [{produto_id, nome, livre, leva: [{produto_id, nome, quantidade}]}]}] do kit do novo.
create or replace function public.equivalentes_item(p_item bigint)
returns table (produto_id integer, nome text, usa_chip boolean, livre bigint, atual boolean, original boolean,
               kit_sai jsonb, kit_entra jsonb, kit_grupos jsonb)
language sql stable security definer set search_path = public as $$
  with base as (
    select i.*, s.origem_id, coalesce(i.produto_solicitado_id, i.produto_id) as orig
      from solicitacao_item i join solicitacao s on s.id = i.solicitacao_id
     where i.id = p_item and fn_perfil() is not null
  ), velho as (
    select k.* from base b, fn_kit_produto(b.produto_id, fn_kit_escolhas_linhas(b.solicitacao_id, b.produto_id)) k
  ), eq as (
    select e.*, e.id as eid from base b
      join produto o on o.id = b.orig
      join grupo_equivalencia g on g.id = o.grupo_equivalencia_id and g.ativo
      join produto e on e.grupo_equivalencia_id = g.id and (e.ativo or e.id = b.produto_id)
  )
  select e.id, e.nome, e.usa_chip,
         fn_livre_local(b.origem_id, e.id, b.condicao::text),
         e.id = b.produto_id, e.id = b.orig,
         (select coalesce(jsonb_agg(jsonb_build_object('produto_id', v.produto_id, 'nome', p.nome, 'quantidade', v.quantidade - coalesce(n.quantidade, 0))
                                    order by p.nome), '[]'::jsonb)
            from velho v join produto p on p.id = v.produto_id
            left join fn_kit_produto(e.id) n on n.produto_id = v.produto_id
           where e.id <> b.produto_id and v.produto_id <> e.id and v.quantidade > coalesce(n.quantidade, 0)),
         (select coalesce(jsonb_agg(jsonb_build_object('produto_id', n.produto_id, 'nome', p.nome, 'quantidade', n.quantidade - coalesce(v.quantidade, 0),
                                                       'livre', fn_livre_local(b.origem_id, n.produto_id)) order by p.nome), '[]'::jsonb)
            from fn_kit_produto(e.id) n join produto p on p.id = n.produto_id
            left join velho v on v.produto_id = n.produto_id
           where e.id <> b.produto_id and n.produto_id <> b.produto_id and n.quantidade > coalesce(v.quantidade, 0)),
         (select coalesce(jsonb_agg(jsonb_build_object('grupo', gr.grupo, 'obrigatorio', e.kit_escolha_obrigatoria, 'opcoes', gr.opcoes)
                                    order by gr.grupo), '[]'::jsonb)
            from (select a.grupo,
                         jsonb_agg(jsonb_build_object('produto_id', a.associado_id, 'nome', p.nome,
                                                      'livre', fn_livre_local(b.origem_id, a.associado_id),
                                                      'leva', (select coalesce(jsonb_agg(jsonb_build_object('produto_id', k.produto_id, 'nome', pk.nome,
                                                                                                            'quantidade', k.quantidade)), '[]'::jsonb)
                                                                 from fn_kit_produto(a.associado_id) k join produto pk on pk.id = k.produto_id))
                                   order by p.nome) as opcoes
                    from item_associado a join produto p on p.id = a.associado_id
                   where a.produto_id = e.id and a.grupo is not null and e.id <> b.produto_id
                   group by a.grupo) gr)
    from base b, eq e
   order by e.id <> b.orig, e.nome
$$;

-- ---------------------------------------------------------------- A troca (com o kit)
drop function if exists public.trocar_item_equivalente(bigint, integer, integer, text);
create or replace function public.trocar_item_equivalente(p_item bigint, p_novo_produto integer, p_quantidade integer default null,
                                                          p_motivo text default null, p_escolhas jsonb default null,
                                                          p_com_kit boolean default true) returns void
language plpgsql security definer set search_path = public as $$
declare
  i solicitacao_item; s solicitacao; v_orig integer; v_grupo integer; v_q integer; v_sol integer; v_t bigint; v_ref bigint;
  v_motivo text := nullif(btrim(p_motivo), ''); v_desmarca boolean; v_de text; v_para text;
  v_esc_velho jsonb; v_esc_novo jsonb := coalesce(p_escolhas, '{}'::jsonb); v_faltam text; v_kit boolean;
  r record; l solicitacao_item; rm solicitacao_item_removido; v_rest integer; v_k integer; v_cond condicao_item; v_lid bigint;
  v_sai jsonb := '[]'::jsonb; v_entra jsonb := '[]'::jsonb;
begin
  select * into i from solicitacao_item where id = p_item;
  if not found then raise exception 'Item não encontrado'; end if;
  select * into s from solicitacao where id = i.solicitacao_id for update;
  select * into i from solicitacao_item where id = p_item;
  if s.status::text not in ('em_producao','separado','aguardando_nf','aguardando_retirada') then
    raise exception 'A troca por equivalente só vale da produção até antes da baixa do estoque';
  end if;
  if not fn_pode_trocar_equivalente(s) then
    raise exception 'Só o responsável, o operador, o líder de estoque ou o administrador trocam itens' using errcode = '42501';
  end if;
  if i.atendido then raise exception 'Este item já foi entregue'; end if;
  if char_length(v_motivo) > 500 then raise exception 'O motivo tem no máximo 500 caracteres'; end if;

  v_orig := coalesce(i.produto_solicitado_id, i.produto_id);
  select o.grupo_equivalencia_id into v_grupo
    from produto o join grupo_equivalencia g on g.id = o.grupo_equivalencia_id and g.ativo where o.id = v_orig;
  if p_novo_produto is null or p_novo_produto = i.produto_id or v_grupo is null
     or not exists (select 1 from produto where id = p_novo_produto and grupo_equivalencia_id = v_grupo
                                               and (ativo or id = v_orig)) then
    raise exception 'Esse item não é equivalente';
  end if;
  v_q := coalesce(p_quantidade, i.quantidade);
  if v_q < 1 or v_q > i.quantidade then raise exception 'Quantidade inválida: de 1 a %', i.quantidade; end if;

  -- Grupos obrigatórios do kit do novo (ex.: tablet): uma escolha (ou 0 = nenhum) em cada grupo.
  if coalesce(p_com_kit, true) and exists (select 1 from produto where id = p_novo_produto and kit_escolha_obrigatoria) then
    select string_agg(distinct a.grupo, ', ') into v_faltam from item_associado a
     where a.produto_id = p_novo_produto and a.grupo is not null and nullif(v_esc_novo->>a.grupo, '') is null;
    if v_faltam is not null then raise exception 'Escolha uma opção do kit em: %', v_faltam; end if;
  end if;
  v_esc_velho := fn_kit_escolhas_linhas(s.id, i.produto_id);
  -- Sem o kit do antigo nas linhas (pediu sem kit): o kit do novo também não entra.
  v_kit := coalesce(p_com_kit, true)
           and (not exists (select 1 from fn_kit_produto(i.produto_id, v_esc_velho))
                or exists (select 1 from fn_kit_produto(i.produto_id, v_esc_velho) k join solicitacao_item x
                             on x.solicitacao_id = s.id and x.produto_id = k.produto_id and not x.atendido));

  v_sol := case when p_novo_produto = v_orig then null else v_orig end;
  v_desmarca := s.status::text = 'em_producao';
  -- Já existe uma linha igual (mesmo produto, pedido, condição, reserva e origem) não entregue: junta nela.
  select t.id into v_t from solicitacao_item t
   where t.solicitacao_id = i.solicitacao_id and t.id <> i.id and not t.atendido and t.produto_id = p_novo_produto
     and t.condicao is not distinct from i.condicao and t.produto_solicitado_id is not distinct from v_sol
     and (t.kit_troca_item_id is null) = (i.kit_troca_item_id is null)
     and t.reservar_para_unidade_id is not distinct from i.reservar_para_unidade_id
     and t.reservado_unidade_id is not distinct from i.reservado_unidade_id;

  if v_q = i.quantidade then
    if v_t is not null then
      delete from solicitacao_item where id = i.id;
    else
      update solicitacao_item set produto_id = p_novo_produto, produto_solicitado_id = v_sol,
             trocado_por = case when v_sol is null then null else auth.uid() end,
             trocado_em = case when v_sol is null then null else now() end,
             troca_motivo = case when v_sol is null then null else v_motivo end,
             separado = case when v_desmarca then false else separado end,
             separado_por = case when v_desmarca then null else separado_por end,
             separado_em = case when v_desmarca then null else separado_em end
       where id = i.id;
      v_ref := i.id;
    end if;
  else
    update solicitacao_item set quantidade = quantidade - v_q where id = i.id;
    if v_t is null then
      insert into solicitacao_item (solicitacao_id, produto_id, quantidade, condicao, reservar_para_unidade_id, reservado_unidade_id,
                                    separado, separado_por, separado_em, produto_solicitado_id, trocado_por, trocado_em, troca_motivo,
                                    kit_troca_item_id)
      values (i.solicitacao_id, p_novo_produto, v_q, i.condicao, i.reservar_para_unidade_id, i.reservado_unidade_id,
              not v_desmarca and i.separado, case when not v_desmarca then i.separado_por end,
              case when not v_desmarca then i.separado_em end, v_sol,
              case when v_sol is not null then auth.uid() end, case when v_sol is not null then now() end,
              case when v_sol is not null then v_motivo end, i.kit_troca_item_id)
      returning id into v_ref;
    end if;
  end if;
  if v_t is not null then
    update solicitacao_item set quantidade = quantidade + v_q,
           trocado_por = case when v_sol is null then null else auth.uid() end,
           trocado_em = case when v_sol is null then null else now() end,
           troca_motivo = case when v_sol is null then null else coalesce(v_motivo, troca_motivo) end,
           separado = case when v_desmarca then false else separado and i.separado end,
           separado_por = case when v_desmarca then null else separado_por end,
           separado_em = case when v_desmarca then null else separado_em end
     where id = v_t;
    v_ref := v_t;
  end if;

  -- Kit: só a diferença entre o kit do antigo e o do novo, vezes a quantidade trocada.
  if v_kit then
    for r in select coalesce(n.produto_id, o.produto_id) as pid,
                    (coalesce(n.quantidade, 0) - coalesce(o.quantidade, 0)) * v_q as d
               from fn_kit_produto(p_novo_produto, v_esc_novo) n
               full join fn_kit_produto(i.produto_id, v_esc_velho) o on o.produto_id = n.produto_id
              where coalesce(n.quantidade, 0) <> coalesce(o.quantidade, 0)
                and coalesce(n.produto_id, o.produto_id) not in (i.produto_id, p_novo_produto)
              order by 1 loop
      if r.d < 0 then
        -- Sai: primeiro das linhas que entraram numa troca (só tira); depois das pedidas (vai para o removido na troca).
        v_rest := -r.d;
        for l in select * from solicitacao_item where solicitacao_id = s.id and produto_id = r.pid and not atendido
                  order by (kit_troca_item_id is null), id desc loop
          exit when v_rest = 0;
          v_k := least(v_rest, l.quantidade);
          if v_k = l.quantidade then delete from solicitacao_item where id = l.id;
          else update solicitacao_item set quantidade = quantidade - v_k where id = l.id; end if;
          if l.kit_troca_item_id is null then
            update solicitacao_item_removido set quantidade = quantidade + v_k, item_trocado_id = v_ref, por = auth.uid(), em = now()
             where solicitacao_id = s.id and produto_id = r.pid and condicao is not distinct from l.condicao;
            if not found then
              insert into solicitacao_item_removido (solicitacao_id, produto_id, condicao, quantidade, item_trocado_id, por)
              values (s.id, r.pid, l.condicao, v_k, v_ref, auth.uid());
            end if;
          end if;
          v_rest := v_rest - v_k;
        end loop;
        v_k := -r.d - v_rest;
        if v_k > 0 then
          v_sai := v_sai || jsonb_build_object('produto_id', r.pid, 'nome', (select nome from produto where id = r.pid), 'quantidade', v_k);
        end if;
      else
        -- Entra: primeiro restaura o que foi removido na troca; o resto vira linha do kit da troca.
        v_rest := r.d;
        for rm in select * from solicitacao_item_removido where solicitacao_id = s.id and produto_id = r.pid order by id loop
          exit when v_rest = 0;
          v_k := least(v_rest, rm.quantidade);
          if v_k = rm.quantidade then delete from solicitacao_item_removido where id = rm.id;
          else update solicitacao_item_removido set quantidade = quantidade - v_k where id = rm.id; end if;
          select id into v_lid from solicitacao_item
           where solicitacao_id = s.id and produto_id = r.pid and not atendido and condicao is not distinct from rm.condicao
             and produto_solicitado_id is null and kit_troca_item_id is null
             and reservar_para_unidade_id is null and reservado_unidade_id is null;
          if v_lid is not null then
            update solicitacao_item set quantidade = quantidade + v_k,
                   separado = not v_desmarca and separado, separado_por = case when v_desmarca then null else separado_por end,
                   separado_em = case when v_desmarca then null else separado_em end
             where id = v_lid;
          else
            insert into solicitacao_item (solicitacao_id, produto_id, quantidade, condicao, separado, separado_por, separado_em)
            values (s.id, r.pid, v_k, rm.condicao, not v_desmarca, case when not v_desmarca then auth.uid() end,
                    case when not v_desmarca then now() end);
          end if;
          v_rest := v_rest - v_k;
        end loop;
        if v_rest > 0 then
          v_cond := case when (select usa_chip from produto where id = r.pid) then null else 'novo' end;
          select id into v_lid from solicitacao_item
           where solicitacao_id = s.id and produto_id = r.pid and not atendido and condicao is not distinct from v_cond
             and produto_solicitado_id is null and kit_troca_item_id is not null
             and reservar_para_unidade_id is null and reservado_unidade_id is null;
          if v_lid is not null then
            update solicitacao_item set quantidade = quantidade + v_rest, kit_troca_item_id = v_ref,
                   separado = not v_desmarca and separado, separado_por = case when v_desmarca then null else separado_por end,
                   separado_em = case when v_desmarca then null else separado_em end
             where id = v_lid;
          else
            insert into solicitacao_item (solicitacao_id, produto_id, quantidade, condicao, kit_troca_item_id, separado, separado_por, separado_em)
            values (s.id, r.pid, v_rest, v_cond, v_ref, not v_desmarca, case when not v_desmarca then auth.uid() end,
                    case when not v_desmarca then now() end);
          end if;
        end if;
        v_entra := v_entra || jsonb_build_object('produto_id', r.pid, 'nome', (select nome from produto where id = r.pid), 'quantidade', r.d);
      end if;
    end loop;
  end if;

  select nome into v_de from produto where id = i.produto_id;
  select nome into v_para from produto where id = p_novo_produto;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', i.solicitacao_id::text, 'TROCA_EQUIVALENTE',
          jsonb_build_object('item_id', i.id, 'produto_id', i.produto_id, 'nome', v_de, 'quantidade', i.quantidade),
          jsonb_build_object('produto_id', p_novo_produto, 'nome', v_para, 'quantidade', v_q, 'motivo', v_motivo,
                             'original', v_sol is null, 'produto_solicitado_id', v_orig, 'item_id', v_ref,
                             'kit_sai', v_sai, 'kit_entra', v_entra, 'escolhas', v_esc_novo));
end $$;

-- ---------------------------------------------------------------- Editar em produção (admin, com motivo)
create or replace function public.fn_gravar_solicitacao(p jsonb, p_id bigint) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer := nullif(p->>'origem_id','')::int; v_id bigint; v_v text;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
  v_prazo date; v_total integer; v_sla jsonb;
  v_indef boolean := coalesce(nullif(p->>'endereco_indefinido','')::boolean, false);
  v_tec integer := nullif(p->>'retirada_tecnico_id','')::int;
  v_tec_nome text := nullif(btrim(p->>'retirada_tecnico_nome'), '');
  v_tec_nc boolean := coalesce(nullif(p->>'tecnico_nao_cadastrado','')::boolean, false);
  v_avulso text := nullif(btrim(p->>'cliente_avulso'), '');
  v_prazo_indef boolean := coalesce(nullif(p->>'prazo_indefinido','')::boolean, false); v_dup bigint;
begin
  if v_tipo is null or v_tipo not in ('envio_dispositivo','separacao_retirada','separacao') then
    raise exception 'Tipo de solicitação inválido: use envio_dispositivo, separacao_retirada ou separacao';
  end if;
  if v_un is null and v_avulso is null then raise exception 'Informe o cliente'; end if;
  if v_un is not null then
    if not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;
    v_avulso := null;
  end if;
  if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
    raise exception 'Informe o estoque de onde sai';
  end if;
  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;
  if v_chamado is not null and v_chamado !~* '^https?://' then
    raise exception 'O link do chamado deve começar com http:// ou https://';
  end if;
  if v_n = 0 then raise exception 'Informe ao menos um item'; end if;

  -- Prazo não definido: o prazo fica nulo (e vale). Sem ele, o prazo é obrigatório e não pode ser no passado.
  if not v_prazo_indef then
    begin
      v_prazo := nullif(p->>'prazo','')::date;
    exception when others then raise exception 'Prazo inválido';
    end;
    if v_prazo is null then raise exception 'Informe o prazo (ou marque Prazo não definido)'; end if;
    -- Na edição, o prazo que já estava gravado continua valendo (mesmo que já tenha passado).
    if v_prazo < fn_hoje() and (p_id is null or v_prazo is distinct from (select prazo from solicitacao where id = p_id)) then
      raise exception 'O prazo não pode ser no passado';
    end if;
  end if;

  -- Um chamado não pode estar em duas solicitações que não estejam canceladas.
  if v_chamado is not null then
    select s2.id into v_dup from solicitacao s2
     where s2.chamado_chave = fn_chamado_chave(v_chamado) and s2.status <> 'cancelada' and s2.id is distinct from p_id
     order by s2.id limit 1;
    if v_dup is not null then
      raise exception 'Já existe a solicitação #% com o chamado %.', v_dup, fn_chamado_chave(v_chamado) using errcode = '23505';
    end if;
  end if;

  if v_tipo = 'envio_dispositivo' then
    if not v_indef then
      select string_agg(r, ', ') into v_v from (values
        ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
        ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
       where nullif(btrim(p->>c.k), '') is null;
      if v_v is not null then
        raise exception 'Preencha os dados de envio (%) ou marque "Endereço ainda não definido"', v_v;
      end if;
    end if;
    v_tec := null; v_tec_nome := null; v_tec_nc := false;
  elsif v_tipo = 'separacao' then
    -- Separação: o destino (envio ou retirada) é definido depois, em definir_destino.
    v_indef := null; v_tec := null; v_tec_nome := null; v_tec_nc := false;
  else
    v_indef := null;
    if v_tec is not null then
      if not exists (select 1 from tecnico where id = v_tec and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = v_tec and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_tec_nome := null; v_tec_nc := false;
    elsif v_tec_nome is null and not v_tec_nc then
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    else
      v_tec_nc := true;
    end if;
  end if;

  if p_id is null then
    insert into solicitacao (tipo, tecnico_id, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                             endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                             envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                             cliente_avulso, tecnico_nao_cadastrado, destinatario_documento, origem_separacao, prazo_indefinido)
    select v_tipo, auth.uid(), v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
           case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
           case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
           case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
           case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
           v_tec, v_tec_nome, v_avulso, v_tec_nc, case when e then nullif(btrim(p->>'destinatario_documento'), '') end,
           v_tipo = 'separacao', v_prazo_indef
      from (select v_tipo = 'envio_dispositivo' as e) x
    returning id into v_id;
  else
    -- Edição: os mesmos campos do criar; os itens são apagados e gravados de novo.
    update solicitacao set (tipo, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                             endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                             envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                             cliente_avulso, tecnico_nao_cadastrado, destinatario_documento, origem_separacao, prazo_indefinido) = (
    select v_tipo, v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
           case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
           case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
           case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
           case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
           v_tec, v_tec_nome, v_avulso, v_tec_nc, case when e then nullif(btrim(p->>'destinatario_documento'), '') end,
           v_tipo = 'separacao', v_prazo_indef
      from (select v_tipo = 'envio_dispositivo' as e) x)
       where id = p_id;
    v_id := p_id;
    -- As linhas entregues (encerrada parcial / em produção) ficam; editar_solicitacao confere.
    delete from solicitacao_item where solicitacao_id = p_id and not atendido;
  end if;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);

  select string_agg(distinct pr.nome, ', ') into v_v
    from solicitacao_item i join produto pr on pr.id = i.produto_id
   where i.solicitacao_id = v_id and pr.usa_chip and i.condicao is null;
  if v_v is not null then raise exception 'Escolha o chip de: %', v_v; end if;

  select sum(quantidade) into v_total from solicitacao_item where solicitacao_id = v_id;
  v_sla := calcular_sla(v_total);
  -- O SLA só é recalculado antes do aceite (em produção o SLA combinado continua).
  update solicitacao set sla_dias = (v_sla->>'sla_dias')::int, sla_data = (v_sla->>'sla_data')::date
   where id = v_id and status::text = 'aberta';
  return v_id;
end $$;

create or replace function public.fn_pode_editar_solicitacao(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
    and ((s.status::text = 'aberta' and s.aceito_em is null
          and (fn_perfil()::text in ('admin','agendamento') or s.tecnico_id = auth.uid()))
         or (s.status::text = 'em_producao' and fn_perfil()::text = 'admin')), false)
$$;

drop function if exists public.editar_solicitacao(bigint, jsonb);
-- p: o mesmo jsonb do criar_solicitacao. Depois do aceite (em produção, só o admin) p_motivo é obrigatório (>= 5 caracteres).
-- Em produção: os itens entregues ficam como estão (o pedido não pode ter menos que o entregue); as linhas iguais
-- (produto, condição, quantidade e reserva) mantêm a marcação do checklist e a troca; as novas ou alteradas entram desmarcadas.
create or replace function public.editar_solicitacao(p_solicitacao bigint, p jsonb, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_antes jsonb; v_prod boolean; v_motivo text := nullif(btrim(p_motivo), ''); v_old jsonb;
        a record; n solicitacao_item; v_lid bigint; v_k integer; o jsonb; v_idx integer;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo not in ('envio_dispositivo','separacao_retirada','separacao') then
    raise exception 'Este tipo de solicitação não pode ser editado';
  end if;
  v_prod := s.status::text = 'em_producao';
  if not v_prod and (s.status::text <> 'aberta' or s.aceito_em is not null) then
    raise exception 'Só dá para editar a solicitação antes de ser aceita (ou em produção, pelo administrador)';
  end if;
  if not fn_pode_editar_solicitacao(s) then
    if v_prod then raise exception 'Em produção, só o administrador edita a solicitação' using errcode = '42501'; end if;
    raise exception 'Só quem criou, o agendamento, o ServiceDesk ou o administrador editam a solicitação' using errcode = '42501';
  end if;
  if v_prod then
    if char_length(coalesce(v_motivo, '')) < 5 then raise exception 'Informe o motivo da alteração (pelo menos 5 caracteres)'; end if;
    if char_length(v_motivo) > 500 then raise exception 'O motivo tem no máximo 500 caracteres'; end if;
    if nullif(p->>'tipo', '') is distinct from s.tipo or nullif(p->>'origem_id', '')::int is distinct from s.origem_id then
      raise exception 'Em produção não dá para mudar o tipo nem o estoque de origem';
    end if;
    select coalesce(jsonb_agg(to_jsonb(i) order by i.id), '[]'::jsonb) into v_old
      from solicitacao_item i where i.solicitacao_id = p_solicitacao and not i.atendido;
  end if;
  v_antes := fn_resumo_solicitacao(p_solicitacao);
  perform fn_gravar_solicitacao(p, p_solicitacao);

  if v_prod then
    -- O entregue continua: as linhas novas ficam só com o que falta entregar; o pedido não pode ter menos que o entregue.
    for a in select i.produto_id, i.condicao, i.reservar_para_unidade_id, sum(i.quantidade)::int as q, min(p2.nome) as nome
               from solicitacao_item i join produto p2 on p2.id = i.produto_id
              where i.solicitacao_id = p_solicitacao and i.atendido
              group by 1, 2, 3 loop
      select id, quantidade into v_lid, v_k from solicitacao_item
       where solicitacao_id = p_solicitacao and not atendido and produto_id = a.produto_id and condicao is not distinct from a.condicao
         and reservar_para_unidade_id is not distinct from a.reservar_para_unidade_id;
      if v_lid is null or v_k < a.q then
        raise exception '% já foi entregue (% un.): não dá para remover nem reduzir abaixo disso', a.nome, a.q;
      end if;
      if v_k = a.q then delete from solicitacao_item where id = v_lid;
      else update solicitacao_item set quantidade = quantidade - a.q where id = v_lid; end if;
    end loop;
    -- Linhas iguais às de antes mantêm a marcação e a troca.
    for n in select * from solicitacao_item where solicitacao_id = p_solicitacao and not atendido order by id loop
      v_idx := null;
      select k - 1, e into v_idx, o from jsonb_array_elements(v_old) with ordinality as x(e, k)
       where (e->>'produto_id')::int = n.produto_id and (e->>'condicao') is not distinct from n.condicao::text
         and (e->>'quantidade')::int = n.quantidade
         and nullif(e->>'reservar_para_unidade_id', '')::int is not distinct from n.reservar_para_unidade_id
       order by k limit 1;
      if v_idx is not null then
        update solicitacao_item set separado = (o->>'separado')::boolean, separado_por = nullif(o->>'separado_por', '')::uuid,
               separado_em = nullif(o->>'separado_em', '')::timestamptz,
               produto_solicitado_id = nullif(o->>'produto_solicitado_id', '')::int, trocado_por = nullif(o->>'trocado_por', '')::uuid,
               trocado_em = nullif(o->>'trocado_em', '')::timestamptz, troca_motivo = o->>'troca_motivo',
               kit_troca_item_id = nullif(o->>'kit_troca_item_id', '')::bigint
         where id = n.id;
        v_old := v_old - v_idx;
      end if;
    end loop;
    -- A edição vale como o novo pedido: o "removido na troca" de antes sai.
    delete from solicitacao_item_removido where solicitacao_id = p_solicitacao;
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'SOLICITACAO_EDITADA', v_antes,
          fn_resumo_solicitacao(p_solicitacao) || jsonb_build_object('motivo', v_motivo, 'em_producao', v_prod));
end $$;

-- ---------------------------------------------------------------- Trajeto e ações
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    join (select s0.id as sid, s0.movimentacao_id as mid from solicitacao s0 where s0.movimentacao_id is not null
          union
          select e.solicitacao_id, e.movimentacao_id from solicitacao_entrega e where e.movimentacao_id is not null) x on x.mid = m.id
    join solicitacao s on s.id = x.sid
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  -- Movimento sem solicitação.
  select null::bigint, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
   where not exists (select 1 from solicitacao s where s.movimentacao_id = m.id)
     and not exists (select 1 from solicitacao_entrega e where e.movimentacao_id = m.id)
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null and not s.parcial and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada'
              when 'SEPARACAO_PARCIAL' then 'separacao_parcial' when 'RETOMAR_RESTANTE' then 'restante_retomado'
              when 'DESTINO_DEFINIDO' then 'destino_definido' when 'OBS_ESTOQUE' then 'obs_estoque'
              when 'SOLICITACAO_EDITADA' then 'editada' when 'TROCA_EQUIVALENTE' then 'item_trocado' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'DESTINO_DEFINIDO' then 5 when 'OBS_ESTOQUE' then 5 when 'SOLICITACAO_EDITADA' then 2 when 'TROCA_EQUIVALENTE' then 5 when 'NF_SOLICITADA' then 5 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'TROCA_EQUIVALENTE'
              then 'Item trocado: ' || coalesce(e.depois->>'quantidade', '?') || '× ' || coalesce(e.antes->>'nome', '?') || ' → '
                   || coalesce(e.depois->>'nome', '?')
                   || case when coalesce((e.depois->>'original')::boolean, false) then ' (voltou ao pedido)' else '' end
                   || coalesce(' (kit: ' || nullif(concat_ws(', ',
                        (select string_agg('−' || (k->>'quantidade') || ' ' || (k->>'nome'), ', ') from jsonb_array_elements(e.depois->'kit_sai') k),
                        (select string_agg('+' || (k->>'quantidade') || ' ' || (k->>'nome'), ', ') from jsonb_array_elements(e.depois->'kit_entra') k)), '')
                        || ')', '')
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'SOLICITACAO_EDITADA'
              then case when coalesce((e.depois->>'em_producao')::boolean, false) then 'Editada em produção, por ' else 'Editada, por ' end
                   || coalesce(fn_nome_usuario(e.usuario_id), '?') || coalesce(' — ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'OBS_ESTOQUE'
              then case when nullif(e.depois->>'obs_estoque', '') is null then 'Obs. do estoque removida, por '
                        else 'Obs. do estoque, por ' end || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(': ' || nullif(e.depois->>'obs_estoque', ''), '')
              when e.acao = 'DESTINO_DEFINIDO'
              then 'Destino definido: ' || case e.depois->>'destino' when 'retirada' then 'Retirada' else 'Envio' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'RETOMAR_RESTANTE'
              then 'Restante retomado, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção' when 'separado' then 'Separados'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, e.movimentacao_id, 'entrega_parcial', e.em, 6, e.por, fn_nome_usuario(e.por),
         'Entrega parcial: ' || e.itens || ' de ' || e.total || ' itens'
           || coalesce(' · NF nº ' || e.nf_numero, '') || ', por ' || coalesce(fn_nome_usuario(e.por), '?'),
         null, null, null, null, e.codigo_rastreio, null, e.nf_arquivo
    from solicitacao_entrega e join solicitacao s on s.id = e.solicitacao_id where e.parcial
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
with lv as materialized (select * from fn_livre_pedidos())
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and f.itens_faltando <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and (select fn_perfil())::text in ('admin','operador')
          and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and (select fn_perfil())::text in ('admin','operador') and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid())) and s.tipo not in ('envio_dispositivo','separacao_retirada','separacao')) as pode_atender,
       coalesce(s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial')
          and ((select fn_perfil())::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))), false) as pode_cancelar,
       f.itens_faltando <> '[]'::jsonb as em_compra,
       f.itens_faltando as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada') and (select fn_perfil())::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       coalesce(s.tipo = 'envio_dispositivo' and s.status::text in ('aberta','em_producao','aguardando_nf')
          and ((select fn_perfil_efetivo())::text in ('admin','lider_estoque')
               or ((select fn_perfil())::text = 'operador' and s.responsavel_id = (select auth.uid()))), false) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))
               or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
                   and coalesce((select fn_perfil_efetivo())::text in ('agendamento','servicedesk'), false)))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos,
       (s.status::text = 'separado'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque','agendamento','servicedesk'), false)) as pode_definir_destino,
       s.origem_separacao,
       f.itens_sem_estoque as itens_sem_estoque,
       s.obs_estoque, fn_nome_usuario(s.obs_estoque_por) as obs_estoque_por_nome, s.obs_estoque_em,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial') and coalesce((select fn_perfil())::text in ('admin','operador'), false)) as pode_editar_obs_estoque,
       coalesce(s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
          and ((s.status::text = 'aberta' and s.aceito_em is null
                and ((select fn_perfil())::text in ('admin','agendamento') or s.tecnico_id = (select auth.uid())))
               or (s.status::text = 'em_producao' and (select fn_perfil())::text = 'admin')), false) as pode_editar,
       s.prazo, s.prazo_indefinido, s.chamado_chave,
       coalesce(s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
          and ((select fn_perfil())::text = 'admin'
               or ((select fn_perfil())::text = 'operador'
                   and ((s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))
                        or (select fn_perfil_efetivo())::text = 'lider_estoque'
                        or fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])))), false) as pode_trocar_equivalente,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.produto_solicitado_id is not null)::int as itens_trocados,
       (s.status::text <> 'aberta') as editar_exige_motivo,
       (select coalesce(sum(r.quantidade), 0) from solicitacao_item_removido r where r.solicitacao_id = s.id)::int as itens_removidos_troca
  from solicitacao s
  -- Em compra e sem estoque: o saldo livre (lv) é calculado uma vez por consulta, e não uma vez por solicitação e item;
  -- o resultado é o mesmo de fn_itens_faltando / fn_itens_sem_estoque.
  cross join lateral (select case when s.status::text = 'aberta' and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_faltando,
                             case when s.status::text in ('aberta','em_producao') and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null and not i.atendido
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_sem_estoque
                      offset 0) f;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_kit_produto(integer, jsonb), public.fn_kit_escolhas_linhas(bigint, integer),
  public.fn_livre_local(integer, integer, text), public.equivalentes_item(bigint),
  public.trocar_item_equivalente(bigint, integer, integer, text, jsonb, boolean),
  public.editar_solicitacao(bigint, jsonb, text), public.fn_pode_editar_solicitacao(solicitacao) from public, anon;
revoke execute on function public.fn_gravar_solicitacao(jsonb, bigint) from public, anon, authenticated;
grant execute on function public.fn_kit_produto(integer, jsonb), public.fn_kit_escolhas_linhas(bigint, integer),
  public.fn_livre_local(integer, integer, text), public.equivalentes_item(bigint),
  public.trocar_item_equivalente(bigint, integer, integer, text, jsonb, boolean),
  public.editar_solicitacao(bigint, jsonb, text), public.fn_pode_editar_solicitacao(solicitacao) to authenticated;


-- ================================================================ atualizar_chicote_fmc130_150
-- Chicote FMC130 e FMC150 são a mesma peça: um só, "Chicote FMC130 / FMC150"; o FMC130 fica inativo, fora dos kits.
update produto set nome = 'Chicote FMC130 / FMC150'
 where nome = 'Chicote FMC150' and not exists (select 1 from produto where nome = 'Chicote FMC130 / FMC150');
insert into item_associado (produto_id, associado_id, quantidade, opcional, grupo)
select ia.produto_id, n.id, ia.quantidade, ia.opcional, ia.grupo
  from item_associado ia join produto v on v.id = ia.associado_id and v.nome = 'Chicote FMC130'
  join produto n on n.nome = 'Chicote FMC130 / FMC150' where ia.produto_id <> n.id
on conflict (produto_id, associado_id) do update set quantidade = item_associado.quantidade + excluded.quantidade;
delete from item_associado ia using produto v where v.id = ia.associado_id and v.nome = 'Chicote FMC130';
delete from item_associado ia using produto v where v.id = ia.produto_id and v.nome = 'Chicote FMC130';
update produto set ativo = false, grupo_equivalencia_id = null where nome = 'Chicote FMC130';

-- ================================================================ atualizar_ajustes20
-- Ajustes 20: nova etapa "Em transporte" no Envio (envio_dispositivo).
-- Rode uma vez depois de atualizar_ajustes19.sql. Idempotente.
--  - Fluxo do Envio: ... -> aguardando_nf -> concluir_envio -> em_transporte -> concluir_transporte -> atendida
--    (ou encerrada_parcial, se o envio foi parcial). Retirada e Separação não mudam.
--  - concluir_envio continua igual (NF, arquivo, rastreio) e DEBITA o estoque na hora; a solicitação fica em_transporte
--    com status_apos_transporte = o status final que ela teria.
--  - concluir_transporte(p_solicitacao, p_observacao): só admin e líder de estoque; não mexe em estoque.
--  - Em transporte: não volta etapa, não cancela, não edita, não troca item (como atendida). O responsável continua o
--    líder (mesma regra do Aguardando NF); a obs. do estoque ainda pode ser escrita. O chamado continua em uso.
--  - O valor novo do enum entra antes do begin: o Postgres só deixa usar um valor novo depois do commit.
alter type status_solicitacao add value if not exists 'em_transporte' before 'atendida';


-- ---------------------------------------------------------------- Colunas
alter table public.solicitacao add column if not exists status_apos_transporte status_solicitacao;
alter table public.solicitacao add column if not exists transporte_parcial boolean not null default false;
alter table public.solicitacao add column if not exists enviado_transporte_em timestamptz;
alter table public.solicitacao add column if not exists enviado_transporte_por uuid;
alter table public.solicitacao add column if not exists transporte_rastreio text;
alter table public.solicitacao add column if not exists transporte_concluido_em timestamptz;
alter table public.solicitacao add column if not exists transporte_concluido_por uuid;
alter table public.solicitacao add column if not exists transporte_observacao text;

-- ---------------------------------------------------------------- Funções alteradas
CREATE OR REPLACE FUNCTION public.concluir_envio(p_solicitacao bigint, p_nf_numero text, p_nf_arquivo text, p_rastreio text, p_endereco jsonb DEFAULT NULL::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s solicitacao; v_mov bigint; v_final text;
  v_nf text := nullif(btrim(p_nf_numero), '');
  v_arq text := nullif(btrim(p_nf_arquivo), '');
  v_ras text := nullif(btrim(p_rastreio), '');
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque') then
    raise exception 'Só o líder de estoque ou o administrador conclui o envio' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'envio_dispositivo' then raise exception 'Só envio de dispositivo é concluído com NF'; end if;
  if s.status::text <> 'aguardando_nf' then raise exception 'A solicitação não está aguardando NF'; end if;
  if v_nf is null then raise exception 'Informe o número da NF'; end if;
  if v_ras is null then raise exception 'Informe o código de rastreio'; end if;
  if v_arq is null or v_arq not like 'solicitacao/' || s.id || '/%'
     or not exists (select 1 from storage.objects o where o.bucket_id = 'notas-fiscais' and o.name = v_arq) then
    raise exception 'Anexe a NF (PDF ou imagem) antes de concluir';
  end if;

  perform set_config('estoque.concluir_envio', 'on', true);
  v_mov := atender_solicitacao(p_solicitacao, coalesce(p_endereco, '{}'::jsonb) || jsonb_build_object('codigo_rastreio', v_ras));
  perform set_config('estoque.concluir_envio', '', true);

  -- O estoque já foi debitado (o item saiu); a solicitação fica Em transporte até o líder/admin concluir o transporte.
  select status::text into v_final from solicitacao where id = p_solicitacao;
  update solicitacao set nf_numero = v_nf, nf_arquivo = v_arq, nf_anexada_por = auth.uid(), nf_anexada_em = now(),
                         status = 'em_transporte', status_apos_transporte = v_final::status_solicitacao,
                         transporte_parcial = (v_final = 'encerrada_parcial'),
                         enviado_transporte_em = now(), enviado_transporte_por = auth.uid(), transporte_rastreio = v_ras,
                         transporte_concluido_em = null, transporte_concluido_por = null, transporte_observacao = null,
                         finalizado_por = null, finalizado_em = null
   where id = p_solicitacao;
  update movimentacao set numero_nf = v_nf, nf_arquivo = v_arq where id = v_mov;
  update solicitacao_entrega set nf_numero = v_nf, nf_arquivo = v_arq, codigo_rastreio = v_ras where movimentacao_id = v_mov;
  return v_mov;
end $function$
;

CREATE OR REPLACE FUNCTION public.voltar_etapa(p_solicitacao bigint, p_motivo text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s solicitacao; v_para text; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text = 'em_transporte' then
    raise exception 'Em transporte: o estoque já foi debitado, não volta etapa. Conclua o transporte.';
  end if;
  if s.status::text = 'encerrada_parcial' then raise exception 'Encerrada parcialmente: use Retomar restante'; end if;
  if s.status::text in ('atendida','cancelada') then raise exception 'Solicitação encerrada não volta etapa'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())
          or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
              and coalesce(fn_perfil_efetivo()::text in ('agendamento','servicedesk'), false))) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável volta a etapa' using errcode = '42501';
  end if;

  if s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada') then
    -- Nasceu como Separação: desfaz o destino e volta para Separados (a separação e o responsável continuam).
    v_para := 'separado';
    v_resp := s.responsavel_id;
    update solicitacao set status = 'separado', tipo = 'separacao',
                           nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                           nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null
     where id = p_solicitacao;
  elsif s.status::text in ('separado','aguardando_nf','aguardando_retirada') then
    -- Volta para a separação: o responsável volta a ser quem separou; o checklist continua marcado.
    -- A NF já anexada continua no Storage, mas sai da solicitação.
    v_para := 'em_producao';
    v_resp := coalesce(s.separado_por, s.responsavel_id);
    update solicitacao set status = 'em_producao', responsavel_id = v_resp, separado_por = null, separado_em = null,
                           nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                           nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null, parcial = false,
                           primeira_separacao_em = case when exists (select 1 from solicitacao_item where solicitacao_id = p_solicitacao and atendido)
                                                        then primeira_separacao_em end
     where id = p_solicitacao;
  elsif s.status::text = 'em_producao' then
    -- Desfaz o aceite: sem responsável e com o checklist desmarcado.
    v_para := 'aberta';
    v_resp := null;
    update solicitacao set status = 'aberta', responsavel_id = null, aceito_por = null, aceito_em = null,
                           prazo_producao = null, aceita_em_compra = false
     where id = p_solicitacao;
    update solicitacao_item set separado = false, separado_por = null, separado_em = null where solicitacao_id = p_solicitacao and not atendido;
  else
    raise exception 'A solicitação já está na primeira etapa';
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'VOLTAR_ETAPA',
          jsonb_build_object('status', s.status::text, 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', v_para, 'responsavel_id', v_resp, 'motivo', nullif(btrim(p_motivo), '')));
end $function$
;

CREATE OR REPLACE FUNCTION public.definir_responsavel(p_solicitacao bigint, p_usuario uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text not in ('admin','operador','lider_estoque') then
    raise exception 'O responsável precisa ser administrador, operador ou líder de estoque ativo';
  end if;
  if s.status::text in ('aguardando_nf','em_transporte') and u.perfil::text <> 'lider_estoque' then
    raise exception 'Em Aguardando NF e Em transporte o responsável é o líder de estoque.';
  end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $function$
;

CREATE OR REPLACE FUNCTION public.salvar_obs_estoque(p_solicitacao bigint, p_texto text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s solicitacao; v text := nullif(btrim(p_texto), '');
begin
  if coalesce(fn_perfil()::text, '') not in ('admin','operador') then
    raise exception 'Só operador, líder de estoque ou administrador escrevem a observação do estoque' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte','encerrada_parcial') then
    raise exception 'A observação do estoque só pode ser editada a partir de Em produção, antes de encerrar';
  end if;
  if char_length(v) > 1000 then raise exception 'A observação do estoque tem no máximo 1000 caracteres'; end if;
  if s.obs_estoque is not distinct from v then return; end if;
  update solicitacao set obs_estoque = v,
                         obs_estoque_por = case when v is null then null else auth.uid() end,
                         obs_estoque_em = case when v is null then null else now() end
   where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'OBS_ESTOQUE',
          jsonb_build_object('obs_estoque', s.obs_estoque), jsonb_build_object('obs_estoque', v));
end $function$
;

CREATE OR REPLACE FUNCTION public.retomar_restante(p_solicitacao bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s solicitacao; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'encerrada_parcial' then raise exception 'A solicitação não está encerrada parcialmente'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável retoma o restante' using errcode = '42501';
  end if;
  -- As entregas anteriores (movimentações, NFs e rastreios) ficam em solicitacao_entrega e na auditoria.
  v_resp := coalesce(s.separado_por, auth.uid());
  update solicitacao set status = 'em_producao', responsavel_id = v_resp,
                         tipo = case when origem_separacao then 'separacao' else tipo end, parcial = false, movimentacao_id = null,
                         separado_por = null, separado_em = null,
                         nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                         nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null,
                         status_apos_transporte = null, transporte_parcial = false, enviado_transporte_em = null,
                         enviado_transporte_por = null, transporte_rastreio = null, transporte_concluido_em = null,
                         transporte_concluido_por = null, transporte_observacao = null
   where id = p_solicitacao;
  update solicitacao_item set separado = false, separado_por = null, separado_em = null
   where solicitacao_id = p_solicitacao and not atendido;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RETOMAR_RESTANTE',
          jsonb_build_object('status', 'encerrada_parcial', 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', 'em_producao', 'responsavel_id', v_resp));
end $function$
;

CREATE OR REPLACE FUNCTION public.fn_eventos_solicitacao(p_sol bigint)
 RETURNS TABLE(quando timestamp with time zone, usuario_id uuid, acao text, antes jsonb, depois jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA','NF_SOLICITADA','SEPARACAO_PARCIAL','RETOMAR_RESTANTE','DESTINO_DEFINIDO','OBS_ESTOQUE','SOLICITACAO_EDITADA','TROCA_EQUIVALENTE','TRANSPORTE_CONCLUIDO')
$function$
;

-- ---------------------------------------------------------------- Concluir transporte
create or replace function public.concluir_transporte(p_solicitacao bigint, p_observacao text default null)
returns text language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_final text; v_obs text := nullif(btrim(p_observacao), '');
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque') then
    raise exception 'Só o líder de estoque ou o administrador conclui o transporte' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'em_transporte' then raise exception 'A solicitação não está em transporte'; end if;
  if char_length(v_obs) > 1000 then raise exception 'A observação tem no máximo 1000 caracteres'; end if;
  v_final := coalesce(s.status_apos_transporte::text,
                      case when exists (select 1 from solicitacao_item where solicitacao_id = s.id and not atendido)
                           then 'encerrada_parcial' else 'atendida' end);
  update solicitacao set status = v_final::status_solicitacao, transporte_concluido_em = now(),
                         transporte_concluido_por = auth.uid(), transporte_observacao = v_obs
   where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'TRANSPORTE_CONCLUIDO',
          jsonb_build_object('status', 'em_transporte'),
          jsonb_build_object('status', v_final, 'observacao', v_obs, 'rastreio', s.transporte_rastreio));
  return v_final;
end $$;

-- ---------------------------------------------------------------- Trajeto e ações
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    join (select s0.id as sid, s0.movimentacao_id as mid from solicitacao s0 where s0.movimentacao_id is not null
          union
          select e.solicitacao_id, e.movimentacao_id from solicitacao_entrega e where e.movimentacao_id is not null) x on x.mid = m.id
    join solicitacao s on s.id = x.sid
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  -- Movimento sem solicitação.
  select null::bigint, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
   where not exists (select 1 from solicitacao s where s.movimentacao_id = m.id)
     and not exists (select 1 from solicitacao_entrega e where e.movimentacao_id = m.id)
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null and not s.parcial and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?')
           || case when s.enviado_transporte_em is not null
                   then ' · Em transporte' || coalesce(' (rastreio ' || s.transporte_rastreio || ')', '') else '' end,
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
     and not (s.status::text = 'em_transporte' and coalesce(s.transporte_parcial, false))
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada'
              when 'SEPARACAO_PARCIAL' then 'separacao_parcial' when 'RETOMAR_RESTANTE' then 'restante_retomado'
              when 'DESTINO_DEFINIDO' then 'destino_definido' when 'OBS_ESTOQUE' then 'obs_estoque'
              when 'SOLICITACAO_EDITADA' then 'editada' when 'TROCA_EQUIVALENTE' then 'item_trocado'
              when 'TRANSPORTE_CONCLUIDO' then 'transporte_concluido' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'DESTINO_DEFINIDO' then 5 when 'OBS_ESTOQUE' then 5 when 'SOLICITACAO_EDITADA' then 2 when 'TROCA_EQUIVALENTE' then 5 when 'NF_SOLICITADA' then 5 when 'TRANSPORTE_CONCLUIDO' then 7 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'TRANSPORTE_CONCLUIDO'
              then 'Transporte concluído por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' — ' || nullif(e.depois->>'observacao', ''), '')
              when e.acao = 'TROCA_EQUIVALENTE'
              then 'Item trocado: ' || coalesce(e.depois->>'quantidade', '?') || '× ' || coalesce(e.antes->>'nome', '?') || ' → '
                   || coalesce(e.depois->>'nome', '?')
                   || case when coalesce((e.depois->>'original')::boolean, false) then ' (voltou ao pedido)' else '' end
                   || coalesce(' (kit: ' || nullif(concat_ws(', ',
                        (select string_agg('−' || (k->>'quantidade') || ' ' || (k->>'nome'), ', ') from jsonb_array_elements(e.depois->'kit_sai') k),
                        (select string_agg('+' || (k->>'quantidade') || ' ' || (k->>'nome'), ', ') from jsonb_array_elements(e.depois->'kit_entra') k)), '')
                        || ')', '')
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'SOLICITACAO_EDITADA'
              then case when coalesce((e.depois->>'em_producao')::boolean, false) then 'Editada em produção, por ' else 'Editada, por ' end
                   || coalesce(fn_nome_usuario(e.usuario_id), '?') || coalesce(' — ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'OBS_ESTOQUE'
              then case when nullif(e.depois->>'obs_estoque', '') is null then 'Obs. do estoque removida, por '
                        else 'Obs. do estoque, por ' end || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(': ' || nullif(e.depois->>'obs_estoque', ''), '')
              when e.acao = 'DESTINO_DEFINIDO'
              then 'Destino definido: ' || case e.depois->>'destino' when 'retirada' then 'Retirada' else 'Envio' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'RETOMAR_RESTANTE'
              then 'Restante retomado, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção' when 'separado' then 'Separados'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, e.movimentacao_id, 'entrega_parcial', e.em, 6, e.por, fn_nome_usuario(e.por),
         'Entrega parcial: ' || e.itens || ' de ' || e.total || ' itens'
           || coalesce(' · NF nº ' || e.nf_numero, '') || ', por ' || coalesce(fn_nome_usuario(e.por), '?'),
         null, null, null, null, e.codigo_rastreio, null, e.nf_arquivo
    from solicitacao_entrega e join solicitacao s on s.id = e.solicitacao_id where e.parcial
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
with lv as materialized (select * from fn_livre_pedidos())
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and f.itens_faltando <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and (select fn_perfil())::text in ('admin','operador')
          and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and (select fn_perfil())::text in ('admin','operador') and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid())) and s.tipo not in ('envio_dispositivo','separacao_retirada','separacao')) as pode_atender,
       coalesce(s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial')
          and ((select fn_perfil())::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))), false) as pode_cancelar,
       f.itens_faltando <> '[]'::jsonb as em_compra,
       f.itens_faltando as itens_faltando,
       s.responsavel_id,
       fn_nome_usuario(s.responsavel_id) as responsavel_nome,
       s.finalizado_por,
       fn_nome_usuario(s.finalizado_por) as finalizado_por_nome,
       s.finalizado_em,
       s.cancelado_por,
       fn_nome_usuario(s.cancelado_por) as cancelado_por_nome,
       s.cancelado_em,
       s.movimentacao_id,
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte') and (select fn_perfil())::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       coalesce(s.tipo = 'envio_dispositivo' and s.status::text in ('aberta','em_producao','aguardando_nf')
          and ((select fn_perfil_efetivo())::text in ('admin','lider_estoque')
               or ((select fn_perfil())::text = 'operador' and s.responsavel_id = (select auth.uid()))), false) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))
               or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
                   and coalesce((select fn_perfil_efetivo())::text in ('agendamento','servicedesk'), false)))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos,
       (s.status::text = 'separado'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque','agendamento','servicedesk'), false)) as pode_definir_destino,
       s.origem_separacao,
       f.itens_sem_estoque as itens_sem_estoque,
       s.obs_estoque, fn_nome_usuario(s.obs_estoque_por) as obs_estoque_por_nome, s.obs_estoque_em,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte','encerrada_parcial') and coalesce((select fn_perfil())::text in ('admin','operador'), false)) as pode_editar_obs_estoque,
       coalesce(s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
          and ((s.status::text = 'aberta' and s.aceito_em is null
                and ((select fn_perfil())::text in ('admin','agendamento') or s.tecnico_id = (select auth.uid())))
               or (s.status::text = 'em_producao' and (select fn_perfil())::text = 'admin')), false) as pode_editar,
       s.prazo, s.prazo_indefinido, s.chamado_chave,
       coalesce(s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
          and ((select fn_perfil())::text = 'admin'
               or ((select fn_perfil())::text = 'operador'
                   and ((s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))
                        or (select fn_perfil_efetivo())::text = 'lider_estoque'
                        or fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])))), false) as pode_trocar_equivalente,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.produto_solicitado_id is not null)::int as itens_trocados,
       (s.status::text <> 'aberta') as editar_exige_motivo,
       (select coalesce(sum(r.quantidade), 0) from solicitacao_item_removido r where r.solicitacao_id = s.id)::int as itens_removidos_troca,
       (s.status::text = 'em_transporte'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_concluir_transporte,
       s.status_apos_transporte::text as status_apos_transporte,
       coalesce(s.transporte_parcial, false) as transporte_parcial,
       s.enviado_transporte_em, s.enviado_transporte_por, fn_nome_usuario(s.enviado_transporte_por) as enviado_transporte_por_nome,
       s.transporte_rastreio,
       s.transporte_concluido_em, s.transporte_concluido_por, fn_nome_usuario(s.transporte_concluido_por) as transporte_concluido_por_nome,
       s.transporte_observacao
  from solicitacao s
  -- Em compra e sem estoque: o saldo livre (lv) é calculado uma vez por consulta, e não uma vez por solicitação e item;
  -- o resultado é o mesmo de fn_itens_faltando / fn_itens_sem_estoque.
  cross join lateral (select case when s.status::text = 'aberta' and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_faltando,
                             case when s.status::text in ('aberta','em_producao') and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null and not i.atendido
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_sem_estoque
                      offset 0) f;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.concluir_transporte(bigint, text) from public, anon;
grant execute on function public.concluir_transporte(bigint, text) to authenticated;

-- ================================================================ Ajustes 21
CREATE OR REPLACE FUNCTION public.concluir_envio(p_solicitacao bigint, p_nf_numero text, p_nf_arquivo text, p_rastreio text, p_endereco jsonb DEFAULT NULL::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s solicitacao; v_mov bigint; v_final text;
  v_nf text := nullif(btrim(p_nf_numero), '');
  v_arq text := nullif(btrim(p_nf_arquivo), '');
  v_ras text := nullif(btrim(p_rastreio), '');
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque') then
    raise exception 'Só o líder de estoque ou o administrador conclui o envio' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'envio_dispositivo' then raise exception 'Só envio de dispositivo é concluído com NF'; end if;
  if s.status::text <> 'aguardando_nf' then raise exception 'A solicitação não está aguardando NF'; end if;
  -- Por enquanto a NF (número e arquivo) é opcional; o rastreio continua obrigatório.
  if v_ras is null then raise exception 'Informe o código de rastreio'; end if;
  if v_arq is not null and (v_arq not like 'solicitacao/' || s.id || '/%'
     or not exists (select 1 from storage.objects o where o.bucket_id = 'notas-fiscais' and o.name = v_arq)) then
    raise exception 'Arquivo da NF não encontrado; anexe de novo';
  end if;

  perform set_config('estoque.concluir_envio', 'on', true);
  v_mov := atender_solicitacao(p_solicitacao, coalesce(p_endereco, '{}'::jsonb) || jsonb_build_object('codigo_rastreio', v_ras));
  perform set_config('estoque.concluir_envio', '', true);

  -- O estoque já foi debitado (o item saiu); a solicitação fica Em transporte até o líder/admin concluir o transporte.
  select status::text into v_final from solicitacao where id = p_solicitacao;
  update solicitacao set nf_numero = v_nf, nf_arquivo = v_arq, nf_anexada_por = case when v_nf is not null or v_arq is not null then auth.uid() end,
                         nf_anexada_em = case when v_nf is not null or v_arq is not null then now() end,
                         status = 'em_transporte', status_apos_transporte = v_final::status_solicitacao,
                         transporte_parcial = (v_final = 'encerrada_parcial'),
                         enviado_transporte_em = now(), enviado_transporte_por = auth.uid(), transporte_rastreio = v_ras,
                         transporte_concluido_em = null, transporte_concluido_por = null, transporte_observacao = null,
                         finalizado_por = null, finalizado_em = null
   where id = p_solicitacao;
  update movimentacao set numero_nf = v_nf, nf_arquivo = v_arq where id = v_mov;
  update solicitacao_entrega set nf_numero = v_nf, nf_arquivo = v_arq, codigo_rastreio = v_ras where movimentacao_id = v_mov;
  return v_mov;
end $function$
;
