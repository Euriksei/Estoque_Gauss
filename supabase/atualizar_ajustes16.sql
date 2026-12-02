-- Ajustes 16: editar a solicitação enquanto não foi aceita (aberta, inclusive em compra).
-- Rode uma vez depois de atualizar_ajustes15.sql. Idempotente.
--  - fn_gravar_solicitacao (interna): as validações e a gravação do criar; com p_id, atualiza e regrava os itens.
--  - editar_solicitacao(p_solicitacao, p): o mesmo jsonb do criar_solicitacao. Quem pode: o criador, o admin e
--    quem cria solicitação hoje (agendamento e ServiceDesk).
--  - Em compra (o trigger dos itens) e SLA recalculados como no criar; auditoria SOLICITACAO_EDITADA; trajeto 'Editada, por X'.
begin;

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

commit;
