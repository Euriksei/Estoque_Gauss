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

begin;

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

commit;
