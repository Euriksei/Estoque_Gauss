-- ajustes15: correção do Realtime (ajustes13).
-- solicitacao_item não tem chave primária; numa publicação que replica UPDATE/DELETE
-- o Postgres exige uma replica identity, senão bloqueia "cannot update table ... replica identity".
begin;
alter table public.solicitacao_item replica identity full;
commit;
