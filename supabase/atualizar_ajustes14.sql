-- Ajustes 14: observação do estoque na separação (texto livre de quem separa: operador, líder ou admin).
-- Rode uma vez depois de atualizar_ajustes13.sql. Idempotente.
begin;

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

commit;
