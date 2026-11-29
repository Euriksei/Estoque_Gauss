-- Solicitações: item sem estoque vai para o fluxo de compra.
-- Rode uma vez depois de atualizar_solicitacoes_v2.sql. Idempotente.
--  - criar_solicitacao não recusa por falta de saldo; a solicitação nasce marcada (em_compra_na_criacao).
--  - Envio de dispositivo e separação para retirada ficam "em compra" enquanto faltar saldo LIVRE na origem
--    (calculado na hora: view solicitacao_acoes.em_compra / itens_faltando, situacao = 'em_compra').
--  - aceitar_solicitacao recusa enquanto faltar; quando o saldo chega (compra, entrada, ajuste...) volta a aceitar.
--  - atender_solicitacao continua validando o saldo como antes.
begin;

alter table solicitacao add column if not exists em_compra_na_criacao boolean not null default false;

-- Itens que faltam no estoque livre da origem: [{produto_id, nome, condicao, pedido, livre, falta}].
-- Só para envio_dispositivo e separacao_retirada ainda abertos; nos outros casos, [].
-- Linha sem chip definido (condicao nula) conta contra o livre de todas as condições do item.
create or replace function public.fn_itens_faltando(s solicitacao) returns jsonb
language sql stable security definer set search_path = public as $$
  with ped as (
    select produto_id, condicao::text as condicao, sum(quantidade) as q
      from solicitacao_item where solicitacao_id = s.id and reservado_unidade_id is null
     group by 1, 2
  ), liv as (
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
   where s.tipo in ('envio_dispositivo','separacao_retirada') and s.status::text = 'aberta'
     and s.origem_id is not null and l.livre < l.q
$$;

-- Marca na criação (as linhas entram depois da solicitação, dentro de criar_solicitacao).
create or replace function public.fn_marcar_em_compra() returns trigger
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = new.solicitacao_id;
  if s.tipo in ('envio_dispositivo','separacao_retirada') and s.status::text = 'aberta' then
    update solicitacao set em_compra_na_criacao = (fn_itens_faltando(s) <> '[]'::jsonb) where id = s.id;
  end if;
  return null;
end $$;
drop trigger if exists solicitacao_item_em_compra on solicitacao_item;
create trigger solicitacao_item_em_compra after insert on solicitacao_item
  for each row execute function fn_marcar_em_compra();

-- Aceitar (enviar para preparação): recusa enquanto faltar saldo.
create or replace function public.aceitar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer;
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador aceitam solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'aberta' then raise exception 'Só dá para aceitar solicitação aberta'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  if fn_itens_faltando(s) <> '[]'::jsonb then
    raise exception 'Item sem estoque: aguardando compra';
  end if;
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day' where id = p_id;
end $$;

-- View da tela: + em_compra e itens_faltando (colunas novas no fim); situacao 'em_compra' enquanto faltar.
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
       fn_itens_faltando(s) as itens_faltando
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_marcar_em_compra() from public, anon, authenticated;
revoke execute on function public.fn_itens_faltando(solicitacao) from public, anon;
grant execute on function public.fn_itens_faltando(solicitacao), public.aceitar_solicitacao(bigint) to authenticated;

commit;
