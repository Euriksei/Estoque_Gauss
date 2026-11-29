-- Solicitação: responsável. Quem aceita vira o responsável; o administrador pode trocar (definir_responsavel).
-- Rode uma vez depois de atualizar_solicitacoes_compra.sql. Idempotente.
-- As já aceitas antes deste arquivo ficam sem responsável: o banco não guardava quem aceitou.
begin;

alter table solicitacao add column if not exists responsavel_id uuid references usuario(id);

-- Nome do usuário para a view (quem vê a solicitação nem sempre pode ler a tabela usuario).
create or replace function public.fn_nome_usuario(p_id uuid) returns text
language sql stable security definer set search_path = public as $$
  select nome from usuario where id = p_id
$$;

-- Aceitar: igual à de atualizar_solicitacoes_compra.sql, mais o responsável = quem aceitou.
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
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day', responsavel_id = auth.uid()
   where id = p_id;
end $$;

-- Troca o responsável (só administrador). Usuário ativo e que não seja técnico; solicitação aberta ou em produção.
-- Fica na auditoria (tabela solicitacao, ação RESPONSAVEL).
create or replace function public.definir_responsavel(p_solicitacao bigint, p_usuario uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text <> 'admin' then
    raise exception 'Só o administrador troca o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text = 'tecnico' then raise exception 'Técnico não pode ser responsável pela solicitação'; end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $$;

-- View da tela: + responsavel_id e responsavel_nome (no fim).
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
       fn_nome_usuario(s.responsavel_id) as responsavel_nome
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_nome_usuario(uuid), public.definir_responsavel(bigint, uuid) from public, anon;
grant execute on function public.fn_nome_usuario(uuid), public.definir_responsavel(bigint, uuid),
  public.aceitar_solicitacao(bigint) to authenticated;

commit;
