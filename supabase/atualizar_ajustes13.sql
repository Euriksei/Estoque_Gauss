-- Ajustes 13: atualização automática das listas (Supabase Realtime).
-- Rode uma vez depois de atualizar_ajustes12.sql. Idempotente.
--  - Põe solicitacao, solicitacao_item e movimentacao na publicação supabase_realtime (só as que ainda não estão,
--    e só se a publicação existir; num Postgres sem Supabase, como o local de testes, não faz nada).
--  - O Realtime (postgres_changes) respeita as policies de SELECT do usuário logado: sol_ler, sol_item_ler e
--    mov_ler continuam valendo; cada um só recebe evento do que já pode ler.
begin;

do $$
declare t text;
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    raise notice 'Publicação supabase_realtime não existe: nada a fazer';
    return;
  end if;
  foreach t in array array['solicitacao', 'solicitacao_item', 'movimentacao'] loop
    if not exists (select 1 from pg_publication_tables
                    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

commit;
