-- Ajustes 9: o líder de estoque assume na etapa final; voltar etapa; retirada com "Aguardando retirada".
-- Rode uma vez depois de atualizar_checklist_separacao.sql. Idempotente.
--  - O valor novo do status (aguardando_retirada) entra antes do begin: o Postgres só usa valor novo de enum depois do commit.
--  - concluir_separacao vale para envio e retirada: envio -> aguardando_nf, retirada -> aguardando_retirada, e o
--    responsável passa a ser o líder de estoque ativo (o primeiro por nome; sem líder, fica quem era).
--  - confirmar_retirada (líder ou admin): corrige o técnico, se preciso, e só então debita o estoque.
--  - voltar_etapa (líder, admin ou responsável): aguardando_* -> em_producao; em_producao -> aberta.
--  - Trajeto: troca para o líder, "Voltou para ..." e "Retirada confirmada por X (técnico Y)".
alter type status_solicitacao add value if not exists 'aguardando_retirada' before 'atendida';

begin;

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

commit;
