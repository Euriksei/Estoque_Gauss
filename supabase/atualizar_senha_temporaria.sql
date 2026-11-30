-- Senha temporária definida pelo administrador + troca obrigatória no próximo acesso.
-- Rode uma vez depois de atualizar_ajustes7.sql. Idempotente.
--  - usuario.deve_trocar_senha; minha_visualizacao expõe a coluna (no fim).
--  - definir_senha_temporaria(p_usuario, p_senha): só admin, não em si mesmo, mínimo 6 caracteres.
--    Grava a senha (bcrypt) em auth.users e marca deve_trocar_senha. A auditoria não guarda a senha.
--  - senha_trocada(): o usuário logado limpa o próprio flag depois de criar a senha nova.
begin;

alter table usuario add column if not exists deve_trocar_senha boolean not null default false;

create or replace function public.definir_senha_temporaria(p_usuario uuid, p_senha text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if fn_perfil() is null or fn_perfil()::text <> 'admin' then
    raise exception 'Só o administrador define senha temporária' using errcode = '42501';
  end if;
  if p_usuario is null or not exists (select 1 from usuario where id = p_usuario) then
    raise exception 'Usuário não encontrado';
  end if;
  if p_usuario = auth.uid() then
    raise exception 'Use Mudar senha para trocar a sua própria senha';
  end if;
  if length(coalesce(p_senha, '')) < 6 then
    raise exception 'A senha precisa ter pelo menos 6 caracteres';
  end if;
  update auth.users set encrypted_password = extensions.crypt(p_senha, extensions.gen_salt('bf')), updated_at = now()
   where id = p_usuario;
  update usuario set deve_trocar_senha = true where id = p_usuario;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'usuario', p_usuario::text, 'SENHA_TEMPORARIA', null,
          jsonb_build_object('por', auth.uid(), 'para', p_usuario));
end $$;

create or replace function public.senha_trocada() returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Faça login' using errcode = '42501'; end if;
  update usuario set deve_trocar_senha = false where id = auth.uid();
end $$;

revoke execute on function public.definir_senha_temporaria(uuid, text), public.senha_trocada() from public, anon;
grant execute on function public.definir_senha_temporaria(uuid, text), public.senha_trocada() to authenticated;

-- minha_visualizacao: + deve_trocar_senha (no fim).
create or replace view minha_visualizacao with (security_invoker = true) as
select u.id as usuario_id,
       u.perfil::text as perfil_real,
       fn_perfil()::text as perfil,
       (u.perfil = 'admin' and u.ativo and v.usuario_id is not null) as simulando,
       case when u.perfil = 'admin' and u.ativo then v.local_id end as local_id,
       case when u.perfil = 'admin' and u.ativo then l.nome end as local_nome,
       case when u.perfil = 'admin' and u.ativo then v.tecnico_id end as tecnico_id,
       case when u.perfil = 'admin' and u.ativo then t.nome end as tecnico_nome,
       array(select x.id from local x where fn_pode_operar_local(x.id) order by x.id) as locais_operaveis,
       u.deve_trocar_senha
  from usuario u
  left join visualizacao v on v.usuario_id = u.id
  left join local l on l.id = v.local_id
  left join tecnico t on t.id = v.tecnico_id
 where u.id = auth.uid();
revoke all on minha_visualizacao from public, anon, authenticated;
grant select on minha_visualizacao to authenticated;

commit;
