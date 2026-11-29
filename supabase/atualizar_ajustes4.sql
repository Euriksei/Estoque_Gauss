-- Ajustes 4: finalizado por / cancelado por na solicitação; fim do fluxo de transferência no app.
-- Rode uma vez depois de atualizar_responsavel.sql. Idempotente.
--  - solicitacao ganha finalizado_por/finalizado_em (ao atender) e cancelado_por/cancelado_em (ao cancelar),
--    gravados por trigger em qualquer caminho que mude o status.
--  - criar_pedido_transferencia e registrar_transferencia deixam de ser liberadas para usuário logado.
--    As funções ficam (o histórico continua legível); transferências em trânsito e pedidos abertos NÃO são
--    apagados: o arquivo só mostra a contagem (NOTICE). Elas ainda podem ser confirmadas/atendidas/canceladas.
begin;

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

commit;
