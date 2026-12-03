-- Ajustes 17: prazo não definido, um chamado por solicitação e desempenho (índices, RLS e views).
-- Rode uma vez depois de atualizar_ajustes16.sql. Idempotente.
--  - solicitacao.prazo_indefinido: criar/editar (p.prazo_indefinido) e definir_destino (p_prazo_indefinido) aceitam prazo nulo.
--  - solicitacao.chamado_chave (gerada da chamado_url: "HW-9760") e índice único parcial (fora as canceladas).
--    Se já houver chamados repetidos, o arquivo NÃO falha: lista os pares num NOTICE e deixa o índice para depois.
--  - chamado_em_uso(p_chave, p_ignorar): a tela confere o chamado ao digitar.
--  - Desempenho: índices nas FKs e filtros; policies com (select fn_perfil()) / (select auth.uid()), avaliados uma vez
--    por consulta e não por linha; saldo, solicitacao_acoes e operacao_linha_tempo sem chamadas de função por linha.
begin;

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

commit;
