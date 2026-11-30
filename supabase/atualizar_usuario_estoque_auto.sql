-- Estoque automático do usuário: enquanto existir só 1 estoque fixo ativo (local tipo 'estoque', ativo),
-- todo usuário ativo com perfil operador ou agendamento (os que usam usuario_local) recebe esse estoque.
-- Rode uma vez depois de atualizar_ajustes6.sql. Idempotente.
--  - Trigger em usuario (insert e update de perfil/ativo). Com 2+ estoques ativos não faz nada (escolha do admin).
--  - Backfill: usuários existentes (operador/agendamento ativos) sem nenhum estoque ganham o estoque único.
begin;

create or replace function public.fn_usuario_estoque_auto() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_local integer;
begin
  if not new.ativo or new.perfil::text not in ('operador', 'agendamento') then return new; end if;
  if (select count(*) from local where tipo = 'estoque' and ativo) <> 1 then return new; end if;
  select id into v_local from local where tipo = 'estoque' and ativo;
  insert into usuario_local (usuario_id, local_id) values (new.id, v_local) on conflict do nothing;
  return new;
end $$;
revoke execute on function public.fn_usuario_estoque_auto() from public, anon, authenticated;

drop trigger if exists usuario_estoque_auto on usuario;
create trigger usuario_estoque_auto after insert or update of perfil, ativo on usuario
  for each row execute function fn_usuario_estoque_auto();

-- Backfill: só quando há 1 estoque ativo; só para quem não tem estoque nenhum.
do $$
declare v_local integer; n integer;
begin
  if (select count(*) from local where tipo = 'estoque' and ativo) <> 1 then
    raise notice 'Estoque automático: há % estoques ativos, backfill não feito',
      (select count(*) from local where tipo = 'estoque' and ativo);
    return;
  end if;
  select id into v_local from local where tipo = 'estoque' and ativo;
  insert into usuario_local (usuario_id, local_id)
  select u.id, v_local from usuario u
   where u.ativo and u.perfil::text in ('operador', 'agendamento')
     and not exists (select 1 from usuario_local ul join local l on l.id = ul.local_id
                      where ul.usuario_id = u.id and l.tipo = 'estoque' and l.ativo)
  on conflict do nothing;
  get diagnostics n = row_count;
  raise notice 'Estoque automático: % usuário(s) receberam o estoque único', n;
end $$;

commit;
