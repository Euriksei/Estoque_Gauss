-- Ajustes 6: técnico não cadastrado (nome opcional) e cliente avulso (só o nome, sem cadastro).
-- Rode uma vez depois de atualizar_ajustes5.sql. Idempotente.
--  - movimentacao: cliente_avulso, tecnico_nao_cadastrado, tecnico_nome. solicitacao: cliente_avulso, tecnico_nao_cadastrado.
--  - Saída/devolução com "Retirada pelo técnico" aceita tecnico_nao_cadastrado=true sem tecnico_id (nome opcional).
--    O envio para estoque técnico continua exigindo um técnico cadastrado.
--  - Saída/devolução e solicitação aceitam unidade_id nulo com cliente_avulso; dedicado nunca é de cliente avulso.
begin;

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

commit;
