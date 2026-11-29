-- Solicitações v2: só 2 tipos novos na criação (envio_dispositivo e separacao_retirada), prazo, SLA,
-- dados de envio, técnico da retirada, chip obrigatório em item com chip; marca do kit de tablet.
-- Rode uma vez depois de atualizar_planilha_oficial.sql. Idempotente.
-- Os tipos antigos (enviar_cliente, enviar_dedicado, retirar_dedicado) ficam no banco por causa do histórico:
-- não são mais criados, mas as abertas continuam sendo aceitas, atendidas e canceladas como antes.
begin;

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

commit;
