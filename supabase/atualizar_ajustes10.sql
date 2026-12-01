-- Ajustes 10: marcação "NF solicitada" em Aguardando NF; em Aguardando NF o responsável é sempre um líder de estoque.
-- Rode uma vez depois de atualizar_ajustes9.sql. Idempotente.
--  - solicitacao.nf_solicitada/_por/_em e a RPC marcar_nf_solicitada (líder, admin ou responsável; só em aguardando_nf).
--  - voltar_etapa que sai de aguardando_nf limpa a marcação.
--  - definir_responsavel em aguardando_nf só aceita líder de estoque.
--  - Trajeto: "NF solicitada, por X" / "NF solicitada desmarcada, por X".
--  - concluir_envio já recusa sem o arquivo no bucket notas-fiscais (sem mudança).
begin;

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

commit;
