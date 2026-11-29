-- Histórico: aceito_em/aceito_por na solicitação, view operacao_linha_tempo (trajeto da operação) e índices por data.
-- Rode uma vez depois de atualizar_ajustes4.sql. Idempotente.
begin;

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

commit;
