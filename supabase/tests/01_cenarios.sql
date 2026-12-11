\set QUIET on
\pset format unaligned
\pset tuples_only on
-- Funções só de teste (criadas aqui, fora do banco do app):
--  t_transferir: chama a interna criar_transferencia como o usuário logado, para testar as regras dela
--                (o app não chama mais: transferência é pedido).
--  t_criar_solicitacao_antiga: cópia da criar_solicitacao antiga, para criar pedidos 'legado' como os que já existem.
create function public.t_transferir(p jsonb) returns bigint language sql security definer set search_path = public as $t$ select criar_transferencia(p) $t$;
-- t_criar_pedido_transferencia / t_registrar_transferencia: as RPCs de transferência saíram do app (ajustes 4);
--   estas chamam as originais como o usuário logado, para seguir testando as regras delas.
create function public.t_criar_pedido_transferencia(p jsonb) returns bigint language sql security definer set search_path = public as $t$ select criar_pedido_transferencia(p) $t$;
create function public.t_registrar_transferencia(p jsonb) returns bigint language sql security definer set search_path = public as $t$ select registrar_transferencia(p) $t$;
create or replace function public.t_criar_solicitacao_antiga(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint; it jsonb; v_perfil text := fn_perfil()::text; v_dest integer; v_orig integer;
        v_un integer := nullif(p->>'unidade_id','')::int; v_n integer;
begin
  if v_perfil is null or v_perfil not in ('admin','operador','tecnico','agendamento') then
    raise exception 'Sem permissão' using errcode = '42501';
  end if;
  if p->'itens' is null or jsonb_array_length(p->'itens') = 0 then raise exception 'Informe ao menos um item'; end if;

  if v_perfil = 'tecnico' then
    select l.id, l.base_id into v_dest, v_orig
      from local l join tecnico t on t.id = l.tecnico_id where t.usuario_id = auth.uid();
    if v_dest is null then raise exception 'Seu login não está ligado a um estoque de técnico. Fale com um administrador'; end if;
    if v_orig is null then raise exception 'Seu estoque não tem um estoque base definido. Fale com um administrador'; end if;
    v_un := null;
  elsif v_perfil = 'agendamento' then
    select count(*), min(ul.local_id) into v_n, v_orig
      from usuario_local ul join local l on l.id = ul.local_id where ul.usuario_id = auth.uid() and l.tipo = 'estoque';
    if v_n <> 1 then raise exception 'Seu acesso ainda não tem um estoque definido. Fale com um administrador'; end if;
    v_dest := nullif(p->>'destino_id','')::int;
    if v_dest is null or not exists (select 1 from local where id = v_dest and tipo = 'tecnico') then
      raise exception 'O agendamento solicita do seu estoque para um técnico';
    end if;
    if v_un is null then raise exception 'Informe o cliente'; end if;
    if exists (select 1 from jsonb_array_elements(p->'itens') x where nullif(x->>'reservar_para_unidade_id','') is not null) then
      raise exception 'O agendamento só pode tirar de estoque livre ou dedicado, não criar dedicado';
    end if;
  else
    v_dest := nullif(p->>'destino_id','')::int;
    v_orig := nullif(p->>'origem_id','')::int;
    if v_dest is null or v_orig is null then raise exception 'Informe de onde sai e para onde vai'; end if;
    if v_dest = v_orig then raise exception 'Origem e destino devem ser diferentes'; end if;
    if not exists (select 1 from local where id = v_dest and tipo = 'tecnico') then v_un := null; end if;  -- cliente só em "estoque → técnico"
  end if;
  if exists (select 1 from jsonb_array_elements(p->'itens') x
              where nullif(x->>'reservar_para_unidade_id','') is not null and nullif(x->>'reservado_unidade_id','') is not null) then
    raise exception 'Um item não pode sair de um dedicado e ser dedicado ao mesmo tempo';
  end if;

  insert into solicitacao (tecnico_id, origem_id, destino_id, unidade_id, chamado_url, observacao)
  values (auth.uid(), v_orig, v_dest, v_un, nullif(p->>'chamado_url',''), nullif(p->>'observacao','')) returning id into v_id;
  for it in select * from jsonb_array_elements(p->'itens') loop
    insert into solicitacao_item (solicitacao_id, produto_id, quantidade, reservar_para_unidade_id, reservado_unidade_id)
    values (v_id, (it->>'produto_id')::int, (it->>'quantidade')::int,
            nullif(it->>'reservar_para_unidade_id','')::int, nullif(it->>'reservado_unidade_id','')::int);
  end loop;
  return v_id;
end $$;
-- t_criar_solicitacao_v1: a criar_solicitacao de antes da v2 (enviar_cliente, enviar_dedicado, retirar_dedicado), para criar
--   pedidos dos tipos antigos que ainda existem no banco.
create or replace function public.t_criar_solicitacao_v1(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer; v_dest integer; v_id bigint;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
begin
  if fn_perfil() is null or fn_perfil()::text not in ('agendamento','admin') then
    raise exception 'Só o agendamento e o administrador criam solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  if v_tipo is null or v_tipo not in ('enviar_cliente','enviar_dedicado','retirar_dedicado') then
    raise exception 'Tipo de solicitação inválido: use enviar_cliente, enviar_dedicado ou retirar_dedicado';
  end if;
  if v_un is null or not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;

  if v_tipo in ('enviar_cliente','enviar_dedicado') then
    v_orig := nullif(p->>'origem_id','')::int;
    if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
      raise exception 'Informe o estoque de onde sai';
    end if;
  else
    v_dest := nullif(p->>'destino_id','')::int;
    if v_dest is null or not exists (select 1 from local where id = v_dest and tipo = 'estoque') then
      raise exception 'Informe o estoque para onde vai';
    end if;
  end if;
  if v_tipo = 'enviar_dedicado' then
    if v_n > 0 then raise exception 'Enviar dedicado leva o dedicado inteiro: não informe itens'; end if;
    if fn_itens_dedicado(v_orig, v_un) = '[]'::jsonb then
      raise exception 'Não há estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = v_orig);
    end if;
  elsif v_n = 0 then
    raise exception 'Informe ao menos um item';
  end if;
  -- Enviar e retirar dedicado exigem o link do chamado (Jira); nos outros tipos ele é opcional.
  if v_tipo in ('enviar_dedicado','retirar_dedicado') then
    if v_chamado is null then
      raise exception 'Informe o link do chamado: é obrigatório para enviar e retirar dedicado';
    end if;
    if v_chamado !~* '^https?://' then
      raise exception 'O link do chamado deve começar com http:// ou https://';
    end if;
  end if;

  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, destino_id, unidade_id, chamado_url, observacao, finalidade)
  values (v_tipo, auth.uid(), v_orig, v_dest, v_un, v_chamado, nullif(p->>'observacao',''), v_fin)
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);
  return v_id;
end $$;
grant execute on function public.t_transferir(jsonb), public.t_criar_solicitacao_antiga(jsonb) to authenticated;
-- Ajustes 8: o envio encerra em 2 passos. Helper dos cenários antigos: conclui a separação como quem chama
-- (responsável) e conclui o envio como o admin, com uma NF de teste no storage.
create or replace function public.t_encerrar_envio(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_quem text := current_setting('request.jwt.claim.sub', true); v_mov bigint; v_arq text := 'solicitacao/' || p_id || '/nf.pdf';
begin
  update solicitacao_item set separado = true, separado_por = auth.uid(), separado_em = now() where solicitacao_id = p_id;  -- checklist (a RPC é testada no cenário 37)
  perform concluir_separacao(p_id);
  insert into storage.objects (bucket_id, name) values ('notas-fiscais', v_arq) on conflict do nothing;
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', true);
  v_mov := concluir_envio(p_id, 'NF-T', v_arq, p->>'codigo_rastreio', p);
  perform concluir_transporte(p_id);  -- Ajustes 20: o envio passa por Em transporte
  perform set_config('request.jwt.claim.sub', v_quem, true);
  return v_mov;
end $$;
grant execute on function public.t_encerrar_envio(bigint, jsonb) to authenticated;
-- Checklist de separação: marca todos os itens (como quem chama) e registra a retirada.
create or replace function public.t_atender_retirada(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
-- Ajustes 9: retirada em 2 passos. Marca o checklist, conclui a separação (como quem chama) e confirma
-- a retirada como o admin.
declare v_quem text := current_setting('request.jwt.claim.sub', true); v_mov bigint;
begin
  update solicitacao_item set separado = true, separado_por = auth.uid(), separado_em = now() where solicitacao_id = p_id;  -- checklist (a RPC é testada no cenário 37)
  perform concluir_separacao(p_id);
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', true);
  v_mov := confirmar_retirada(p_id);
  perform set_config('request.jwt.claim.sub', v_quem, true);
  return v_mov;
end $$;
grant execute on function public.t_atender_retirada(bigint, jsonb) to authenticated;
-- usuários
insert into auth.users (id,email,raw_user_meta_data) values
 ('00000000-0000-0000-0000-00000000000a','admin@x','{"nome":"Admin"}'),
 ('00000000-0000-0000-0000-0000000000b1','nl@x','{"nome":"Op NL"}'),
 ('00000000-0000-0000-0000-0000000000b2','sbc@x','{"nome":"Op SBC"}'),
 ('00000000-0000-0000-0000-0000000000c1','tec@x','{"nome":"Tec"}'),
 ('00000000-0000-0000-0000-0000000000d1','cons@x','{"nome":"Cons"}'),
 ('00000000-0000-0000-0000-0000000000e1','ag@x','{"nome":"Agenda"}');
update usuario set ativo=true, perfil='admin' where email='admin@x';
update usuario set ativo=true, perfil='operador' where email in ('nl@x','sbc@x');
update usuario set ativo=true, perfil='tecnico' where email='tec@x';
update usuario set ativo=true where email='cons@x';
update usuario set ativo=true, perfil='agendamento' where email='ag@x';
insert into usuario_local select u.id, l.id from usuario u, local l where (u.email='nl@x' and l.nome='Nova Lima') or (u.email='sbc@x' and l.nome like 'São%') on conflict do nothing;
delete from usuario_local where usuario_id in (select id from usuario where email in ('sbc@x','ag@x')) and local_id = (select id from local where nome='Nova Lima');  -- desfaz o estoque automático (cenários antigos)
insert into tecnico (nome,vinculo,usuario_id) select 'Tec CLT','clt',id from usuario where email='tec@x';
insert into tecnico (nome,vinculo) values ('Ze PJ','pj');
insert into local (nome,tipo,tecnico_id,base_id) select 'Carro Tec','tecnico',t.id,(select id from local where nome='Nova Lima') from tecnico t where t.nome='Tec CLT';
insert into local (nome,tipo,tecnico_id,base_id) select 'Estoque Ze PJ','tecnico',t.id,(select id from local where nome='Nova Lima') from tecnico t where t.nome='Ze PJ';
insert into cliente(nome) values ('Gerdau'),('CSN'); insert into unidade_cliente(cliente_id,nome) select id,'Ouro Branco' from cliente where nome='Gerdau'; insert into unidade_cliente(cliente_id,nome) select id,'Mineração' from cliente where nome='CSN';
create temp table ids as select
 (select id from local where nome='Nova Lima') nl, (select id from local where nome like 'São%') sbc, (select id from local where nome='Carro Tec') car,
 (select id from produto where nome='Módulo FMC 650') fmc, (select id from produto where nome='Chicote Galileo 7x / 10HUB') chi,
 (select id from unidade_cliente where nome='Ouro Branco') u1, (select id from unidade_cliente where nome='Mineração') u2;
grant select on ids to authenticated;
insert into usuario_local (usuario_id, local_id) select '00000000-0000-0000-0000-0000000000e1', sbc from ids;  -- estoque do agendamento
set role authenticated;
\echo '--- 1. Op NL: compra 100 FMC650 no Nova Lima'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'numero_nf','NF1','itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',100)))) is not null from ids;
\echo '--- 2. saída de 150 deve falhar'
\set ON_ERROR_STOP off
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',150)))) from ids;
\echo '--- 3. Op NL transfere 10 p/ SBC (em trânsito) e saldos'
\set ON_ERROR_STOP on
select t_transferir(jsonb_build_object('origem_id',nl,'destino_id',sbc,'modo_envio','correios','codigo_rastreio','AB123','prazo_chegada','2026-10-20','itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',10)))) as transf from ids \gset
select 'NL=' || coalesce((select sum(quantidade) from saldo where local_id=nl and produto_id=fmc),0) || ' SBC=' || coalesce((select sum(quantidade) from saldo where local_id=sbc and produto_id=fmc),0) || ' (op NL nao ve SBC) em_transito=' || (select count(*) from transferencias_em_transito) from ids;
\set ON_ERROR_STOP off
\echo '--- Op NL tenta confirmar recebimento do próprio envio (deve falhar)'
select confirmar_recebimento(:transf);
\set ON_ERROR_STOP on
\echo '--- Op SBC confirma'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select confirmar_recebimento(:transf);
select 'SBC=' || coalesce((select sum(quantidade) from saldo where local_id=sbc and produto_id=fmc),0) from ids;
\echo '--- 4. Técnico pede material, Op NL atende, técnico confirma'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select t_criar_solicitacao_antiga(jsonb_build_object('observacao','preciso','itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',8)))) as sol from ids \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select atender_solicitacao(:sol, jsonb_build_object('origem_id',nl,'modo_envio','tecnico','itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',8)))) as t2 from ids \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select 'tecnico ve saldo carro antes=' || coalesce((select sum(quantidade) from saldo where local_id=car),0) || ' saldo NL visível p/ técnico=' || (select count(*) from saldo where local_id=nl) from ids;
select confirmar_recebimento(:t2);
select 'carro=' || (select sum(quantidade) from saldo where local_id=car and produto_id=fmc) || ' linhas_saldo_visiveis=' || (select count(*) from saldo) from ids;
\echo '--- 5. Dedicado: Op NL manda 5 reservados p/ Ouro Branco ao técnico; técnico entrega'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select t_transferir(jsonb_build_object('origem_id',nl,'destino_id',car,'modo_envio','tecnico','itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',5,'reservar_para_unidade_id',u1)))) as t3 from ids \gset
select 'NL livre=' || (select sum(quantidade) from saldo where local_id=nl and reservado_unidade_id is null) || ' posição dedicado: ' || (select string_agg(situacao||':'||quantidade, ',') from dedicados_posicao) from ids;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select confirmar_recebimento(:t3);
select 'carro livre=' || (select sum(quantidade) from saldo where local_id=car and reservado_unidade_id is null) || ' reservado=' || (select sum(quantidade) from saldo where local_id=car and reservado_unidade_id is not null) from ids;
\set ON_ERROR_STOP off
\echo '--- técnico tenta usar reservado para OUTRA unidade (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','local_id',car,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',5,'reservado_unidade_id',u1)))) from ids;
\echo '--- técnico tenta consumo interno (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',car,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
\echo '--- técnico tenta dar baixa em estoque do Nova Lima (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
\echo '--- técnico livre: reservado sendo usado como livre (saída de 9 > 8 livres) deve falhar'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','local_id',car,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',9)))) from ids;
\set ON_ERROR_STOP on
\echo '--- técnico entrega os 5 reservados ao Ouro Branco (sem chamado)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','local_id',car,'unidade_id',u1,'finalidade','mobilizacao','itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',5,'reservado_unidade_id',u1)))) is not null from ids;
select 'dedicado: ' || (select string_agg(situacao||':'||quantidade, ',') from dedicados_posicao) || ' hist=' || (select count(*) from dedicados_historico);
\echo '--- saída com modo de envio: operador NL sem modo (deve falhar), modo técnico sem técnico (deve falhar), modo técnico PJ sem login (ok)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\set ON_ERROR_STOP off
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','local_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','tecnico','local_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
\set ON_ERROR_STOP on
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','tecnico','tecnico_id',(select id from tecnico where nome='Ze PJ'),'chamado_url','','local_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',2)))) is not null from ids;
select 'saídas com técnico: ' || (select string_agg(coalesce(t.nome,'-')||'/'||m.modo_envio, ', ' order by m.id) from movimentacao m left join tecnico t on t.id=m.tecnico_id where m.tipo='SAIDA_CLIENTE');
\echo '--- 6. Dedicado nasce por devolução de cliente e ajuste (Op NL), não por compra; sai sempre inteiro; envio ao estoque do Ze PJ (sem login) confirmado por operador'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\set ON_ERROR_STOP off
\echo '--- devolução de cliente sem modo de envio (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','DEVOLUCAO_CLIENTE','local_id',nl,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
\echo '--- devolução com modo técnico sem o técnico que entregou (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','DEVOLUCAO_CLIENTE','modo_envio','tecnico','local_id',nl,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
\echo '--- devolução criando dedicado (Dedicado para) (deve falhar: dedicado não nasce mais por devolução)'
select registrar_movimentacao(jsonb_build_object('tipo','DEVOLUCAO_CLIENTE','modo_envio','correios','local_id',nl,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',10,'reservar_para_unidade_id',u2)))) from ids;
\set ON_ERROR_STOP on
\echo '--- devolução com modo técnico e técnico Ze PJ (ok); dedicado da Mineração nasce por ajuste'
select registrar_movimentacao(jsonb_build_object('tipo','DEVOLUCAO_CLIENTE','modo_envio','tecnico','tecnico_id',(select id from tecnico where nome='Ze PJ'),'local_id',nl,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) is not null from ids;
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',nl,'observacao','contagem','itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',10,'reservar_para_unidade_id',u2)))) is not null from ids;
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',nl,'observacao','contagem','itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',2,'reservar_para_unidade_id',u2)))) is not null from ids;
select 'NL chicote livre=' || coalesce((select sum(quantidade) from saldo where local_id=nl and produto_id=chi and reservado_unidade_id is null),0) || ' dedicado Mineração=' || (select sum(quantidade) from saldo where local_id=nl and produto_id=chi and reservado_unidade_id=u2) from ids;
\set ON_ERROR_STOP off
\echo '--- compra criando dedicado (Dedicado para) (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'numero_nf','NF2','itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',10,'reservar_para_unidade_id',u2)))) from ids;
\echo '--- compra entrando como dedicado de uma unidade (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'numero_nf','NF2','itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',10,'reservado_unidade_id',u2)))) from ids;
\echo '--- criar dedicado em consumo interno (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',1,'reservar_para_unidade_id',u2)))) from ids;
\echo '--- consumo do estoque livre não toca no dedicado (saldo livre é 0; deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',1)))) from ids;
\echo '--- transferir só 4 dos 12 dedicados à Mineração (deve falhar: dedicado vai inteiro)'
select t_transferir(jsonb_build_object('origem_id',nl,'destino_id',(select id from local where nome='Estoque Ze PJ'),'modo_envio','correios','itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',4,'reservado_unidade_id',u2)))) from ids;
\echo '--- dedicado Mineração para outra unidade (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','tecnico','tecnico_id',(select id from tecnico where nome='Ze PJ'),'local_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',12,'reservado_unidade_id',u2)))) from ids;
\echo '--- saída de só 3 dos 12 dedicados à Mineração (deve falhar: dedicado vai inteiro)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','tecnico','tecnico_id',(select id from tecnico where nome='Ze PJ'),'local_id',nl,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',3,'reservado_unidade_id',u2)))) from ids;
\set ON_ERROR_STOP on
\echo '--- transferir os 12 dedicados (inteiro) ao estoque do Ze PJ'
select t_transferir(jsonb_build_object('origem_id',nl,'destino_id',(select id from local where nome='Estoque Ze PJ'),'modo_envio','correios','itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',12,'reservado_unidade_id',u2)))) as t4 from ids \gset
\echo '--- Op SBC (sem relação com a transferência) tenta confirmar (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
\set ON_ERROR_STOP off
select confirmar_recebimento(:t4);
\set ON_ERROR_STOP on
\echo '--- Op NL (origem e base do técnico) confirma pelo Ze PJ'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select confirmar_recebimento(:t4);
select 'Ze dedicado=' || coalesce((select sum(quantidade) from saldo where local_id=(select id from local where nome='Estoque Ze PJ') and reservado_unidade_id=u2),0) || ' (Op NL não vê o estoque do Ze; confira como admin) NL dedicado=' || coalesce((select sum(quantidade) from saldo where local_id=nl and reservado_unidade_id=u2),0) from ids;
\echo '--- ajuste cria 3 dedicados à Mineração no NL; entrega dos 3 (inteiro) ao cliente certo, por técnico Ze PJ'
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',nl,'observacao','contagem','itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',3,'reservar_para_unidade_id',u2)))) is not null from ids;
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','tecnico','tecnico_id',(select id from tecnico where nome='Ze PJ'),'local_id',nl,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',3,'reservado_unidade_id',u2)))) is not null from ids;
select 'NL dedicado restante=' || coalesce((select sum(quantidade) from saldo where local_id=nl and reservado_unidade_id=u2),0) from ids;
\echo '--- 7. Solicitações: técnico pede só da base dele; agendamento pede transferência mas não atende nem movimenta'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select t_criar_solicitacao_antiga(jsonb_build_object('origem_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',2)))) as sol2 from ids \gset
select 'pedido do técnico: origem=' || (select l.nome from solicitacao s join local l on l.id=s.origem_id where s.id=:sol2) || ' (tentou SBC) destino=' || (select l.nome from solicitacao s join local l on l.id=s.destino_id where s.id=:sol2);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select t_criar_solicitacao_antiga(jsonb_build_object('destino_id',car,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',3)))) as sol3 from ids \gset
select 'agendamento vê solicitações=' || (select count(*) from solicitacao) || ' e saldo linhas>0=' || ((select count(*) from saldo) > 0);
\set ON_ERROR_STOP off
\echo '--- agendamento tenta atender, transferir e registrar (devem falhar)'
select atender_solicitacao(:sol3, '{"modo_envio":"correios"}'::jsonb);
select t_transferir(jsonb_build_object('origem_id',sbc,'destino_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
\echo '--- agendamento sem origem (deve falhar)'
select t_criar_solicitacao_antiga(jsonb_build_object('destino_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
\echo '--- Op SBC não opera Nova Lima: não atende o pedido do técnico (origem NL) (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select atender_solicitacao(:sol2, '{"modo_envio":"correios"}'::jsonb);
\set ON_ERROR_STOP on
\echo '--- Op NL atende o pedido do técnico (origem NL, destino carro)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select atender_solicitacao(:sol2, jsonb_build_object('modo_envio','tecnico','itens',jsonb_build_array(jsonb_build_object('produto_id',(select fmc from ids),'quantidade',2)))) is not null;
select 'transferência em trânsito para o carro: ' || (select count(*) from transferencias_em_transito t where t.local_destino_id=(select car from ids));
\echo '--- 8. Solicitação para estoque dedicado: técnico pede 2 dedicados à Mineração; Op NL atende; chegam como dedicados'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select t_criar_solicitacao_antiga(jsonb_build_object('itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',2,'reservar_para_unidade_id',u2), jsonb_build_object('produto_id',fmc,'quantidade',1)))) as sol4 from ids \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select atender_solicitacao(:sol4, '{"modo_envio":"tecnico"}'::jsonb) as t5 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select confirmar_recebimento(:t5);
select 'carro dedicado Mineração=' || (select sum(quantidade) from saldo where local_id=car and reservado_unidade_id=u2) from ids;
\echo '--- consulta não escreve; vê tudo'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \gset
\set ON_ERROR_STOP off
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'itens','[]'::jsonb)) from ids;
insert into produto(nome) values ('x');
\set ON_ERROR_STOP on
select 'consulta vê saldo linhas=' || (select count(*) from saldo);
\echo '--- operador não estorna; admin estorna'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\set ON_ERROR_STOP off
select estornar_movimentacao(1,'teste');
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\echo '--- admin estorna a compra de 100 (deve falhar: saldo já usado)'
\set ON_ERROR_STOP off
select estornar_movimentacao(1,'erro de digitação');
\set ON_ERROR_STOP on
select 'auditoria linhas=' || (select count(*) from auditoria);

\echo '--- 9. Aceitar solicitação: aberta -> em_producao (prazo 1 dia); técnico não aceita; só operador/admin cancelam depois'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select t_criar_solicitacao_antiga(jsonb_build_object('itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) as sol5 from ids \gset
\set ON_ERROR_STOP off
\echo '--- técnico tenta aceitar a própria solicitação (deve falhar)'
select aceitar_solicitacao(:sol5);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:sol5);
select 'status=' || status::text || ' prazo≈1 dia: ' || (prazo_producao - now() between interval '23 hours' and interval '25 hours') from solicitacao where id=:sol5;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
\set ON_ERROR_STOP off
\echo '--- técnico tenta cancelar solicitação já em produção (deve falhar)'
select cancelar_solicitacao(:sol5);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select atender_solicitacao(:sol5, '{"modo_envio":"tecnico"}'::jsonb) is not null;
select 'status final=' || status::text from solicitacao where id=:sol5;

\echo '--- 10. Chips: módulo com chip, instalar chip avulso, trocar de operadora, descartar chip ruim'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select (select id from local where nome='Nova Lima') as nl2, (select id from produto where nome='Módulo FMC 150') as fm, (select id from produto where nome='Chip Claro M2M') as chc, (select id from produto where nome='Chip Vivo M2M') as chv, (select id from produto where nome='Buzzer') as bz \gset
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',:nl2,'itens',jsonb_build_array(jsonb_build_object('produto_id',:fm,'quantidade',10,'condicao','novo'),jsonb_build_object('produto_id',:fm,'quantidade',4,'condicao','claro'),jsonb_build_object('produto_id',:chc,'quantidade',6),jsonb_build_object('produto_id',:chv,'quantidade',3)))) is not null;
select 'FMC150 sem chip=' || coalesce((select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:fm and condicao='novo' and reservado_unidade_id is null),0) || ' claro=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:fm and condicao='claro');
\echo '--- instalar Claro em 3 módulos sem chip (chip avulso Claro 6 -> 3)'
select trocar_chip(jsonb_build_object('local_id',:nl2,'produto_id',:fm,'quantidade',3,'de','novo','para','claro')) is not null;
select 'sem chip=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:fm and condicao='novo' and reservado_unidade_id is null) || ' claro=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:fm and condicao='claro') || ' chipClaro=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:chc);
\echo '--- trocar Claro por Vivo em 2 módulos: Claro volta ao avulso (+2), Vivo avulso -2'
select trocar_chip(jsonb_build_object('local_id',:nl2,'produto_id',:fm,'quantidade',2,'de','claro','para','vivo')) is not null;
select 'claro=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:fm and condicao='claro') || ' vivo=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:fm and condicao='vivo') || ' chipClaro=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:chc) || ' chipVivo=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:chv);
\echo '--- módulo não comunicou: tira o chip Vivo e descarta (módulo volta a sem chip, chip avulso não volta)'
select trocar_chip(jsonb_build_object('local_id',:nl2,'produto_id',:fm,'quantidade',1,'de','vivo','para','novo','chip_retirado','descartar','observacao','não comunicou no teste')) is not null;
select 'vivo=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:fm and condicao='vivo') || ' chipVivo=' || (select sum(quantidade) from saldo where local_id=:nl2 and produto_id=:chv);
\set ON_ERROR_STOP off
\echo '--- descartar sem motivo (deve falhar)'
select trocar_chip(jsonb_build_object('local_id',:nl2,'produto_id',:fm,'quantidade',1,'de','claro','para','novo','chip_retirado','descartar')) is not null;
\echo '--- instalar chip sem chip avulso suficiente (deve falhar): 5 Vivo, só restam 1'
select trocar_chip(jsonb_build_object('local_id',:nl2,'produto_id',:fm,'quantidade',5,'de','novo','para','vivo')) is not null;
\echo '--- trocar chip em item que não usa chip (deve falhar)'
select trocar_chip(jsonb_build_object('local_id',:nl2,'produto_id',:bz,'quantidade',1,'de','novo','para','claro')) is not null;
\echo '--- saída de módulo com chip que não existe em estoque (deve falhar): 9 Vivo'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',:nl2,'itens',jsonb_build_array(jsonb_build_object('produto_id',:fm,'quantidade',9,'condicao','vivo')))) is not null;
\echo '--- técnico não troca chip (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select trocar_chip(jsonb_build_object('local_id',:nl2,'produto_id',:fm,'quantidade',1,'de','novo','para','claro')) is not null;
\set ON_ERROR_STOP on

\echo '--- 11. Regras de solicitação: agendamento, cliente, dedicado e quem dá andamento'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select 'agendamento: origem=' || (select l.nome from solicitacao s join local l on l.id=s.origem_id where s.id=:sol3) || ' destino carro, cliente=' || (select un.nome from solicitacao s join unidade_cliente un on un.id=s.unidade_id where s.id=:sol3);
\set ON_ERROR_STOP off
\echo '--- agendamento tenta estoque -> estoque (deve falhar)'
select t_criar_solicitacao_antiga(jsonb_build_object('destino_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
\echo '--- agendamento sem cliente (deve falhar)'
select t_criar_solicitacao_antiga(jsonb_build_object('destino_id',car,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1)))) from ids;
\echo '--- agendamento tenta criar dedicado (deve falhar)'
select t_criar_solicitacao_antiga(jsonb_build_object('destino_id',car,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1,'reservar_para_unidade_id',u2)))) from ids;
\set ON_ERROR_STOP on
\echo '--- agendamento pede item do dedicado de OUTRO cliente (u2) para o cliente u1: o pedido é aceito (o alerta é na tela)'
select t_criar_solicitacao_antiga(jsonb_build_object('destino_id',car,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1,'reservado_unidade_id',u2)))) as sol6 from ids \gset
select 'item sai do dedicado: ' || (select un.nome from solicitacao_item i join unidade_cliente un on un.id=i.reservado_unidade_id where i.solicitacao_id=:sol6);
\set ON_ERROR_STOP off
\echo '--- operador SBC não aceita pedido com origem em Nova Lima (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select t_criar_solicitacao_antiga(jsonb_build_object('origem_id',(select nl from ids),'destino_id',(select sbc from ids),'itens',jsonb_build_array(jsonb_build_object('produto_id',(select fmc from ids),'quantidade',1)))) as sol7 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select aceitar_solicitacao(:sol7);
\echo '--- operador NL (origem) aceita; administrador também poderia'
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:sol7);
select 'status=' || status::text from solicitacao where id=:sol7;

\echo '--- 12. Operador só mexe nos estoques dele (Op NL não tira nada do SBC por nenhum caminho); saldo conferido por chip e por dedicado'
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\echo '--- admin pode qualquer local: compra no SBC 3 FMC 650 Vivo, 10 Claro e 10 Buzzer; ajuste cria 2 dedicados ao Ouro Branco'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',sbc,'itens',jsonb_build_array(
  jsonb_build_object('produto_id',fmc,'quantidade',3,'condicao','vivo'), jsonb_build_object('produto_id',fmc,'quantidade',10,'condicao','claro'),
  jsonb_build_object('produto_id',:bz,'quantidade',10)))) is not null from ids;
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',sbc,'observacao','inventário','itens',jsonb_build_array(
  jsonb_build_object('produto_id',fmc,'quantidade',2,'reservar_para_unidade_id',u1)))) is not null from ids;
select t_transferir(jsonb_build_object('origem_id',sbc,'destino_id',nl,'modo_envio','correios','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) as tr_sbc from ids \gset
create temp table sbc_antes as select produto_id, condicao, reservado_unidade_id, quantidade from saldo where local_id=(select sbc from ids);
select 'SBC FMC650 vivo=' || (select sum(quantidade) from saldo where local_id=sbc and produto_id=fmc and condicao='vivo') || ' claro=' || (select sum(quantidade) from saldo where local_id=sbc and produto_id=fmc and condicao='claro') || ' dedicado Ouro Branco=' || (select sum(quantidade) from saldo where local_id=sbc and produto_id=fmc and reservado_unidade_id=u1) from ids;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\set ON_ERROR_STOP off
\echo '--- Op NL: saída para cliente no SBC (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',sbc,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- Op NL: consumo interno no SBC (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- Op NL: descarte no SBC (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','DESCARTE','local_id',sbc,'observacao','quebrado','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- Op NL: ajuste -1 no SBC (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',sbc,'observacao','teste','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',-1)))) from ids;
\echo '--- Op NL: entrada por compra no SBC (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- Op NL: transferência do SBC para Nova Lima (deve falhar)'
select t_transferir(jsonb_build_object('origem_id',sbc,'destino_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- Op NL: saída do SBC para estoque de técnico (carro) (deve falhar)'
select t_transferir(jsonb_build_object('origem_id',sbc,'destino_id',car,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- Op NL: Dedicados, envia o dedicado do Ouro Branco que está no SBC (deve falhar)'
select t_transferir(jsonb_build_object('origem_id',sbc,'destino_id',car,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1,'reservado_unidade_id',u1)))) from ids;
\echo '--- Op NL: troca de chip no SBC (deve falhar)'
select trocar_chip(jsonb_build_object('local_id',sbc,'produto_id',fmc,'quantidade',1,'de','vivo','para','claro')) from ids;
\echo '--- Op NL: aceitar e atender solicitação com origem no SBC (devem falhar)'
select aceitar_solicitacao(:sol6);
select atender_solicitacao(:sol6, '{}'::jsonb);
\echo '--- Op NL: cancelar transferência que saiu do SBC (deve falhar)'
select cancelar_transferencia(:tr_sbc, 'teste');
\echo '--- Op NL: chamar funções internas direto pela API (devem falhar: permissão negada)'
select fn_gravar_itens(:tr_sbc, jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',5)));
select fn_travar_locais(array[(select sbc from ids)]);
select fn_verificar_saldo(array[(select sbc from ids)]);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'SBC sem mudança depois das tentativas do Op NL: ' || (not exists (
  (select produto_id, condicao, reservado_unidade_id, quantidade from saldo where local_id=(select sbc from ids)) except (select * from sbc_antes))
  and not exists ((select * from sbc_antes) except (select produto_id, condicao, reservado_unidade_id, quantidade from saldo where local_id=(select sbc from ids))))
  || ' itens na transferência do SBC=' || (select count(*) from movimentacao_item where movimentacao_id=:tr_sbc);

\echo '--- saldo por chip: no SBC há 3 FMC 650 Vivo e 10 Claro'
\set ON_ERROR_STOP off
\echo '--- saída de 5 Vivo (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',sbc,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',5,'condicao','vivo')))) from ids;
\echo '--- consumo de 4 Vivo (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',4,'condicao','vivo')))) from ids;
\echo '--- ajuste de -4 Vivo (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',sbc,'observacao','teste','itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',-4,'condicao','vivo')))) from ids;
\echo '--- transferência de 5 Vivo para Nova Lima (deve falhar)'
select t_transferir(jsonb_build_object('origem_id',sbc,'destino_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',5,'condicao','vivo')))) from ids;
\echo '--- trocar 4 Vivo por Claro (deve falhar)'
select trocar_chip(jsonb_build_object('local_id',sbc,'produto_id',fmc,'quantidade',4,'de','vivo','para','claro')) from ids;
\echo '--- 2 Vivo + 2 Vivo na mesma movimentação (4 > 3) (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',2,'condicao','vivo'),jsonb_build_object('produto_id',fmc,'quantidade',2,'condicao','vivo')))) from ids;
\echo '--- livre x dedicado: saída do livre maior que o livre (o dedicado não cobre) (deve falhar)'
select coalesce((select sum(quantidade) from saldo where local_id=sbc and produto_id=fmc and condicao='novo' and reservado_unidade_id is null),0) + 1 as livre_mais_1 from ids \gset
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',:livre_mais_1)))) from ids;
\echo '--- saída de 3 dedicados ao Ouro Branco (só há 2) (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',sbc,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',3,'reservado_unidade_id',u1)))) from ids;
\echo '--- transferência de 3 dedicados ao Ouro Branco (só há 2) (deve falhar)'
select t_transferir(jsonb_build_object('origem_id',sbc,'destino_id',car,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',3,'reservado_unidade_id',u1)))) from ids;
\echo '--- dedicado com chip Vivo (os 2 dedicados são sem chip) (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',sbc,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',1,'condicao','vivo','reservado_unidade_id',u1)))) from ids;
\set ON_ERROR_STOP on
\echo '--- no limite passa: saída de 3 Vivo e de 2 dedicados ao Ouro Branco'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',sbc,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',fmc,'quantidade',3,'condicao','vivo'),jsonb_build_object('produto_id',fmc,'quantidade',2,'reservado_unidade_id',u1)))) is not null from ids;
select 'SBC FMC650 vivo=' || (select sum(quantidade) from saldo where local_id=sbc and produto_id=fmc and condicao='vivo') || ' claro=' || (select sum(quantidade) from saldo where local_id=sbc and produto_id=fmc and condicao='claro') || ' dedicado Ouro Branco=' || (select sum(quantidade) from saldo where local_id=sbc and produto_id=fmc and reservado_unidade_id=u1) || ' algum saldo negativo=' || exists (select 1 from saldo where quantidade < 0) from ids;

\echo '--- 13. Datas (nada no futuro, hoje de São Paulo), meio de envio só Correios e dedicado inteiro'
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select fn_hoje()::text as hoje, (fn_hoje() + 1)::text as amanha, (fn_hoje() + 10)::text as daqui10 \gset
select 'hoje em São Paulo = ' || (fn_hoje() = (now() at time zone 'America/Sao_Paulo')::date);
\set ON_ERROR_STOP off
\echo '--- compra com data de amanhã (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'data',:'amanha','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- consumo com data de amanhã (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',nl,'data',:'amanha','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- transferência com data de envio amanhã (deve falhar)'
select t_transferir(jsonb_build_object('origem_id',nl,'destino_id',sbc,'modo_envio','correios','data',:'amanha','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- troca de chip com data de amanhã (deve falhar)'
select trocar_chip(jsonb_build_object('local_id',:nl2,'produto_id',:fm,'quantidade',1,'de','novo','para','claro','data',:'amanha'));
\set ON_ERROR_STOP on
\echo '--- hoje passa; prazo de chegada pode ser futuro; sem data vale hoje de São Paulo'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'data',:'hoje','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',5)))) is not null from ids;
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',5)))) as sem_data from ids \gset
select t_transferir(jsonb_build_object('origem_id',nl,'destino_id',sbc,'modo_envio','correios','prazo_chegada',:'daqui10','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) as tr_prazo from ids \gset
select 'sem data = hoje: ' || (select data = fn_hoje() from movimentacao where id=:sem_data) || '; transferência envio hoje e prazo futuro: ' || (select data = fn_hoje() and prazo_chegada > fn_hoje() from movimentacao where id=:tr_prazo);

\echo '--- meio de envio: sedex não existe mais, só Correios'
\set ON_ERROR_STOP off
\echo '--- saída para cliente por sedex (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','sedex','local_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- transferência por sedex (deve falhar)'
select t_transferir(jsonb_build_object('origem_id',nl,'destino_id',sbc,'modo_envio','sedex','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\set ON_ERROR_STOP on
select 'movimentações com sedex=' || (select count(*) from movimentacao where modo_envio::text = 'sedex') || ' com correios=' || (select count(*) from movimentacao where modo_envio = 'correios');

\echo '--- dedicado inteiro: ajuste cria no Nova Lima, para Gerdau - Ouro Branco, 2 FMC 150 Claro, 1 FMC 150 Vivo e 3 Buzzer'
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',nl,'observacao','inventário','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:fm,'quantidade',2,'condicao','claro','reservar_para_unidade_id',u1),
  jsonb_build_object('produto_id',:fm,'quantidade',1,'condicao','vivo','reservar_para_unidade_id',u1),
  jsonb_build_object('produto_id',:bz,'quantidade',3,'reservar_para_unidade_id',u1)))) is not null from ids;
select 'NL dedicado Ouro Branco=' || (select sum(quantidade) from saldo where local_id=nl and reservado_unidade_id=u1) from ids;
\set ON_ERROR_STOP off
\echo '--- saída só dos 2 Claro (deve falhar: faltam 4)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:fm,'quantidade',2,'condicao','claro','reservado_unidade_id',u1)))) from ids;
\echo '--- Dedicados: transferência dos módulos sem os Buzzer (deve falhar: faltam 3)'
select t_transferir(jsonb_build_object('origem_id',nl,'destino_id',sbc,'modo_envio','correios','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:fm,'quantidade',2,'condicao','claro','reservado_unidade_id',u1),
  jsonb_build_object('produto_id',:fm,'quantidade',1,'condicao','vivo','reservado_unidade_id',u1)))) from ids;
\echo '--- consumo de 1 Buzzer dedicado (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1,'reservado_unidade_id',u1)))) from ids;
\echo '--- descarte dos 3 Buzzer dedicados (deve falhar: faltam 3 módulos)'
select registrar_movimentacao(jsonb_build_object('tipo','DESCARTE','local_id',nl,'observacao','quebrado','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',3,'reservado_unidade_id',u1)))) from ids;
\echo '--- ajuste reduzindo 1 Claro dedicado (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',nl,'observacao','contagem','itens',jsonb_build_array(jsonb_build_object('produto_id',:fm,'quantidade',-1,'condicao','claro','reservado_unidade_id',u1)))) from ids;
\set ON_ERROR_STOP on
\echo '--- Dedicados: transferência de tudo (2 Claro, 1 Vivo, 3 Buzzer) para o SBC passa'
select t_transferir(jsonb_build_object('origem_id',nl,'destino_id',sbc,'modo_envio','correios','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:fm,'quantidade',2,'condicao','claro','reservado_unidade_id',u1),
  jsonb_build_object('produto_id',:fm,'quantidade',1,'condicao','vivo','reservado_unidade_id',u1),
  jsonb_build_object('produto_id',:bz,'quantidade',3,'reservado_unidade_id',u1)))) as tr_ded from ids \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select confirmar_recebimento(:tr_ded);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'NL dedicado Ouro Branco=' || coalesce((select sum(quantidade) from saldo where local_id=nl and reservado_unidade_id=u1),0) || ' SBC dedicado Ouro Branco=' || coalesce((select sum(quantidade) from saldo where local_id=sbc and reservado_unidade_id=u1),0) from ids;
\echo '--- Op SBC entrega tudo ao Ouro Branco numa saída só'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',sbc,'unidade_id',u1,'itens',jsonb_build_array(
  jsonb_build_object('produto_id',:fm,'quantidade',2,'condicao','claro','reservado_unidade_id',u1),
  jsonb_build_object('produto_id',:fm,'quantidade',1,'condicao','vivo','reservado_unidade_id',u1),
  jsonb_build_object('produto_id',:bz,'quantidade',3,'reservado_unidade_id',u1)))) is not null from ids;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'SBC dedicado Ouro Branco=' || coalesce((select sum(quantidade) from saldo where local_id=sbc and reservado_unidade_id=u1),0) || ' algum saldo negativo=' || exists (select 1 from saldo where quantidade < 0) from ids;

\echo '--- 14. Novo fluxo: transferência é pedido (a origem aceita e envia); solicitação só do agendamento para cliente'
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\echo '--- preparo (admin): Nova Lima recebe 10 Buzzer e 5 FMC 650 Claro; ajuste cria dedicado da Mineração no NL (2 Buzzer + 1 FMC 650 Vivo)'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'itens',jsonb_build_array(
  jsonb_build_object('produto_id',:bz,'quantidade',10), jsonb_build_object('produto_id',fmc,'quantidade',5,'condicao','claro')))) is not null from ids;
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',nl,'observacao','inventário','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:bz,'quantidade',2,'reservar_para_unidade_id',u2), jsonb_build_object('produto_id',fmc,'quantidade',1,'condicao','vivo','reservar_para_unidade_id',u2)))) is not null from ids;
select coalesce(sum(quantidade),0) as bz_nl_antes from saldo where local_id=(select nl from ids) and produto_id=:bz and reservado_unidade_id is null \gset

\echo '--- pedido de transferência: consulta, técnico e agendamento não criam (devem falhar)'
\set ON_ERROR_STOP off
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \gset
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',car,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',car,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',car,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- não existe mais envio direto: criar_transferencia pela API (deve falhar: permissão negada)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select criar_transferencia(jsonb_build_object('origem_id',nl,'destino_id',car,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- pedido com item tirado do dedicado direto (deve falhar: use dedicados)'
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1,'reservado_unidade_id',u2)))) from ids;
\echo '--- pedido levando dedicado que não existe na origem (deve falhar)'
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',sbc,'dedicados',jsonb_build_array(u1))) from ids;
\echo '--- pedido sem itens (deve falhar)'
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',sbc)) from ids;
\set ON_ERROR_STOP on

\echo '--- Op SBC cria pedido de Nova Lima para o carro do técnico (qualquer origem), com chamado Jira'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',car,'chamado_url','https://jira.exemplo/browse/OPS-1','observacao','urgente',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',3), jsonb_build_object('produto_id',fmc,'quantidade',2)))) as pt1 from ids \gset
select id as pt1_fmc from solicitacao_item where solicitacao_id=:pt1 and produto_id=(select fmc from ids) \gset
select 'pt1: tipo=' || tipo || ' status=' || status::text || ' chamado=' || chamado_url from solicitacao where id=:pt1;
select 'Op SBC na view: situacao=' || situacao || ' pode_aceitar=' || pode_aceitar || ' pode_cancelar=' || pode_cancelar from solicitacao_acoes where id=:pt1;
\set ON_ERROR_STOP off
\echo '--- Op SBC aceita pedido com origem em Nova Lima (deve falhar)'
select aceitar_solicitacao(:pt1);
\echo '--- Op NL envia antes de aceitar (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select atender_solicitacao(:pt1, '{"modo_envio":"tecnico"}'::jsonb);
\set ON_ERROR_STOP on
select 'Op NL na view: pode_aceitar=' || pode_aceitar || ' pode_atender=' || pode_atender || ' saldo NL não mudou com o pedido: ' || ((select coalesce(sum(quantidade),0) from saldo where local_id=(select nl from ids) and produto_id=:bz and reservado_unidade_id is null) = :bz_nl_antes) from solicitacao_acoes where id=:pt1;
select aceitar_solicitacao(:pt1);
select 'aceito: status=' || status::text || ' prazo≈1 dia: ' || (prazo_producao - now() between interval '23 hours' and interval '25 hours') from solicitacao where id=:pt1;
\set ON_ERROR_STOP off
\echo '--- envio com data de amanhã (deve falhar)'
select atender_solicitacao(:pt1, jsonb_build_object('modo_envio','tecnico','data',(fn_hoje()+1)::text));
\echo '--- envio sem meio de envio (deve falhar)'
select atender_solicitacao(:pt1, '{}'::jsonb);
\echo '--- envio por sedex (deve falhar)'
select atender_solicitacao(:pt1, '{"modo_envio":"sedex"}'::jsonb);
\set ON_ERROR_STOP on
\echo '--- Op NL envia: módulos com chip Claro (escolhido no envio), prazo de chegada futuro -> em trânsito; saldo sai na hora'
select atender_solicitacao(:pt1, jsonb_build_object('modo_envio','tecnico','codigo_rastreio','R1','prazo_chegada',(fn_hoje()+3)::text,
  'chips',jsonb_build_object(:'pt1_fmc','claro'))) as mv1 \gset
select 'enviado: situacao=' || (select situacao from solicitacao_acoes where id=:pt1) || ' movimentação=' || m.tipo::text || '/' || m.status::text || ' modo=' || m.modo_envio::text
  || ' chamado na movimentação=' || coalesce(m.chamado_url,'-') || ' NL Buzzer saiu 3: ' || ((select coalesce(sum(quantidade),0) from saldo where local_id=(select nl from ids) and produto_id=:bz and reservado_unidade_id is null) = :bz_nl_antes - 3)
  from movimentacao m where m.id=:mv1;
\set ON_ERROR_STOP off
\echo '--- enviar de novo o mesmo pedido (deve falhar)'
select atender_solicitacao(:pt1, '{"modo_envio":"tecnico"}'::jsonb);
\echo '--- cancelar pedido já enviado (deve falhar)'
select cancelar_solicitacao(:pt1);
\set ON_ERROR_STOP on
\echo '--- técnico vê o pedido para o carro dele e confirma o recebimento'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select 'técnico vê o pedido: ' || (select count(*) from solicitacao where id=:pt1) || ' e não cria solicitação nem pedido';
select confirmar_recebimento(:mv1);
select 'recebido: situacao=' || (select situacao from solicitacao_acoes where id=:pt1) || ' carro FMC 650 Claro=' || (select sum(quantidade) from saldo where local_id=(select car from ids) and produto_id=(select fmc from ids) and condicao='claro');

\echo '--- pedido com dedicado: Op NL pede levar o dedicado da Mineração (inteiro) do NL para o SBC'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',sbc,'dedicados',jsonb_build_array(u2))) as pt2 from ids \gset
select aceitar_solicitacao(:pt2);
select atender_solicitacao(:pt2, '{"modo_envio":"correios"}'::jsonb) as mv2 \gset
select 'itens enviados do dedicado=' || (select count(*) || ' linhas, ' || sum(quantidade) || ' unidades' from movimentacao_item where movimentacao_id=:mv2) || ' NL dedicado Mineração=' || coalesce((select sum(quantidade) from saldo where local_id=nl and reservado_unidade_id=u2),0) from ids;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select confirmar_recebimento(:mv2);
select 'SBC dedicado Mineração=' || (select sum(quantidade) from saldo where local_id=sbc and reservado_unidade_id=u2) from ids;
\echo '--- pedido com Dedicado para: 1 Buzzer livre do NL chega ao SBC dedicado ao Ouro Branco'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1,'reservar_para_unidade_id',u1)))) as pt3 from ids \gset
select aceitar_solicitacao(:pt3);
select atender_solicitacao(:pt3, '{"modo_envio":"correios"}'::jsonb) as mv3 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select confirmar_recebimento(:mv3);
select 'SBC dedicado Ouro Branco (Buzzer)=' || (select sum(quantidade) from saldo where local_id=sbc and reservado_unidade_id=u1 and produto_id=:bz) from ids;
\echo '--- cancelar: só o administrador ou o operador da ORIGEM cancelam pedido aberto ou em produção'
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) as pt4 from ids \gset
select 'Op SBC (criou, mas a origem é NL) na view: pode_cancelar=' || pode_cancelar from solicitacao_acoes where id=:pt4;
\set ON_ERROR_STOP off
\echo '--- Op SBC cancela pedido aberto com origem no NL, mesmo tendo criado (deve falhar)'
select cancelar_solicitacao(:pt4);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'Op NL (origem) na view: pode_cancelar=' || pode_cancelar from solicitacao_acoes where id=:pt4;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
-- ajustes 8: sem responsável só o admin cancela
select cancelar_solicitacao(:pt4);
select 'pt4 cancelado pelo operador da origem: ' || (select situacao from solicitacao_acoes where id=:pt4);
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',nl,'destino_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) as pt5 from ids \gset
select aceitar_solicitacao(:pt5);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
\set ON_ERROR_STOP off
\echo '--- Op SBC cancela pedido em produção com origem no NL (deve falhar)'
select cancelar_solicitacao(:pt5);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select cancelar_solicitacao(:pt5);
select 'pt5 em produção cancelado pelo admin: ' || (select situacao from solicitacao_acoes where id=:pt5);
\echo '--- retirar dedicado: quem cancela é o operador do DESTINO'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','retirar_dedicado','destino_id',sbc,'unidade_id',u1,'chamado_url','https://jira.exemplo/browse/AG-10','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) as s5 from ids \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\set ON_ERROR_STOP off
\echo '--- Op NL cancela retirada com destino no SBC (deve falhar)'
select cancelar_solicitacao(:s5);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
-- ajustes 8: sem responsável só o admin cancela
select cancelar_solicitacao(:s5);
select 's5 cancelada pelo admin: ' || (select situacao from solicitacao_acoes where id=:s5);

\echo '--- solicitação: operador, técnico e consulta não criam (devem falhar; o administrador cria, ver cenário 23)'
\set ON_ERROR_STOP off
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \gset
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- agendamento: tipo antigo (estoque -> técnico) não existe mais (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select criar_solicitacao(jsonb_build_object('finalidade','manutencao','destino_id',car,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- agendamento sem cliente (deve falhar)'
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- agendamento pede item de dedicado ou cria dedicado em enviar_cliente (devem falhar: só livre)'
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1,'reservado_unidade_id',u2)))) from ids;
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1,'reservar_para_unidade_id',u1)))) from ids;
\set ON_ERROR_STOP on
\echo '--- agendamento: enviar ao cliente Ouro Branco 2 Buzzer e 1 FMC 650 do NL (chip escolhido no atendimento)'
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',nl,'unidade_id',u1,'chamado_url','https://jira.exemplo/browse/AG-7',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',2), jsonb_build_object('produto_id',fmc,'quantidade',1)))) as s1 from ids \gset
select id as s1_fmc from solicitacao_item where solicitacao_id=:s1 and produto_id=(select fmc from ids) \gset
\set ON_ERROR_STOP off
\echo '--- Op SBC aceita solicitação com origem no NL (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select aceitar_solicitacao(:s1);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:s1);
\set ON_ERROR_STOP off
\echo '--- agendamento cancela depois de aceita (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select cancelar_solicitacao(:s1);
\echo '--- atender sem meio de envio, e por técnico sem dizer qual (devem falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select atender_solicitacao(:s1, '{}'::jsonb);
select atender_solicitacao(:s1, '{"modo_envio":"tecnico"}'::jsonb);
\set ON_ERROR_STOP on
\echo '--- Op NL atende: técnico Ze PJ leva, FMC 650 com Claro -> SAÍDA PARA CLIENTE na hora'
select atender_solicitacao(:s1, jsonb_build_object('modo_envio','tecnico','tecnico_id',(select id from tecnico where nome='Ze PJ'),'chips',jsonb_build_object(:'s1_fmc','claro'))) as ms1 \gset
select 'saída: ' || m.tipo::text || ' modo=' || m.modo_envio::text || ' técnico=' || t.nome || ' cliente=' || u.nome || ' chamado=' || m.chamado_url
  || ' itens=' || (select string_agg(p.nome || ' ' || i.condicao::text || ' x' || i.quantidade, ', ' order by p.nome) from movimentacao_item i join produto p on p.id=i.produto_id where i.movimentacao_id=m.id)
  || ' situacao=' || (select situacao from solicitacao_acoes where id=:s1)
  from movimentacao m join tecnico t on t.id=m.tecnico_id join unidade_cliente u on u.id=m.unidade_id where m.id=:ms1;

\echo '--- enviar dedicado: agendamento manda o dedicado da Mineração que está no SBC (vai inteiro)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\set ON_ERROR_STOP off
\echo '--- enviar_dedicado com itens (deve falhar) e sem dedicado na origem (deve falhar)'
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_dedicado','origem_id',sbc,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_dedicado','origem_id',nl,'unidade_id',u2)) from ids;
\echo '--- enviar dedicado sem link do chamado, com link em branco e com link sem http (devem falhar)'
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_dedicado','origem_id',sbc,'unidade_id',u2)) from ids;
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_dedicado','origem_id',sbc,'unidade_id',u2,'chamado_url','   ')) from ids;
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_dedicado','origem_id',sbc,'unidade_id',u2,'chamado_url','jira.exemplo/browse/AG-8')) from ids;
\echo '--- retirar dedicado sem link do chamado e com link ftp (devem falhar)'
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','retirar_dedicado','destino_id',nl,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','retirar_dedicado','destino_id',nl,'unidade_id',u1,'chamado_url','ftp://jira.exemplo/AG-9','itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\set ON_ERROR_STOP on
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_dedicado','origem_id',sbc,'unidade_id',u2,'chamado_url','https://jira.exemplo/browse/AG-8')) as s2 from ids \gset
select 's2 chamado=' || chamado_url from solicitacao where id=:s2;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select aceitar_solicitacao(:s2);
select atender_solicitacao(:s2, '{"modo_envio":"correios","codigo_rastreio":"BR1"}'::jsonb) as ms2 \gset
select 'saída do dedicado: ' || (select count(*) || ' linhas, ' || sum(quantidade) || ' unidades' from movimentacao_item where movimentacao_id=:ms2) || ' SBC dedicado Mineração=' || coalesce((select sum(quantidade) from saldo where local_id=sbc and reservado_unidade_id=u2),0) from ids;

\echo '--- retirar dedicado: agendamento pede buscar no Ouro Branco 2 FMC 650 Vivo e 1 Buzzer para o NL'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','retirar_dedicado','destino_id',nl,'unidade_id',u1,'chamado_url','https://jira.exemplo/browse/AG-9','itens',jsonb_build_array(
  jsonb_build_object('produto_id',fmc,'quantidade',2,'condicao','vivo'), jsonb_build_object('produto_id',:bz,'quantidade',1)))) as s3 from ids \gset
\set ON_ERROR_STOP off
\echo '--- Op SBC aceita retirada com destino no NL (deve falhar); Op NL registra a chegada antes de aceitar (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select aceitar_solicitacao(:s3);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select atender_solicitacao(:s3, '{}'::jsonb);
\set ON_ERROR_STOP on
select aceitar_solicitacao(:s3);
select atender_solicitacao(:s3, '{}'::jsonb) as ms3 \gset
select 'chegada: ' || m.tipo::text || ' no ' || l.nome || ' itens dedicados a ' || (select string_agg(distinct u.nome, ',') from movimentacao_item i join unidade_cliente u on u.id=i.reservar_para_unidade_id where i.movimentacao_id=m.id)
  || ' NL dedicado Ouro Branco=' || (select sum(quantidade) from saldo where local_id=(select nl from ids) and reservado_unidade_id=(select u1 from ids))
  from movimentacao m join local l on l.id=m.local_destino_id where m.id=:ms3;
\echo '--- agendamento cancela solicitação ainda aberta (quem criou pode)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\echo '--- enviar ao cliente sem link do chamado continua valendo (chamado opcional)'
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',sbc,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) as s4 from ids \gset
\set ON_ERROR_STOP off
\echo '--- agendamento cancela a própria solicitação aberta (deve falhar desde o ajustes 8)'
select cancelar_solicitacao(:s4);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select cancelar_solicitacao(:s4);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select 's4: ' || (select situacao from solicitacao_acoes where id=:s4);
\echo '--- pedidos antigos continuam com tipo legado; nenhum saldo negativo'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'legado=' || count(*) filter (where tipo='legado') || ' transferencia=' || count(*) filter (where tipo='transferencia') || ' enviar_cliente=' || count(*) filter (where tipo='enviar_cliente')
  || ' enviar_dedicado=' || count(*) filter (where tipo='enviar_dedicado') || ' retirar_dedicado=' || count(*) filter (where tipo='retirar_dedicado')
  || ' algum saldo negativo=' || exists (select 1 from saldo where quantidade < 0) from solicitacao;

\echo '--- 15. Ver como: só o administrador real simula outro perfil, com os mesmos acessos de verdade; voltar sempre funciona'
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'Op NL: perfil_real=' || perfil_real || ' perfil=' || perfil || ' simulando=' || simulando from minha_visualizacao;
\set ON_ERROR_STOP off
\echo '--- Op NL tenta ver como agendamento, consulta e técnico (devem falhar)'
select definir_visualizacao(jsonb_build_object('perfil','agendamento','local_id',(select sbc from ids)));
select definir_visualizacao('{"perfil":"consulta"}'::jsonb);
select definir_visualizacao(jsonb_build_object('perfil','tecnico','tecnico_id',(select id from tecnico where nome='Ze PJ')));
\echo '--- consulta tenta ver como operador (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \gset
select definir_visualizacao(jsonb_build_object('perfil','operador','local_id',(select nl from ids)));
\set ON_ERROR_STOP on
\echo '--- uma linha de simulação gravada para quem não é admin não vale (o banco só olha a simulação do admin real)'
reset role;
insert into visualizacao (usuario_id, perfil, local_id) values ('00000000-0000-0000-0000-0000000000b1', 'agendamento', (select id from local where nome like 'São%'));
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'Op NL com linha forjada: perfil=' || fn_perfil() || ' opera SBC=' || fn_pode_operar_local((select sbc from ids)) || ' simulando=' || (select simulando from minha_visualizacao);
reset role;
delete from visualizacao where usuario_id = '00000000-0000-0000-0000-0000000000b1';
set role authenticated;

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\set ON_ERROR_STOP off
\echo '--- admin: operador sem estoque, operador num carro de técnico e perfil inválido (devem falhar)'
select definir_visualizacao('{"perfil":"operador"}'::jsonb);
select definir_visualizacao(jsonb_build_object('perfil','operador','local_id',(select car from ids)));
select definir_visualizacao('{"perfil":"chefe"}'::jsonb);
\set ON_ERROR_STOP on
\echo '--- admin vê como operador de Nova Lima'
select definir_visualizacao(jsonb_build_object('perfil','operador','local_id',(select nl from ids)));
select 'admin como operador: perfil_real=' || perfil_real || ' perfil=' || perfil || ' simulando=' || simulando || ' local=' || local_nome || ' locais_operaveis=' || (select string_agg(l.nome, ',') from local l where l.id = any(locais_operaveis)) from minha_visualizacao;
select 'vê só o estoque dele: locais no saldo=' || (select string_agg(distinct l.nome, ',') from saldo s join local l on l.id=s.local_id);
\set ON_ERROR_STOP off
\echo '--- como operador NL: entrada e consumo no SBC (devem falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\echo '--- como operador NL: aceitar pedido com origem no SBC (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
\set ON_ERROR_STOP on
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',sbc,'destino_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) as pv1 from ids \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\set ON_ERROR_STOP off
select aceitar_solicitacao(:pv1);
\echo '--- como operador: cadastro de item e estorno, que são do administrador (devem falhar)'
insert into produto (nome) values ('Item criado simulando');
select estornar_movimentacao(1, 'teste');
\set ON_ERROR_STOP on
\echo '--- como operador NL: entrada no NL passa e fica gravada com o usuário real (admin)'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',2)))) as mvc from ids \gset
select 'criado_por é o admin real: ' || (criado_por = '00000000-0000-0000-0000-00000000000a') from movimentacao where id=:mvc;

\echo '--- admin vê como agendamento do SBC: cria solicitação, não registra nem cria pedido'
select definir_visualizacao(jsonb_build_object('perfil','agendamento','local_id',(select sbc from ids)));
select 'como agendamento: perfil=' || perfil || ' local=' || local_nome from minha_visualizacao;
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',sbc,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) as sv1 from ids \gset
select 'solicitação criada pelo admin real: ' || (tecnico_id = '00000000-0000-0000-0000-00000000000a') || ' tipo=' || tipo from solicitacao where id=:sv1;
\set ON_ERROR_STOP off
\echo '--- como agendamento: registrar e criar pedido de transferência (devem falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',sbc,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',sbc,'destino_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
\set ON_ERROR_STOP on

\echo '--- admin vê como consulta: vê tudo, não escreve'
select definir_visualizacao('{"perfil":"consulta"}'::jsonb);
select 'como consulta: perfil=' || perfil || ' locais no saldo=' || (select count(distinct local_id) from saldo) from minha_visualizacao;
\set ON_ERROR_STOP off
\echo '--- como consulta: registrar, criar solicitação, criar pedido e aceitar (devem falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','manutencao','tipo','enviar_cliente','origem_id',sbc,'unidade_id',u1,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select t_criar_pedido_transferencia(jsonb_build_object('origem_id',sbc,'destino_id',nl,'itens',jsonb_build_array(jsonb_build_object('produto_id',:bz,'quantidade',1)))) from ids;
select aceitar_solicitacao(:pv1);
\set ON_ERROR_STOP on

\echo '--- admin vê como o técnico Ze PJ (sem login): vê só o estoque dele; a base vira o local'
select definir_visualizacao(jsonb_build_object('perfil','tecnico','tecnico_id',(select id from tecnico where nome='Ze PJ')));
select 'como técnico: perfil=' || perfil || ' técnico=' || tecnico_nome || ' local (base)=' || local_nome || ' locais no saldo=' || coalesce((select string_agg(distinct l.nome, ',') from saldo s join local l on l.id=s.local_id), '-') from minha_visualizacao;
\set ON_ERROR_STOP off
\echo '--- como técnico: consumo interno e saída do estoque do NL (devem falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','CONSUMO_INTERNO','local_id',(select id from local where nome='Estoque Ze PJ'),'itens',jsonb_build_array(jsonb_build_object('produto_id',(select chi from ids),'quantidade',1))));
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','local_id',nl,'unidade_id',u2,'itens',jsonb_build_array(jsonb_build_object('produto_id',chi,'quantidade',1)))) from ids;
\set ON_ERROR_STOP on
\echo '--- como técnico: entrega todo o dedicado da Mineração que está com ele (o técnico da saída é o Ze PJ)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','local_id',(select id from local where nome='Estoque Ze PJ'),'unidade_id',(select u2 from ids),
  'itens',(select jsonb_agg(jsonb_build_object('produto_id',produto_id,'condicao',condicao,'quantidade',quantidade,'reservado_unidade_id',reservado_unidade_id))
             from saldo where local_id=(select id from local where nome='Estoque Ze PJ') and reservado_unidade_id=(select u2 from ids) and quantidade > 0))) as mvt \gset
select 'saída do técnico simulado: técnico=' || t.nome || ' modo=' || m.modo_envio::text || ' criado_por admin=' || (m.criado_por = '00000000-0000-0000-0000-00000000000a') from movimentacao m join tecnico t on t.id=m.tecnico_id where m.id=:mvt;

\echo '--- voltar a administrador (com null) funciona simulando; a auditoria grava o usuário real'
select definir_visualizacao('{"perfil":null}'::jsonb);
select 'voltou: perfil=' || perfil || ' simulando=' || simulando || ' locais_operaveis=' || cardinality(locais_operaveis) from minha_visualizacao;
select 'auditoria Ver como com o admin real: ' || count(*) from auditoria where acao='VER_COMO' and usuario_id='00000000-0000-0000-0000-00000000000a';
select definir_visualizacao(jsonb_build_object('perfil','operador','local_id',(select nl from ids)));
select definir_visualizacao('{}'::jsonb);
select 'voltar com objeto vazio: perfil=' || fn_perfil() || ' opera SBC=' || fn_pode_operar_local((select sbc from ids));
\set ON_ERROR_STOP off
\echo '--- funções internas do Ver como pela API (devem falhar: permissão negada)'
select fn_perfil_real();
select fn_tecnico_atual();
\set ON_ERROR_STOP on

\echo '--- 21. Chip ruim: descartar o Claro e pegar outro Claro (módulo continua Claro; avulso Claro -1)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select (select id from local where nome='Nova Lima') as nl3, (select id from produto where nome='Módulo FMC 150') as fm3, (select id from produto where nome='Chip Claro M2M') as chc3 \gset
select 'antes: modulos claro=' || (select sum(quantidade) from saldo where local_id=:nl3 and produto_id=:fm3 and condicao='claro') || ' avulso Claro=' || (select sum(quantidade) from saldo where local_id=:nl3 and produto_id=:chc3);
select trocar_chip(jsonb_build_object('local_id',:nl3,'produto_id',:fm3,'quantidade',1,'de','claro','para','claro','chip_retirado','descartar','observacao','não conectou na produção')) is not null;
select 'depois: modulos claro=' || (select sum(quantidade) from saldo where local_id=:nl3 and produto_id=:fm3 and condicao='claro') || ' avulso Claro=' || (select sum(quantidade) from saldo where local_id=:nl3 and produto_id=:chc3);
\set ON_ERROR_STOP off
\echo '--- mesmo chip sem descartar (deve falhar)'
select trocar_chip(jsonb_build_object('local_id',:nl3,'produto_id',:fm3,'quantidade',1,'de','claro','para','claro')) is not null;
\set ON_ERROR_STOP on
\echo '--- 22. Arqia: entrada de chip Arqia avulso e instalação em módulo sem chip'
select (select id from produto where nome='Chip Arqia M2M') as cha \gset
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',:nl3,'itens',jsonb_build_array(jsonb_build_object('produto_id',:cha,'quantidade',2)))) is not null;
select trocar_chip(jsonb_build_object('local_id',:nl3,'produto_id',:fm3,'quantidade',2,'de','novo','para','arqia')) is not null;
select 'arqia: modulos=' || (select sum(quantidade) from saldo where local_id=:nl3 and produto_id=:fm3 and condicao='arqia') || ' chip avulso Arqia=' || (select coalesce(sum(quantidade),0) from saldo where local_id=:nl3 and produto_id=:cha);
\echo '--- 23. Admin: envio para estoque técnico, registrar transferência, troca de chips entre equipamentos, solicitação'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select definir_visualizacao(jsonb_build_object('perfil','admin'));
select (select id from local where nome='Nova Lima') as n23, (select id from local where nome like 'São%') as s23,
       (select id from tecnico where nome='Ze PJ') as ze23, (select id from local where nome='Estoque Ze PJ') as zel23,
       (select id from produto where nome='Módulo FMC 130') as pa23, (select id from produto where nome='Módulo ECO 5') as pb23,
       (select id from produto where nome='DashCAM') as dc23, (select id from produto where nome='Cabo rede') as cr23,
       (select id from unidade_cliente where nome='Ouro Branco') as u23 \gset
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',:n23,'observacao','carga do cenário 23','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:pa23,'condicao','vivo','quantidade',4), jsonb_build_object('produto_id',:pb23,'condicao','claro','quantidade',4),
  jsonb_build_object('produto_id',:dc23,'condicao','novo','quantidade',2), jsonb_build_object('produto_id',:cr23,'quantidade',10)))) is not null;
\set ON_ERROR_STOP off
\echo '--- envio para estoque técnico sem modo de envio (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENVIO_TECNICO','local_id',:n23,'tecnico_id',:ze23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',2))));
\echo '--- envio para estoque técnico sem técnico (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENVIO_TECNICO','local_id',:n23,'modo_envio','tecnico','itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',2))));
\set ON_ERROR_STOP on
\echo '--- envio para estoque técnico ok: entra na hora no estoque do Ze PJ'
select registrar_movimentacao(jsonb_build_object('tipo','ENVIO_TECNICO','local_id',:n23,'tecnico_id',:ze23,'modo_envio','tecnico','itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',2)))) as env23 \gset
select 'envio técnico: status=' || (select status from movimentacao where id=:env23) || ' Ze cabo rede=' || (select sum(quantidade) from saldo where local_id=:zel23 and produto_id=:cr23);
\set ON_ERROR_STOP off
\echo '--- registrar transferência sem modo de envio (deve falhar)'
select t_registrar_transferencia(jsonb_build_object('origem_id',:n23,'destino_id',:s23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',3))));
\set ON_ERROR_STOP on
\echo '--- registrar transferência ok (em trânsito, com chamado); SBC confirma'
select t_registrar_transferencia(jsonb_build_object('origem_id',:n23,'destino_id',:s23,'modo_envio','correios','chamado_url','https://jira/HW-1','itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',3)))) as tr23 \gset
select 'transferência: ' || status || ' chamado=' || chamado_url from movimentacao where id=:tr23;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select confirmar_recebimento(:tr23);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'SBC cabo rede=' || (select sum(quantidade) from saldo where local_id=:s23 and produto_id=:cr23);
\set ON_ERROR_STOP off
\echo '--- técnico registra transferência (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000c1',false) \gset
select t_registrar_transferencia(jsonb_build_object('origem_id',:n23,'destino_id',:s23,'modo_envio','correios','itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',1))));
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\echo '--- trocar chips entre módulo (M2M) e DashCAM (Voz e Dados) (deve falhar)'
select trocar_chips_entre(jsonb_build_object('local_id',:n23,'produto_a_id',:pa23,'chip_a','vivo','produto_b_id',:dc23,'chip_b','novo','quantidade',1));
\echo '--- trocar chips entre equipamentos com mais do que há (deve falhar)'
select trocar_chips_entre(jsonb_build_object('local_id',:n23,'produto_a_id',:pa23,'chip_a','vivo','produto_b_id',:pb23,'chip_b','claro','quantidade',9));
\set ON_ERROR_STOP on
\echo '--- trocar chips: 3 FMC 130 Vivo <-> 3 ECO 5 Claro'
select trocar_chips_entre(jsonb_build_object('local_id',:n23,'produto_a_id',:pa23,'chip_a','vivo','produto_b_id',:pb23,'chip_b','claro','quantidade',3)) is not null;
select 'FMC130 claro=' || (select sum(quantidade) from saldo where local_id=:n23 and produto_id=:pa23 and condicao='claro') ||
       ' vivo=' || (select sum(quantidade) from saldo where local_id=:n23 and produto_id=:pa23 and condicao='vivo') ||
       ' ECO5 vivo=' || (select sum(quantidade) from saldo where local_id=:n23 and produto_id=:pb23 and condicao='vivo');
\set ON_ERROR_STOP off
\echo '--- admin cria solicitação sem finalidade (deve falhar)'
select t_criar_solicitacao_v1(jsonb_build_object('tipo','enviar_cliente','origem_id',:n23,'unidade_id',:u23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',1))));
\set ON_ERROR_STOP on
\echo '--- admin cria solicitação (ok) e cancela'
select t_criar_solicitacao_v1(jsonb_build_object('finalidade','mobilizacao','tipo','enviar_cliente','origem_id',:n23,'unidade_id',:u23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',1)))) as sol23 \gset
select cancelar_solicitacao(:sol23);
select 'solicitação do admin: ' || status || ' finalidade=' || finalidade from solicitacao where id=:sol23;

\echo '--- 24. Admin exclui item, cliente e unidade (excluído x desativado)'
insert into produto (nome) values ('Item Teste Livre');
insert into cliente (nome) values ('Cliente Teste Livre');
insert into unidade_cliente (cliente_id, nome) select id, 'Unidade Livre' from cliente where nome = 'Cliente Teste Livre';
insert into unidade_cliente (cliente_id, nome) select id, 'Unidade Livre 2' from cliente where nome = 'Gerdau';
\set ON_ERROR_STOP off
\echo '--- item com nome repetido em outra caixa (deve falhar)'
insert into produto (nome) values ('item teste livre');
\echo '--- operador exclui item, cliente e unidade (devem falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select excluir_item((select id from produto where nome='Item Teste Livre'));
select excluir_cliente((select id from cliente where nome='Cliente Teste Livre'));
select excluir_unidade((select id from unidade_cliente where nome='Unidade Livre 2'));
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'item livre: ' || excluir_item((select id from produto where nome='Item Teste Livre')) ||
       ' | item com histórico: ' || excluir_item(:cr23) ||
       ' | unidade livre: ' || excluir_unidade((select id from unidade_cliente where nome='Unidade Livre 2')) ||
       ' | unidade com histórico: ' || excluir_unidade(:u23) ||
       ' | cliente livre: ' || excluir_cliente((select id from cliente where nome='Cliente Teste Livre')) ||
       ' | cliente com histórico: ' || excluir_cliente((select id from cliente where nome='CSN'));
select 'ativos: cabo rede=' || (select ativo from produto where id=:cr23) || ' Ouro Branco=' || (select ativo from unidade_cliente where id=:u23) ||
       ' CSN=' || (select ativo from cliente where nome='CSN') || ' unidades CSN ativas=' || (select count(*) from unidade_cliente u join cliente c on c.id=u.cliente_id where c.nome='CSN' and u.ativo);

\echo '--- 25. Kits (item_associado)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
create temp view v_kit as
  select p.nome as prod, a.nome as assoc, ia.quantidade, ia.opcional, ia.grupo
    from item_associado ia join produto p on p.id = ia.produto_id join produto a on a.id = ia.associado_id;
grant select on v_kit to authenticated;
select 'kit FMC 650 ok: ' || ((select string_agg(assoc, ',' order by assoc) from v_kit where prod='Módulo FMC 650') = 'Antena GPS,Antena GSM Femea,Chicote FMC650');
select 'kit Galileo ok: ' || ((select string_agg(assoc || case when opcional then '(opc)' else '' end, ',' order by assoc) from v_kit where prod='Módulo Galileo 7x / 10HUB')
                              = 'Antena GPS,Antena GSM Macho,Antena Wifi(opc),Chicote Galileo 7x / 10HUB');
select 'kit MDVR 3404 ok: ' || ((select string_agg(assoc || case when opcional then '(opc)' else '' end, ',' order by assoc) from v_kit where prod='MDVR 3404')
                              = 'Antena GPS,Antena GSM Macho,Antena Wifi(opc),Chicote MDVR');
select 'kit MDVR 5404 sem chicote ok: ' || ((select string_agg(assoc || case when opcional then '(opc)' else '' end, ',' order by assoc) from v_kit where prod='MDVR 5404')
                              = 'Antena GPS,Antena GSM Macho,Antena Wifi(opc)');
select 'kit DashCAM ok: ' || ((select string_agg(assoc, ',') from v_kit where prod='DashCAM') = 'Chicote DashCAM');
select 'kit ECO 5 só chicote ok: ' || ((select string_agg(assoc, ',') from v_kit where prod='Módulo ECO 5') = 'Chicote ECO 5');
select 'câmeras ok: ' || ((select count(*) from v_kit where prod in ('Camera contexto DVR','Camera Fadiga DVR','Camera frontal (Adas) DVR') and assoc='Extensão cameras MDVR') = 3
                       and (select count(*) from v_kit where prod in ('Camera Contexto DashCAM','Camera Fadiga DashCAM') and assoc='Extensão cameras DashCAM') = 2
                       and (select string_agg(assoc, ',') from v_kit where prod='Camera IP') = 'Cabo rede');
select 'tablets ok: ' || ((select count(*) from v_kit where prod in ('Tablet Samsung','Tablet Multilaser') and grupo='Suporte'
                            and assoc in ('Suporte Tablet','Suporte Tablet Ventosa')) = 4
                       and (select count(*) from v_kit where prod in ('Tablet Samsung','Tablet Multilaser') and grupo='Case'
                            and assoc in ('Case Tablet 4 pinos','Case Tablet 10 pinos','Case Tablet Tipo C')) = 6
                       and (select count(*) from v_kit where prod in ('Tablet Samsung','Tablet Multilaser')) = 10);
select 'plug e carregador seguem a case ok: ' || ((select string_agg(assoc, ',' order by assoc) from v_kit where prod='Case Tablet 4 pinos') = 'Carregador Tablet 4 Vias,Plug Carregador Tablet 4 pinos'
                                 and (select string_agg(assoc, ',' order by assoc) from v_kit where prod='Case Tablet 10 pinos') = 'Carregador Tablet 10 Vias (Roboflex),Plug Carregador Tablet 10 pinos'
                                 and not exists (select 1 from v_kit where prod='Case Tablet Tipo C'));
select (select id from produto where nome='Buzzer') as kbz, (select id from produto where nome='Relé Finder') as krf \gset

\set ON_ERROR_STOP off
\echo '--- operador insere linha em item_associado (deve falhar: RLS)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
insert into item_associado (produto_id, associado_id, quantidade) values (:kbz, :krf, 1);
\echo '--- consulta insere linha em item_associado (deve falhar: RLS)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \gset
insert into item_associado (produto_id, associado_id, quantidade) values (:kbz, :krf, 1);
\set ON_ERROR_STOP on
\echo '--- admin insere, altera opcional/grupo e apaga uma linha de teste; operador e consulta não alteram nem apagam (0 linhas)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
insert into item_associado (produto_id, associado_id, quantidade) values (:kbz, :krf, 1);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
with x as (update item_associado set opcional = true where produto_id = :kbz returning 1) select 'operador alterou ' || count(*) || ' linhas' from x;
with x as (delete from item_associado where produto_id = :kbz returning 1) select 'operador apagou ' || count(*) || ' linhas' from x;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \gset
with x as (update item_associado set grupo = 'X' where produto_id = :kbz returning 1) select 'consulta alterou ' || count(*) || ' linhas' from x;
with x as (delete from item_associado where produto_id = :kbz returning 1) select 'consulta apagou ' || count(*) || ' linhas' from x;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
update item_associado set opcional = true, grupo = 'Teste' where produto_id = :kbz and associado_id = :krf;
select 'admin alterou ok: ' || exists (select 1 from item_associado where produto_id = :kbz and associado_id = :krf and opcional and grupo = 'Teste');
delete from item_associado where produto_id = :kbz and associado_id = :krf;
select 'admin apagou ok: ' || not exists (select 1 from item_associado where produto_id = :kbz);

\echo '--- saída com os periféricos em linhas próprias (módulo + chicote + antenas) baixa cada saldo'
insert into cliente (nome) values ('Cliente Kit');
insert into unidade_cliente (cliente_id, nome) select id, 'Unidade Kit' from cliente where nome = 'Cliente Kit';
select (select id from unidade_cliente where nome='Unidade Kit') as uk, (select id from produto where nome='Módulo FMC 650') as km,
       (select id from produto where nome='Chicote FMC650') as kc, (select id from produto where nome='Antena GPS') as kg,
       (select id from produto where nome='Antena GSM Femea') as kf \gset
create temp table antes_kit as
  select produto_id, coalesce(sum(quantidade), 0) q from saldo
   where local_id = :n23 and reservado_unidade_id is null and condicao = 'novo' and produto_id in (:km, :kc, :kg, :kf) group by 1;
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',:n23,'observacao','carga kits','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:km,'quantidade',5), jsonb_build_object('produto_id',:kc,'quantidade',5),
  jsonb_build_object('produto_id',:kg,'quantidade',5), jsonb_build_object('produto_id',:kf,'quantidade',5)))) is not null;
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','local_id',:n23,'unidade_id',:uk,'modo_envio','correios','finalidade','mobilizacao','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:km,'quantidade',2), jsonb_build_object('produto_id',:kc,'quantidade',2),
  jsonb_build_object('produto_id',:kg,'quantidade',2), jsonb_build_object('produto_id',:kf,'quantidade',2)))) is not null;
select 'saída com kit ok: ' || bool_and(coalesce(d.q,0) - coalesce(a.q,0) = 3)
  from (select unnest(array[:km, :kc, :kg, :kf]) pid) p
  left join antes_kit a on a.produto_id = p.pid
  left join (select produto_id, sum(quantidade) q from saldo where local_id = :n23 and reservado_unidade_id is null and condicao = 'novo'
              group by 1) d on d.produto_id = p.pid;

\echo '--- 26. Solicitações v2: envio de dispositivo e separação para retirada (prazo, SLA, endereço, chip, técnico)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select (select id from produto where nome='Buzzer') as b26, (select id from produto where nome='Módulo FMC 130') as m26,
       to_char(fn_hoje(), 'YYYY-MM-DD') as hoje26, to_char(fn_hoje() - 1, 'YYYY-MM-DD') as ontem26 \gset
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',:n23,'observacao','carga do cenário 26','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:b26,'quantidade',60), jsonb_build_object('produto_id',:m26,'condicao','vivo','quantidade',5)))) is not null;
select 'dias úteis ok: ' || (fn_somar_dias_uteis('2026-11-27', 1) = '2026-11-30' and fn_somar_dias_uteis('2026-11-27', 2) = '2026-12-01'
                             and fn_somar_dias_uteis('2026-11-24', 1) = '2026-11-25');
\set ON_ERROR_STOP off
\echo '--- tipo antigo enviar_cliente (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','enviar_cliente','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- prazo no passado (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'ontem26','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- sem prazo (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- envio sem endereço e sem "Endereço ainda não definido" (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','envio_remetente','Ana','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- módulo sem chip escolhido (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26','itens',jsonb_build_array(jsonb_build_object('produto_id',:m26,'quantidade',1))));
\echo '--- retirada sem técnico (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\set ON_ERROR_STOP on
\echo '--- envio com endereço completo, 20 itens (1 dia útil) com módulo Vivo'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',false,'envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A',
  'envio_numero','10','envio_cidade','Nova Lima','envio_uf','mg','origem_id',:n23,'unidade_id',:uk,'finalidade','mobilizacao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',18), jsonb_build_object('produto_id',:m26,'condicao','vivo','quantidade',2)))) as e26 \gset
\echo '--- envio com "Endereço ainda não definido", 21 itens (2 dias úteis)'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',21)))) as e26b \gset
select 'SLA 20: ' || (sla_dias = 1 and sla_data = fn_somar_dias_uteis(fn_hoje(), 1)) || ' uf=' || envio_uf from solicitacao where id = :e26;
select 'SLA 21: ' || (sla_dias = 2 and sla_data = fn_somar_dias_uteis(fn_hoje(), 2)) || ' indefinido=' || endereco_indefinido from solicitacao where id = :e26b;
select 'chip gravado: ' || (select condicao from solicitacao_item where solicitacao_id = :e26 and produto_id = :m26);
select sum(quantidade) as vivo_antes26 from saldo where local_id = :n23 and produto_id = :m26 and condicao = 'vivo' and reservado_unidade_id is null \gset
select aceitar_solicitacao(:e26);
select t_encerrar_envio(:e26, jsonb_build_object('modo_envio','correios','codigo_rastreio','BR1')) is not null;
select 'baixou do Vivo: ' || (:vivo_antes26 - (select sum(quantidade) from saldo where local_id = :n23 and produto_id = :m26 and condicao = 'vivo' and reservado_unidade_id is null) = 2);
select cancelar_solicitacao(:e26b);

\echo '--- separação para retirada: técnico cadastrado (vai para o carro) e sem cadastro (sai para o cliente)'
select coalesce(sum(quantidade), 0) as ze_antes26 from saldo where local_id = :zel23 and produto_id = :b26 \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','retirada_tecnico_id',:ze23,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',3)))) as r26 \gset
select aceitar_solicitacao(:r26);
select t_atender_retirada(:r26, '{}'::jsonb) as rm26 \gset
select 'retirada cadastrado: ' || m.tipo || '/' || m.status || ' modo=' || m.modo_envio || ' Ze +' ||
       ((select sum(quantidade) from saldo where local_id = :zel23 and produto_id = :b26) - :ze_antes26)
  from movimentacao m where m.id = :rm26;
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','retirada_tecnico_nome','João Avulso','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',2)))) as r26b \gset
select aceitar_solicitacao(:r26b);
select t_atender_retirada(:r26b, '{}'::jsonb) as rm26b \gset
select 'retirada sem cadastro: ' || m.tipo || ' modo=' || m.modo_envio || ' nome gravado=' || (m.observacao like 'Retirado por: João Avulso%')
       || ' na solicitação=' || (select retirada_tecnico_nome from solicitacao where id = :r26b)
  from movimentacao m where m.id = :rm26b;
select 'tablets com escolha obrigatória: ' || (select string_agg(nome, ',' order by nome) from produto where kit_escolha_obrigatoria);

\echo '--- 27. Solicitação com item sem estoque: em compra até o saldo chegar'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
insert into produto (nome) values ('Item Compra 27');
select (select id from produto where nome='Item Compra 27') as ic27 \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:ic27,'quantidade',4), jsonb_build_object('produto_id',:b26,'quantidade',1)))) as c27 \gset
select 'criada em compra: ' || em_compra_na_criacao from solicitacao where id = :c27;
select 'view: ' || situacao || ' em_compra=' || em_compra || ' pode_aceitar=' || pode_aceitar || ' falta=' || (itens_faltando->0->>'nome') || ':' || (itens_faltando->0->>'falta')
       || ' linhas=' || jsonb_array_length(itens_faltando) from solicitacao_acoes where id = :c27;
\set ON_ERROR_STOP off
\echo '--- agendamento aceita sem saldo (deve falhar; operador, líder e admin podem, cenário 34)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select aceitar_solicitacao(:c27);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\set ON_ERROR_STOP on
\echo '--- entrada de 4 do item: sai de em compra sozinha, aceita e atende'
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',:n23,'numero_nf','NF27','itens',jsonb_build_array(jsonb_build_object('produto_id',:ic27,'quantidade',4)))) is not null;
select 'depois da entrada: ' || situacao || ' em_compra=' || em_compra || ' pode_aceitar=' || pode_aceitar || ' faltando=' || itens_faltando from solicitacao_acoes where id = :c27;
select aceitar_solicitacao(:c27);
select t_encerrar_envio(:c27, jsonb_build_object('modo_envio','correios','codigo_rastreio','BR-T','envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null;
select 'atendida: ' || status || ' saldo item=' || coalesce((select sum(quantidade) from saldo where local_id = :n23 and produto_id = :ic27), 0) from solicitacao where id = :c27;
\echo '--- com saldo desde o início: segue como hoje'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as c27b \gset
select 'com saldo: criada em compra=' || em_compra_na_criacao || ' situacao=' || (select situacao from solicitacao_acoes where id = :c27b) from solicitacao where id = :c27b;
select aceitar_solicitacao(:c27b);
select t_encerrar_envio(:c27b, jsonb_build_object('modo_envio','correios','codigo_rastreio','BR-T','envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null;

\echo '--- 28. Responsável da solicitação'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as c28 \gset
select aceitar_solicitacao(:c28);
select 'aceitar define o responsável: ' || (responsavel_id = '00000000-0000-0000-0000-00000000000a') || ' nome ok=' || (responsavel_nome is not null)
  from solicitacao_acoes where id = :c28;
select definir_responsavel(:c28, '00000000-0000-0000-0000-0000000000b1');
select 'admin troca: ' || (responsavel_id = '00000000-0000-0000-0000-0000000000b1') from solicitacao_acoes where id = :c28;
select 'auditoria: ' || count(*) from auditoria where tabela = 'solicitacao' and registro_id = :'c28' and acao = 'RESPONSAVEL';
\set ON_ERROR_STOP off
\echo '--- técnico como responsável (deve falhar)'
select definir_responsavel(:c28, '00000000-0000-0000-0000-0000000000c1');
\set ON_ERROR_STOP on
\echo '--- operador troca o responsável (ok desde o ajustes 7)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select definir_responsavel(:c28, '00000000-0000-0000-0000-00000000000a');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'operador trocou para o admin: ' || (responsavel_id = '00000000-0000-0000-0000-00000000000a') from solicitacao where id = :c28;
select cancelar_solicitacao(:c28);

\echo '--- 29. Finalizado por / cancelado por; RPCs de transferência negadas'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as f29 \gset
select aceitar_solicitacao(:f29);
select t_encerrar_envio(:f29, jsonb_build_object('modo_envio','correios','codigo_rastreio','BR-T','envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null;
select 'finalizado por: ' || (finalizado_por = '00000000-0000-0000-0000-00000000000a') || ' nome=' || (finalizado_por_nome is not null)
       || ' em=' || (finalizado_em is not null) || ' difere do responsável=' || (finalizado_por <> responsavel_id)
       || ' mov=' || (movimentacao_id is not null) from solicitacao_acoes where id = :f29;
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as g29 \gset
select cancelar_solicitacao(:g29);
select 'cancelado por: ' || (cancelado_por = '00000000-0000-0000-0000-00000000000a') || ' nome=' || (cancelado_por_nome is not null)
       || ' em=' || (cancelado_em is not null) || ' finalizado vazio=' || (finalizado_por is null) from solicitacao_acoes where id = :g29;
\set ON_ERROR_STOP off
\echo '--- criar_pedido_transferencia pelo app (deve falhar: sem permissão)'
select criar_pedido_transferencia(jsonb_build_object('origem_id',:n23,'destino_id',:s23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- registrar_transferencia pelo app (deve falhar: sem permissão)'
select registrar_transferencia(jsonb_build_object('origem_id',:n23,'destino_id',:s23,'modo_envio','correios','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- criar_solicitacao tipo transferencia (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','transferencia','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\set ON_ERROR_STOP on

\echo '--- 30. Linha do tempo da operação: aberta, aceita por A (Op NL), responsável trocado para B (Op SBC), finalizada por C (admin)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as t30 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:t30);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select definir_responsavel(:t30, '00000000-0000-0000-0000-0000000000b2');
select definir_responsavel(:t30, '00000000-0000-0000-0000-00000000000a');  -- admin assume para encerrar (ajustes 7)
select t_encerrar_envio(:t30, jsonb_build_object('modo_envio','correios','codigo_rastreio','BR-T','envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null;
select 'eventos: ' || string_agg(evento || '/' || coalesce(usuario_nome, '-'), ', ' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :t30;
select 'troca: ' || detalhe from operacao_linha_tempo where solicitacao_id = :t30 and evento = 'responsavel_trocado';
select 'finalizada: ' || detalhe from operacao_linha_tempo where solicitacao_id = :t30 and evento = 'finalizada';
select 'movimento: ' || detalhe || ' itens=' || jsonb_array_length(itens) || ' destino=' || destino_nome from operacao_linha_tempo where solicitacao_id = :t30 and evento = 'movimento';
select 'aceite na view: ' || (aceito_por_nome = 'Op NL') || ' sla=' || (sla_data is not null) from solicitacao_acoes where id = :t30;
\echo '--- cancelada gera cancelada; movimento avulso aparece sem solicitação'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as t30b \gset
select cancelar_solicitacao(:t30b);
select 'cancelada: ' || string_agg(evento, ',' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :t30b;
select registrar_movimentacao(jsonb_build_object('tipo','AJUSTE','local_id',:n23,'observacao','avulso 30','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as av30 \gset
select 'avulso: ' || evento || ' sol=' || coalesce(solicitacao_id::text, 'nula') || ' ' || detalhe || ' por ' || usuario_nome from operacao_linha_tempo where movimentacao_id = :av30;

\echo '--- 31. Ajustes 5: modo de envio, encerrar envio com rastreio e endereço'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\set ON_ERROR_STOP off
\echo '--- devolução com modo retirada (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','DEVOLUCAO_CLIENTE','modo_envio','retirada','local_id',:n23,'unidade_id',:uk,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- saída com modo transportadora (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','transportadora','local_id',:n23,'unidade_id',:uk,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\set ON_ERROR_STOP on
select 'devolução retirada pelo técnico ok: ' || (registrar_movimentacao(jsonb_build_object('tipo','DEVOLUCAO_CLIENTE','modo_envio','tecnico','tecnico_id',:ze23,'local_id',:n23,'unidade_id',:uk,
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) is not null);
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as a31 \gset
select aceitar_solicitacao(:a31);
\set ON_ERROR_STOP off
\echo '--- encerrar envio sem rastreio (deve falhar)'
select t_encerrar_envio(:a31, jsonb_build_object('envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG'));
\echo '--- encerrar envio com endereço indefinido e sem endereço (deve falhar)'
select t_encerrar_envio(:a31, jsonb_build_object('codigo_rastreio','BR31'));
\echo '--- encerrar envio com endereço incompleto (deve falhar)'
select t_encerrar_envio(:a31, jsonb_build_object('codigo_rastreio','BR31','envio_remetente','Ana','envio_cep','34000-000'));
\set ON_ERROR_STOP on
select 'ainda indefinido e aberta: ' || (endereco_indefinido and status::text = 'em_producao') from solicitacao where id = :a31;
\echo '--- encerrar envio com rastreio e endereço (ok)'
select t_encerrar_envio(:a31, jsonb_build_object('codigo_rastreio','BR31','envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','mg')) as am31 \gset
select 'envio encerrado: ' || s.status || ' endereço gravado=' || (not s.endereco_indefinido and s.envio_uf = 'MG') || ' rastreio=' || m.codigo_rastreio || ' modo=' || m.modo_envio
       || ' view=' || (select codigo_rastreio from solicitacao_acoes where id = :a31)
       || ' trajeto=' || (select codigo_rastreio from operacao_linha_tempo where movimentacao_id = :am31)
  from solicitacao s join movimentacao m on m.id = s.movimentacao_id where s.id = :a31;
select 'SBC ativo: ' || ativo from local where nome like 'São%';

\echo '--- 32. Ajustes 6: técnico não cadastrado e cliente avulso'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\set ON_ERROR_STOP off
\echo '--- saída retirada pelo técnico sem técnico e sem a flag (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','tecnico','local_id',:n23,'unidade_id',:uk,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- saída sem cliente e sem cliente avulso (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','local_id',:n23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- envio para estoque técnico com técnico não cadastrado (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','ENVIO_TECNICO','modo_envio','tecnico','tecnico_nao_cadastrado',true,'local_id',:n23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- separação sem técnico e sem a flag (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- solicitação sem cliente e sem avulso (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'finalidade','manutencao','prazo',:'hoje26','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- devolução "Dedicado para" de cliente avulso (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','DEVOLUCAO_CLIENTE','modo_envio','correios','cliente_avulso','Fulano Ltda','local_id',:n23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1,'reservar_para_unidade_id',:uk))));
\echo '--- saída de item dedicado para cliente avulso (deve falhar)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','cliente_avulso','Fulano Ltda','local_id',:n23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1,'reservado_unidade_id',:uk))));
\set ON_ERROR_STOP on
\echo '--- saída e devolução retirada pelo técnico não cadastrado, sem nome (ok)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','tecnico','tecnico_nao_cadastrado',true,'local_id',:n23,'unidade_id',:uk,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as s32 \gset
select registrar_movimentacao(jsonb_build_object('tipo','DEVOLUCAO_CLIENTE','modo_envio','tecnico','tecnico_nao_cadastrado',true,'tecnico_nome','Zé de Fora','local_id',:n23,'unidade_id',:uk,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as d32 \gset
select 'técnico não cadastrado: ' || string_agg(modo_envio || '/' || tecnico_nao_cadastrado || '/' || coalesce(tecnico_nome, 'sem nome') || '/' || coalesce(tecnico_id::text, 'sem id'), ' | ' order by id)
  from movimentacao where id in (:s32, :d32);
\echo '--- saída para cliente avulso (ok)'
select registrar_movimentacao(jsonb_build_object('tipo','SAIDA_CLIENTE','modo_envio','correios','cliente_avulso','Fulano Ltda','local_id',:n23,'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as av32 \gset
select 'saída avulso: unidade=' || coalesce(unidade_id::text, 'nula') || ' cliente=' || cliente_avulso || ' trajeto=' || (select destino_nome from operacao_linha_tempo where movimentacao_id = :av32)
  from movimentacao where id = :av32;
\echo '--- separação para cliente avulso e técnico não cadastrado sem nome: criar, aceitar e encerrar'
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','tecnico_nao_cadastrado',true,'cliente_avulso','Beltrano SA','origem_id',:n23,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as r32 \gset
select aceitar_solicitacao(:r32);
select t_atender_retirada(:r32, '{}'::jsonb) as rm32 \gset
select 'separação avulso: ' || s.status || ' view=' || (select cliente_avulso || '/' || tecnico_nao_cadastrado from solicitacao_acoes where id = :r32)
       || ' mov=' || m.modo_envio || '/' || m.tecnico_nao_cadastrado || '/' || m.cliente_avulso || ' obs=' || split_part(m.observacao, E'\n', 1)
  from solicitacao s join movimentacao m on m.id = s.movimentacao_id where s.id = :r32;
\echo '--- envio de dispositivo para cliente avulso: criar, aceitar e encerrar'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'cliente_avulso','Ciclano ME','origem_id',:n23,'finalidade','mobilizacao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as e32 \gset
select aceitar_solicitacao(:e32);
select t_encerrar_envio(:e32, jsonb_build_object('codigo_rastreio','BR32','envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null;
select 'envio avulso: ' || s.status || ' mov cliente=' || m.cliente_avulso || ' rastreio=' || m.codigo_rastreio
  from solicitacao s join movimentacao m on m.id = s.movimentacao_id where s.id = :e32;

\echo '--- 33. Estoque automático do usuário (1 estoque ativo = recebe; 2+ = não recebe)'
reset role;
update local set ativo = (nome = 'Nova Lima') where tipo = 'estoque';
insert into auth.users (id,email,raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000f1','novo1@x','{"nome":"Op Novo 1"}');
update usuario set ativo=true, perfil='operador' where email='novo1@x';
select 'operador novo com 1 estoque: ' || coalesce((select string_agg(l.nome, ',') from usuario_local ul join local l on l.id = ul.local_id
  where ul.usuario_id = '00000000-0000-0000-0000-0000000000f1'), 'nenhum');
update local set ativo = true where nome like 'São%';
insert into auth.users (id,email,raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000f2','novo2@x','{"nome":"Op Novo 2"}');
update usuario set ativo=true, perfil='operador' where email='novo2@x';
select 'operador novo com 2 estoques: ' || coalesce((select string_agg(l.nome, ',') from usuario_local ul join local l on l.id = ul.local_id
  where ul.usuario_id = '00000000-0000-0000-0000-0000000000f2'), 'nenhum');

\echo '--- 34. Ajustes 7: só o responsável encerra, admin e operador trocam o responsável, admin aceita em compra'
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as r34 \gset
select aceitar_solicitacao(:r34);
\set ON_ERROR_STOP off
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\echo '--- operador que não é o responsável encerra (deve falhar)'
select t_encerrar_envio(:r34, jsonb_build_object('codigo_rastreio','BR34','envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG'));
\echo '--- responsável consulta (deve falhar)'
select definir_responsavel(:r34, '00000000-0000-0000-0000-0000000000d1');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\echo '--- agendamento troca o responsável (deve falhar)'
select definir_responsavel(:r34, '00000000-0000-0000-0000-0000000000e1');
\set ON_ERROR_STOP on
\echo '--- operador assume e encerra (ok)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'antes de assumir: pode_atender=' || pode_atender || ' sou=' || sou_responsavel || ' pode_trocar=' || pode_trocar_responsavel from solicitacao_acoes where id = :r34;
select definir_responsavel(:r34, '00000000-0000-0000-0000-0000000000b1');
select 'depois de assumir: pode_atender=' || pode_atender || ' sou=' || sou_responsavel from solicitacao_acoes where id = :r34;
select t_encerrar_envio(:r34, jsonb_build_object('codigo_rastreio','BR34','envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null as encerrou;
select 'troca no trajeto: ' || detalhe || ' por ' || usuario_nome from operacao_linha_tempo where solicitacao_id = :r34 and evento = 'responsavel_trocado';
\echo '--- sem responsável: quem encerra vira o responsável'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as v34 \gset
select aceitar_solicitacao(:v34);
reset role;
update solicitacao set responsavel_id = null where id = :v34;
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select t_encerrar_envio(:v34, jsonb_build_object('codigo_rastreio','BR34b','envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null as encerrou;
select 'sem responsável encerrada por Op NL: ' || status || ' responsável=' || fn_nome_usuario(responsavel_id) from solicitacao where id = :v34;
\echo '--- em compra: operador aceita (ok, ajustes 12)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',99999)))) as c34 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'operador vê pode_aceitar em compra: ' || pode_aceitar || ' situacao=' || situacao from solicitacao_acoes where id = :c34;
select aceitar_solicitacao(:c34);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'aceita em compra: ' || status || ' flag=' || aceita_em_compra || ' auditoria=' || (select count(*) from auditoria where tabela='solicitacao' and registro_id = :c34::text and acao = 'ACEITA_EM_COMPRA')
       || ' trajeto=' || (select detalhe from operacao_linha_tempo where solicitacao_id = :c34 and evento = 'aceita')
  from solicitacao where id = :c34;

\echo '--- 35. Senha temporária definida pelo admin + troca obrigatória'
set role authenticated;
\set ON_ERROR_STOP off
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\echo '--- operador define senha temporária (deve falhar)'
select definir_senha_temporaria('00000000-0000-0000-0000-0000000000b2', 'Temp1234');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\echo '--- senha curta (deve falhar)'
select definir_senha_temporaria('00000000-0000-0000-0000-0000000000b1', 'abc');
\echo '--- admin em si mesmo (deve falhar)'
select definir_senha_temporaria('00000000-0000-0000-0000-00000000000a', 'Temp1234');
\set ON_ERROR_STOP on
\echo '--- admin define a senha do Op NL (ok)'
select definir_senha_temporaria('00000000-0000-0000-0000-0000000000b1', 'Temp1234');
reset role;
select 'senha gravada: ' || (encrypted_password = extensions.crypt('Temp1234', encrypted_password)) || ' flag=' || (select deve_trocar_senha from usuario where id = u.id)
  from auth.users u where id = '00000000-0000-0000-0000-0000000000b1';
select 'auditoria: ' || count(*) || ' sem a senha=' || bool_and(coalesce(antes::text, '') || coalesce(depois::text, '') not like '%Temp1234%')
  from auditoria where acao = 'SENHA_TEMPORARIA';
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'antes da troca: ' || deve_trocar_senha from minha_visualizacao;
select senha_trocada();
select 'depois da troca: ' || deve_trocar_senha from minha_visualizacao;

\echo '--- 36. Ajustes 8: cancelar, líder de estoque, aguardando NF, concluir envio, dados da DC'
reset role;
insert into auth.users (id,email,raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000f3','maurer@x','{"nome":"Maurer Teste"}');
update usuario set ativo=true, perfil='lider_estoque' where email='maurer@x';
insert into usuario_local select '00000000-0000-0000-0000-0000000000f3', id from local where nome='Nova Lima' on conflict do nothing;
update empresa_config set nome='Gauss', cidade='Nova Lima' where id = 1;
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select 'líder: perfil na tela=' || perfil || ' perfil das regras=' || fn_perfil() from minha_visualizacao;

\echo '--- cancelar: só o responsável ou o admin'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as k36 \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as k36b \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:k36);
select aceitar_solicitacao(:k36b);
\set ON_ERROR_STOP off
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
\echo '--- outro operador cancela (deve falhar)'
select cancelar_solicitacao(:k36);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\echo '--- agendamento cancela (deve falhar)'
select cancelar_solicitacao(:k36);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select cancelar_solicitacao(:k36);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select cancelar_solicitacao(:k36b);
select 'canceladas pelo responsável e pelo admin: ' || string_agg(status::text, ',' order by id) from solicitacao where id in (:k36, :k36b);

\echo '--- envio: separação concluída (responsável) e concluir envio (líder)'
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'destinatario_documento','12.345.678/0001-90',
  'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as n36 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:n36);
reset role;
select coalesce(sum(quantidade), 0) as sb36 from saldo where local_id = :n23 and produto_id = :b26 \gset
set role authenticated;
\set ON_ERROR_STOP off
\echo '--- atender em envio (deve falhar)'
select atender_solicitacao(:n36, jsonb_build_object('codigo_rastreio','BR36'));
\echo '--- quem não é responsável conclui a separação (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select concluir_separacao(:n36);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :n36;  -- checklist
select concluir_separacao(:n36);
select 'separação concluída: ' || situacao || ' por=' || separado_por_nome || ' pode_concluir_envio(operador)=' || pode_concluir_envio
       || ' sla_cumprido=' || coalesce(sla_cumprido::text, 'nulo') || ' doc=' || destinatario_documento || ' pode_editar_envio=' || pode_editar_envio
  from solicitacao_acoes where id = :n36;
\set ON_ERROR_STOP off
\echo '--- operador conclui o envio (deve falhar)'
select concluir_envio(:n36, '123', 'solicitacao/' || :n36 || '/nf.pdf', 'BR36');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\echo '--- agendamento edita os dados de envio (deve falhar)'
select atualizar_dados_envio(:n36, '{"envio_cep":"1"}'::jsonb);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
\echo '--- líder conclui sem a NF anexada (deve falhar)'
select concluir_envio(:n36, '123', 'solicitacao/' || :n36 || '/nf.pdf', 'BR36');
\echo '--- líder conclui sem número da NF (deve falhar)'
select concluir_envio(:n36, '', 'solicitacao/' || :n36 || '/nf.pdf', 'BR36');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\echo '--- operador anexa NF no storage (deve falhar)'
insert into storage.objects (bucket_id, name) values ('notas-fiscais', 'solicitacao/' || :n36 || '/x.pdf');
\set ON_ERROR_STOP on
\echo '--- líder (responsável desde a separação concluída, ajustes 9) edita os dados de envio, anexa e conclui (ok)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select atualizar_dados_envio(:n36, jsonb_build_object('envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1',
  'envio_cidade','Nova Lima','envio_uf','mg','destinatario_documento','123.456.789-00'));
insert into storage.objects (bucket_id, name) values ('notas-fiscais', 'solicitacao/' || :n36 || '/nf.pdf');
select concluir_envio(:n36, '123', 'solicitacao/' || :n36 || '/nf.pdf', 'BR36') as nm36 \gset
select concluir_transporte(:n36);
reset role;
select 'envio concluído: ' || s.status || ' nf=' || s.nf_numero || ' mov nf=' || m.numero_nf || ' arquivo=' || (m.nf_arquivo = s.nf_arquivo)
       || ' rastreio=' || m.codigo_rastreio || ' uf=' || s.envio_uf || ' doc=' || s.destinatario_documento
       || ' saldo -' || (:sb36 - (select coalesce(sum(quantidade), 0) from saldo where local_id = :n23 and produto_id = :b26))
  from solicitacao s join movimentacao m on m.id = s.movimentacao_id where s.id = :n36;
set role authenticated;
select 'trajeto: ' || string_agg(evento, ',' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :n36;
select 'evento NF: ' || detalhe || ' arquivo=' || (nf_arquivo is not null) from operacao_linha_tempo where solicitacao_id = :n36 and evento = 'envio_concluido';

\echo '--- separação para retirada continua igual (ok)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','tecnico_nao_cadastrado',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as w36 \gset
select aceitar_solicitacao(:w36);
select t_atender_retirada(:w36, '{}'::jsonb) is not null as retirada_ok;
select 'retirada: ' || status || ' sla_cumprido=' || coalesce((select sla_cumprido::text from solicitacao_acoes where id = :w36), 'nulo') from solicitacao where id = :w36;

\echo '--- empresa_config: operador não edita, admin edita; valor e peso do item'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
update empresa_config set nome = 'Hack' where id = 1;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
update empresa_config set cnpj = '00.000.000/0001-00' where id = 1;
update produto set valor_unitario = 150.50, peso_kg = 0.250 where id = :b26;
select 'empresa: ' || nome || ' cnpj=' || cnpj || ' item=' || (select valor_unitario || '/' || peso_kg from produto where id = :b26) from empresa_config;

\echo '--- 37. Checklist de separação por item'
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1), jsonb_build_object('produto_id',:m26,'quantidade',1,'condicao','vivo')))) as x37 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:x37);
select min(id) as i37a, max(id) as i37b from solicitacao_item where solicitacao_id = :x37 \gset
\set ON_ERROR_STOP off
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
\echo '--- quem não é responsável marca (deve falhar)'
select marcar_item_separado(:i37a, true);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\echo '--- concluir com item faltando (deve falhar)'
select marcar_item_separado(:i37a, true);
select concluir_separacao(:x37);
\set ON_ERROR_STOP on
select 'checklist: ' || itens_separados || '/' || itens_total || ' marcado por=' || (select fn_nome_usuario(separado_por) || ' em=' || (separado_em is not null) from solicitacao_item where id = :i37a)
  from solicitacao_acoes where id = :x37;
select marcar_item_separado(:i37b, true);
select marcar_item_separado(:i37b, false);
select 'desmarcado: ' || (not separado and separado_por is null and separado_em is null) from solicitacao_item where id = :i37b;
select marcar_item_separado(:i37b, true);
select concluir_separacao(:x37);
select 'todos marcados: ' || situacao || ' ' || itens_separados || '/' || itens_total from solicitacao_acoes where id = :x37;
\set ON_ERROR_STOP off
\echo '--- marcar fora de em produção (deve falhar)'
select marcar_item_separado(:i37b, false);
\echo '--- retirada com item não marcado (deve falhar)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','tecnico_nao_cadastrado',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as y37 \gset
select aceitar_solicitacao(:y37);
select atender_solicitacao(:y37, '{}'::jsonb);
\set ON_ERROR_STOP on
select 'retirada com todos marcados: ' || (t_atender_retirada(:y37, '{}'::jsonb) is not null);

\echo '--- 38. Ajustes 9: líder assume na etapa final, voltar etapa, aguardando retirada e confirmar retirada'
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as v38 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:v38);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :v38;
select concluir_separacao(:v38);
select 'envio separado: ' || situacao || ' responsável=' || responsavel_nome || ' separado por=' || separado_por_nome from solicitacao_acoes where id = :v38;
select 'trajeto troca: ' || detalhe from operacao_linha_tempo where solicitacao_id = :v38 and evento = 'responsavel_trocado';
\set ON_ERROR_STOP off
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
\echo '--- operador que não é o responsável volta a etapa (deve falhar)'
select voltar_etapa(:v38);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select 'líder pode voltar: ' || pode_voltar from solicitacao_acoes where id = :v38;
select voltar_etapa(:v38, 'NF errada');
select 'voltou: ' || s.status || ' responsável=' || fn_nome_usuario(s.responsavel_id) || ' separado_em nulo=' || (s.separado_em is null)
       || ' checklist=' || (select itens_separados || '/' || itens_total from solicitacao_acoes where id = :v38)
  from solicitacao s where s.id = :v38;
select 'trajeto voltou: ' || detalhe from operacao_linha_tempo where solicitacao_id = :v38 and evento = 'voltou_etapa';
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select voltar_etapa(:v38);
select 'voltou para aberta: ' || s.status || ' responsável nulo=' || (s.responsavel_id is null) || ' aceite nulo=' || (s.aceito_em is null)
       || ' checklist=' || (select itens_separados || '/' || itens_total from solicitacao_acoes where id = :v38)
  from solicitacao s where s.id = :v38;

\echo '--- retirada: separação concluída -> aguardando retirada -> líder confirma (técnico corrigido para Ze PJ)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','tecnico_nao_cadastrado',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as w38 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:w38);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :w38;
select concluir_separacao(:w38);
reset role;
-- tabela base: a view saldo filtra pelo usuário
select coalesce(sum(delta), 0) as ze38 from efeito_estoque where local_id = :zel23 and produto_id = :b26 \gset
set role authenticated;
select 'retirada separada: ' || situacao || ' responsável=' || responsavel_nome || ' pode_confirmar(Op NL)=' || pode_confirmar_retirada from solicitacao_acoes where id = :w38;
\set ON_ERROR_STOP off
\echo '--- operador confirma a retirada (deve falhar)'
select confirmar_retirada(:w38);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select confirmar_retirada(:w38, :ze23) as wm38 \gset
reset role;
select 'retirada confirmada: ' || s.status || ' mov=' || m.tipo || ' Ze +' || ((select coalesce(sum(delta), 0) from efeito_estoque where local_id = :zel23 and produto_id = :b26) - :ze38)
  from solicitacao s join movimentacao m on m.id = s.movimentacao_id where s.id = :w38;
set role authenticated;
select 'trajeto retirada: ' || string_agg(evento, ',' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :w38;
select 'evento: ' || detalhe from operacao_linha_tempo where solicitacao_id = :w38 and evento = 'retirada_confirmada';
\set ON_ERROR_STOP off
\echo '--- atendida volta a etapa (deve falhar)'
select voltar_etapa(:w38);
\set ON_ERROR_STOP on

\echo '--- 39. Ajustes 10: NF solicitada em Aguardando NF; responsável líder em Aguardando NF'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as v39 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:v39);
\set ON_ERROR_STOP off
\echo '--- marcar NF solicitada fora de aguardando_nf (deve falhar)'
select marcar_nf_solicitada(:v39, true);
\set ON_ERROR_STOP on
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :v39;
select concluir_separacao(:v39);
\set ON_ERROR_STOP off
\echo '--- operador não responsável marca NF solicitada (deve falhar)'
select marcar_nf_solicitada(:v39, true);
\echo '--- operador comum como responsável em aguardando_nf (deve falhar)'
select definir_responsavel(:v39, '00000000-0000-0000-0000-0000000000b1');
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select 'antes: nf_solicitada=' || nf_solicitada || ' pode_marcar(líder)=' || pode_marcar_nf_solicitada from solicitacao_acoes where id = :v39;
select marcar_nf_solicitada(:v39, true);
select 'marcada: ' || nf_solicitada || ' por=' || nf_solicitada_por_nome || ' em=' || (nf_solicitada_em is not null) from solicitacao_acoes where id = :v39;
select marcar_nf_solicitada(:v39, false);
select 'desmarcada: ' || nf_solicitada || ' por=' || coalesce(nf_solicitada_por_nome, '-') || ' em=' || (nf_solicitada_em is not null) from solicitacao_acoes where id = :v39;
select marcar_nf_solicitada(:v39, true);
select 'trajeto NF: ' || string_agg(detalhe, ' | ' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :v39 and evento = 'nf_solicitada';
select voltar_etapa(:v39, 'teste');
select 'voltou: ' || s.status || ' nf_solicitada=' || s.nf_solicitada || ' por=' || coalesce(s.nf_solicitada_por::text, '-') || ' em=' || coalesce(s.nf_solicitada_em::text, '-') from solicitacao s where id = :v39;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select concluir_separacao(:v39);
select 'reavançou: ' || situacao || ' responsável=' || responsavel_nome || ' nf_solicitada=' || nf_solicitada from solicitacao_acoes where id = :v39;

\echo '--- 40. Ajustes 11: encerrar parcialmente (envio e retirada), retomar restante, cancelar o restante'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1), jsonb_build_object('produto_id',:cr23,'quantidade',1),
                            jsonb_build_object('produto_id',:m26,'condicao','vivo','quantidade',1)))) as v40 \gset
select (select id from solicitacao_item where solicitacao_id = :v40 and produto_id = :b26) as i40b,
       (select id from solicitacao_item where solicitacao_id = :v40 and produto_id = :cr23) as i40c,
       (select id from solicitacao_item where solicitacao_id = :v40 and produto_id = :m26) as i40m \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:v40);
\set ON_ERROR_STOP off
\echo '--- parcial com nada marcado (deve falhar)'
select concluir_separacao_parcial(:v40);
\set ON_ERROR_STOP on
select marcar_item_separado(:i40b, true), marcar_item_separado(:i40c, true), marcar_item_separado(:i40m, true);
\set ON_ERROR_STOP off
\echo '--- parcial com tudo marcado (deve falhar)'
select concluir_separacao_parcial(:v40);
\set ON_ERROR_STOP on
select marcar_item_separado(:i40c, false);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\set ON_ERROR_STOP off
\echo '--- quem não é o responsável conclui parcial (admin, deve falhar)'
select concluir_separacao_parcial(:v40);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select concluir_separacao_parcial(:v40, 'cabo em falta');
select 'parcial: ' || situacao || ' parcial=' || parcial || ' responsável=' || responsavel_nome || ' separados=' || itens_separados || '/' || itens_total
  from solicitacao_acoes where id = :v40;
reset role;
select (select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :b26) as b40,
       (select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :cr23) as c40,
       (select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :m26) as m40 \gset
insert into storage.objects (bucket_id, name) values ('notas-fiscais', 'solicitacao/' || :v40 || '/nf1.pdf'), ('notas-fiscais', 'solicitacao/' || :v40 || '/nf2.pdf');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select concluir_envio(:v40, 'NF-40A', 'solicitacao/' || :v40 || '/nf1.pdf', 'BR40A',
  jsonb_build_object('envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null;
select concluir_transporte(:v40);
reset role;
select 'entrega 1: ' || s.status || ' Buzzer ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :b26) - :b40)
    || ' Cabo ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :cr23) - :c40)
    || ' FMC ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :m26) - :m40)
  from solicitacao s where s.id = :v40;
set role authenticated;
select 'encerrada parcial: ' || situacao || ' atendidos=' || itens_atendidos || '/' || itens_total || ' pode_retomar(líder)=' || pode_retomar_restante
  from solicitacao_acoes where id = :v40;
\set ON_ERROR_STOP off
\echo '--- voltar etapa de encerrada_parcial (deve falhar)'
select voltar_etapa(:v40);
\set ON_ERROR_STOP on
select retomar_restante(:v40);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'retomada: ' || situacao || ' responsável=' || responsavel_nome || ' separados=' || itens_separados || ' atendidos=' || itens_atendidos
  from solicitacao_acoes where id = :v40;
\set ON_ERROR_STOP off
\echo '--- marcar linha já entregue (deve falhar)'
select marcar_item_separado(:i40b, false);
\set ON_ERROR_STOP on
select marcar_item_separado(:i40c, true);
select concluir_separacao(:v40);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select concluir_envio(:v40, 'NF-40B', 'solicitacao/' || :v40 || '/nf2.pdf', 'BR40B') is not null;
select concluir_transporte(:v40);
reset role;
select 'entrega 2: ' || s.status || ' Buzzer ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :b26) - :b40)
    || ' Cabo ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :cr23) - :c40)
    || ' FMC ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :m26) - :m40)
    || ' entregas=' || (select count(*) from solicitacao_entrega e where e.solicitacao_id = s.id)
  from solicitacao s where s.id = :v40;
set role authenticated;
select 'trajeto: ' || string_agg(evento, ',' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :v40;
select 'evento: ' || detalhe from operacao_linha_tempo where solicitacao_id = :v40 and evento in ('separacao_parcial','entrega_parcial','restante_retomado') order by quando;

\echo '--- retirada parcial e cancelamento do restante'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','tecnico_nao_cadastrado',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1), jsonb_build_object('produto_id',:cr23,'quantidade',1)))) as w40 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:w40);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :w40 and i.produto_id = :b26;
select concluir_separacao_parcial(:w40);
reset role;
select (select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :b26) as bw40,
       (select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :cr23) as cw40 \gset
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select confirmar_retirada(:w40) is not null;
reset role;
select 'retirada parcial: ' || s.status || ' Buzzer ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :b26) - :bw40)
    || ' Cabo ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :cr23) - :cw40)
  from solicitacao s where s.id = :w40;
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select cancelar_solicitacao(:w40);
reset role;
select 'cancelada: ' || s.status || ' Buzzer ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :b26) - :bw40)
  from solicitacao s where s.id = :w40;
set role authenticated;

\echo '--- 41. Ajustes 12: tipo Separação (Separados e definir destino), perfil ServiceDesk'
reset role;
insert into auth.users (id,email,raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000f4','sd@x','{"nome":"SD Teste"}');
update usuario set ativo=true, perfil='servicedesk' where email='sd@x';
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f4',false) \gset
select 'servicedesk: perfil regras=' || fn_perfil()::text || ' efetivo=' || fn_perfil_efetivo()::text;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select definir_visualizacao(jsonb_build_object('perfil','servicedesk','local_id',:n23));
select 'ver como: ' || perfil from minha_visualizacao;
select definir_visualizacao(jsonb_build_object('perfil','admin'));

\echo '--- Separação -> retirada'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as a41 \gset
select 'criada: ' || tipo || ' ' || fn_rotulo_tipo_solicitacao(tipo) || ' origem_separacao=' || origem_separacao
       || ' endereço=' || coalesce(envio_cep, '-') || ' técnico=' || coalesce(retirada_tecnico_id::text, '-') from solicitacao where id = :a41;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:a41);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :a41;
\set ON_ERROR_STOP off
\echo '--- atender direto uma Separação (deve falhar)'
select atender_solicitacao(:a41, '{}'::jsonb);
\set ON_ERROR_STOP on
reset role;
select coalesce(sum(delta),0) as b41 from efeito_estoque where local_id = :n23 and produto_id = :b26 \gset
select coalesce(sum(delta),0) as ze41 from efeito_estoque where local_id = :zel23 and produto_id = :b26 \gset
set role authenticated;
select concluir_separacao(:a41);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select 'separado: ' || situacao || ' responsável=' || responsavel_nome || ' pode_definir(líder)=' || pode_definir_destino || ' sla=' || coalesce(sla_cumprido::text, '-')
  from solicitacao_acoes where id = :a41;
select voltar_etapa(:a41);
select 'voltou: ' || status from solicitacao where id = :a41;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select concluir_separacao(:a41);
reset role;
select 'sem débito: ' || (select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :b26) - :b41;
set role authenticated;
\set ON_ERROR_STOP off
\echo '--- operador define o destino (deve falhar)'
select definir_destino(:a41, 'retirada', :ze23, null, false, :'hoje26'::date);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\echo '--- retirada sem técnico (deve falhar)'
select definir_destino(:a41, 'retirada', null, null, false, :'hoje26'::date);
\echo '--- retirada sem prazo (deve falhar)'
select definir_destino(:a41, 'retirada', :ze23);
\set ON_ERROR_STOP on
select definir_destino(:a41, 'retirada', :ze23, null, false, :'hoje26'::date);
select 'destino retirada: ' || tipo || ' ' || status || ' prazo=' || (prazo = :'hoje26'::date) from solicitacao where id = :a41;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select confirmar_retirada(:a41) is not null;
reset role;
select 'retirada confirmada: ' || s.status || ' Ze +' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :zel23 and produto_id = :b26) - :ze41)
  from solicitacao s where s.id = :a41;
set role authenticated;
select 'evento: ' || detalhe from operacao_linha_tempo where solicitacao_id = :a41 and evento = 'destino_definido';

\echo '--- Separação -> envio (ServiceDesk), voltar para Separados e definir de novo'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as b41s \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:b41s);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :b41s;
select concluir_separacao(:b41s);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f4',false) \gset
\set ON_ERROR_STOP off
\echo '--- envio sem endereço (deve falhar)'
select definir_destino(:b41s, 'envio');
\set ON_ERROR_STOP on
select definir_destino(:b41s, 'envio', p_endereco => jsonb_build_object('envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A',
  'envio_numero','1','envio_cidade','Nova Lima','envio_uf','mg','destinatario_documento','123.456.789-00'));
select 'destino envio: ' || tipo || ' ' || status || ' uf=' || envio_uf || ' doc=' || destinatario_documento from solicitacao where id = :b41s;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select voltar_etapa(:b41s, 'cliente vai retirar? confirmar');
select 'voltou: ' || tipo || ' ' || status || ' responsável=' || fn_nome_usuario(responsavel_id) from solicitacao where id = :b41s;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f4',false) \gset
select definir_destino(:b41s, 'envio', p_endereco => jsonb_build_object('envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A',
  'envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG'));
reset role;
select coalesce(sum(delta),0) as bb41 from efeito_estoque where local_id = :n23 and produto_id = :b26 \gset
insert into storage.objects (bucket_id, name) values ('notas-fiscais', 'solicitacao/' || :b41s || '/nf.pdf');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select concluir_envio(:b41s, 'NF-41', 'solicitacao/' || :b41s || '/nf.pdf', 'BR41') is not null;
select concluir_transporte(:b41s);
reset role;
select 'envio concluído: ' || s.status || ' Buzzer ' || ((select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :b26) - :bb41)
  from solicitacao s where s.id = :b41s;
set role authenticated;
select 'trajeto: ' || string_agg(evento, ',' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :b41s;

\echo '--- 42. Ajustes 13: Realtime (publicação supabase_realtime; sem ela o arquivo não faz nada)'
reset role;
\ir ../atualizar_ajustes13.sql
select 'sem publicação: ' || count(*) from pg_publication where pubname = 'supabase_realtime';
create publication supabase_realtime;
\ir ../atualizar_ajustes13.sql
\ir ../atualizar_ajustes13.sql
select 'realtime: ' || string_agg(tablename, ',' order by tablename) from pg_publication_tables where pubname = 'supabase_realtime';
drop publication supabase_realtime;
set role authenticated;

\echo '--- 43. Ajustes 14: observação do estoque'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as o43 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\set ON_ERROR_STOP off
\echo '--- obs em aberta (deve falhar)'
select salvar_obs_estoque(:o43, 'cedo');
\set ON_ERROR_STOP on
select aceitar_solicitacao(:o43);
select salvar_obs_estoque(:o43, '  Buzzer com caixa amassada  ');
select 'obs: ' || obs_estoque || ' por=' || obs_estoque_por_nome || ' em=' || (obs_estoque_em is not null) || ' pode=' || pode_editar_obs_estoque
  from solicitacao_acoes where id = :o43;
\set ON_ERROR_STOP off
\echo '--- obs com mais de 1000 caracteres (deve falhar)'
select salvar_obs_estoque(:o43, repeat('x', 1001));
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\echo '--- agendamento salva obs (deve falhar)'
select salvar_obs_estoque(:o43, 'agenda');
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select salvar_obs_estoque(:o43, '');
select 'limpa: ' || coalesce(obs_estoque, '-') || ' por=' || coalesce(obs_estoque_por_nome, '-') from solicitacao_acoes where id = :o43;
select salvar_obs_estoque(:o43, 'Separado sem a capa');
select 'trajeto obs: ' || string_agg(detalhe, ' | ' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :o43 and evento = 'obs_estoque';
\set ON_ERROR_STOP off
\echo '--- obs em atendida (deve falhar)'
select salvar_obs_estoque(:a41, 'depois');
\set ON_ERROR_STOP on

\echo '--- 44. Ajustes 16: editar a solicitação antes do aceite'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as e44 \gset
select 'criador pode_editar=' || pode_editar from solicitacao_acoes where id = :e44;
select editar_solicitacao(:e44, jsonb_build_object('tipo','separacao_retirada','retirada_tecnico_id',:ze23,'origem_id',:n23,'unidade_id',:uk,
  'finalidade','mobilizacao','prazo',:'hoje26','observacao','trocar para retirada',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',2), jsonb_build_object('produto_id',:m26,'condicao','vivo','quantidade',1))));
select 'editada: ' || s.tipo || ' fin=' || s.finalidade || ' técnico=' || coalesce(s.retirada_tecnico_id = :ze23, false) || ' indef=' || coalesce(s.endereco_indefinido::text, 'null')
       || ' itens=' || (select string_agg(p.nome || ' x' || i.quantidade, ', ' order by p.nome) from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = s.id)
       || ' sla=' || s.sla_dias || ' criador=' || fn_nome_usuario(s.tecnico_id)
  from solicitacao s where s.id = :e44;
\echo '--- editar para um item sem estoque: vai para em compra; voltar: sai'
select editar_solicitacao(:e44, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',99999))));
select 'em compra: ' || situacao || ' criada_em_compra=' || (select em_compra_na_criacao from solicitacao where id = :e44) || ' sla=' || (select sla_dias from solicitacao where id = :e44)
  from solicitacao_acoes where id = :e44;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f4',false) \gset
select editar_solicitacao(:e44, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
select 'servicedesk editou: ' || situacao || ' criada_em_compra=' || (select em_compra_na_criacao from solicitacao where id = :e44) || ' origem_separacao=' || origem_separacao
  from solicitacao_acoes where id = :e44;
\set ON_ERROR_STOP off
\echo '--- editar sem itens (deve falhar e não muda nada)'
select editar_solicitacao(:e44, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26'));
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\echo '--- operador (não criou) edita (deve falhar)'
select editar_solicitacao(:e44, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',2))));
\set ON_ERROR_STOP on
select 'operador pode_editar=' || pode_editar || ' itens=' || (select sum(quantidade) from solicitacao_item where solicitacao_id = :e44) from solicitacao_acoes where id = :e44;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'auditoria: ' || count(*) || ' antes=' || min(antes->>'tipo') from auditoria where tabela = 'solicitacao' and registro_id = :e44::text and acao = 'SOLICITACAO_EDITADA';
select 'trajeto: ' || string_agg(detalhe, ' | ' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :e44 and evento = 'editada';
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:e44);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\set ON_ERROR_STOP off
\echo '--- editar aceita (deve falhar)'
select editar_solicitacao(:e44, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',2))));
\set ON_ERROR_STOP on
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as c44 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select cancelar_solicitacao(:c44);
\set ON_ERROR_STOP off
\echo '--- editar cancelada (deve falhar)'
select editar_solicitacao(:c44, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',2))));
\set ON_ERROR_STOP on

\echo '--- 45. Ajustes 17: prazo não definido, chamado único, desempenho'
select 'chave: ' || concat_ws(' | ', fn_chamado_chave('https://gauss.atlassian.net/browse/hw-9760?atlOrigin=eyJ1-23'),
         fn_chamado_chave('https://gauss.atlassian.net/jira/software/projects/HW/boards/1?selectedIssue=HW-9761'),
         fn_chamado_chave('  hw-9762 '), fn_chamado_chave('https://gauss.atlassian.net/servicedesk/customer/portal/2/HW-9763'),
         fn_chamado_chave('https://outro.com/x'), coalesce(fn_chamado_chave('  '), 'null'));
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo_indefinido',true,
  'chamado_url','https://gauss.atlassian.net/browse/HW-9760',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as p45 \gset
select 'prazo indefinido: prazo=' || coalesce(prazo::text, 'null') || ' indef=' || prazo_indefinido || ' chave=' || chamado_chave || ' sla=' || sla_dias
  from solicitacao_acoes where id = :p45;
\set ON_ERROR_STOP off
\echo '--- sem prazo e sem a caixinha (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- mesmo chamado em outra solicitação (deve falhar)'
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'chamado_url','https://gauss.atlassian.net/jira/software/projects/HW/boards/1?selectedIssue=hw-9760',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\set ON_ERROR_STOP on
select 'em uso: ' || (select count(*) from chamado_em_uso('HW-9760') where id = :p45) || ' ignorando a própria: ' || (select count(*) from chamado_em_uso('hw-9760', :p45))
       || ' livre: ' || (select count(*) from chamado_em_uso('HW-1'));
\echo '--- editar mantendo o próprio chamado (ok) e com prazo'
select editar_solicitacao(:p45, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'chamado_url','https://gauss.atlassian.net/browse/HW-9760?x=1',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
select 'editada: prazo=' || (prazo = :'hoje26'::date) || ' indef=' || prazo_indefinido from solicitacao where id = :p45;
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'chamado_url','https://gauss.atlassian.net/browse/HW-9799',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1)))) as q45 \gset
\set ON_ERROR_STOP off
\echo '--- editar para um chamado de outra solicitação (deve falhar)'
select editar_solicitacao(:q45, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'chamado_url','https://gauss.atlassian.net/browse/HW-9760',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
\echo '--- gravar direto um chamado repetido (o índice único barra)'
reset role;
update solicitacao set chamado_url = 'https://gauss.atlassian.net/browse/HW-9760' where id = :q45;
set role authenticated;
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select cancelar_solicitacao(:p45);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select 'cancelada libera: ' || (select count(*) from chamado_em_uso('HW-9760'));
select editar_solicitacao(:q45, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'chamado_url','https://gauss.atlassian.net/browse/HW-9760',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1))));
select 'depois de cancelar: ' || chamado_chave from solicitacao where id = :q45;

\echo '--- definir destino (retirada) com prazo não definido'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:q45);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :q45;
select concluir_separacao(:q45);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\set ON_ERROR_STOP off
\echo '--- retirada sem prazo e sem a caixinha (deve falhar)'
select definir_destino(:q45, 'retirada', :ze23);
\set ON_ERROR_STOP on
select definir_destino(:q45, 'retirada', :ze23, p_prazo_indefinido => true);
select 'retirada: ' || status || ' prazo=' || coalesce(prazo::text, 'null') || ' indef=' || prazo_indefinido from solicitacao_acoes where id = :q45;
select 'trajeto destino: ' || string_agg(detalhe, ' | ' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :q45 and evento = 'destino_definido';

\echo '--- chamados repetidos ao rodar o arquivo: avisa e não cria o índice'
reset role;
drop index solicitacao_chamado_unico;
update solicitacao set chamado_url = 'https://gauss.atlassian.net/browse/HW-9760' where id = (select max(id) from solicitacao where status <> 'cancelada' and id <> :q45);
-- (o mesmo bloco do atualizar_ajustes17.sql)
-- Índice único só quando não há repetidos; se houver, avisa (NOTICE) com os pares e não cria.
do $$
declare v text;
begin
  if to_regclass('public.solicitacao_chamado_unico') is not null then return; end if;
  select string_agg(format('%s: #%s', chamado_chave, ids), '; ' order by chamado_chave) into v
    from (select chamado_chave, string_agg(id::text, ', #' order by id) as ids
            from public.solicitacao
           where status <> 'cancelada' and chamado_chave is not null
           group by chamado_chave having count(*) > 1) d;
  if v is not null then
    raise notice 'Chamados repetidos (o índice único NÃO foi criado; cancele ou corrija e rode de novo): %', v;
  else
    create unique index solicitacao_chamado_unico on public.solicitacao (chamado_chave)
      where status <> 'cancelada' and chamado_chave is not null;
  end if;
end $$;
select 'índice com repetidos: ' || (to_regclass('public.solicitacao_chamado_unico') is not null);
update solicitacao set chamado_url = null where id = (select max(id) from solicitacao where status <> 'cancelada' and id <> :q45);
-- (o mesmo bloco do atualizar_ajustes17.sql)
-- Índice único só quando não há repetidos; se houver, avisa (NOTICE) com os pares e não cria.
do $$
declare v text;
begin
  if to_regclass('public.solicitacao_chamado_unico') is not null then return; end if;
  select string_agg(format('%s: #%s', chamado_chave, ids), '; ' order by chamado_chave) into v
    from (select chamado_chave, string_agg(id::text, ', #' order by id) as ids
            from public.solicitacao
           where status <> 'cancelada' and chamado_chave is not null
           group by chamado_chave having count(*) > 1) d;
  if v is not null then
    raise notice 'Chamados repetidos (o índice único NÃO foi criado; cancele ou corrija e rode de novo): %', v;
  else
    create unique index solicitacao_chamado_unico on public.solicitacao (chamado_chave)
      where status <> 'cancelada' and chamado_chave is not null;
  end if;
end $$;
select 'índice sem repetidos: ' || (to_regclass('public.solicitacao_chamado_unico') is not null);

\echo '--- desempenho: as views dão o mesmo resultado das funções (por perfil)'
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select '0a: diferenças=' || count(*) filter (where a.itens_faltando is distinct from fn_itens_faltando(s) or a.itens_sem_estoque is distinct from fn_itens_sem_estoque(s)
         or a.pode_cancelar is distinct from fn_pode_cancelar(s) or a.pode_editar is distinct from fn_pode_editar_solicitacao(s)
         or a.pode_editar_envio is distinct from fn_pode_editar_envio(s) or a.pode_aceitar is distinct from (s.status::text = 'aberta'
            and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))))
       || ' em_compra=' || count(*) filter (where a.itens_faltando <> '[]') || ' (de ' || count(*) || ')'
  from solicitacao_acoes a join solicitacao s on s.id = a.id;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'b1: diferenças=' || count(*) filter (where a.itens_faltando is distinct from fn_itens_faltando(s) or a.itens_sem_estoque is distinct from fn_itens_sem_estoque(s)
         or a.pode_cancelar is distinct from fn_pode_cancelar(s) or a.pode_editar is distinct from fn_pode_editar_solicitacao(s)
         or a.pode_editar_envio is distinct from fn_pode_editar_envio(s) or a.pode_aceitar is distinct from (s.status::text = 'aberta'
            and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))))
       || ' em_compra=' || count(*) filter (where a.itens_faltando <> '[]') || ' (de ' || count(*) || ')'
  from solicitacao_acoes a join solicitacao s on s.id = a.id;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b2',false) \gset
select 'b2: diferenças=' || count(*) filter (where a.itens_faltando is distinct from fn_itens_faltando(s) or a.itens_sem_estoque is distinct from fn_itens_sem_estoque(s)
         or a.pode_cancelar is distinct from fn_pode_cancelar(s) or a.pode_editar is distinct from fn_pode_editar_solicitacao(s)
         or a.pode_editar_envio is distinct from fn_pode_editar_envio(s) or a.pode_aceitar is distinct from (s.status::text = 'aberta'
            and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))))
       || ' em_compra=' || count(*) filter (where a.itens_faltando <> '[]') || ' (de ' || count(*) || ')'
  from solicitacao_acoes a join solicitacao s on s.id = a.id;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select 'e1: diferenças=' || count(*) filter (where a.itens_faltando is distinct from fn_itens_faltando(s) or a.itens_sem_estoque is distinct from fn_itens_sem_estoque(s)
         or a.pode_cancelar is distinct from fn_pode_cancelar(s) or a.pode_editar is distinct from fn_pode_editar_solicitacao(s)
         or a.pode_editar_envio is distinct from fn_pode_editar_envio(s) or a.pode_aceitar is distinct from (s.status::text = 'aberta'
            and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))))
       || ' em_compra=' || count(*) filter (where a.itens_faltando <> '[]') || ' (de ' || count(*) || ')'
  from solicitacao_acoes a join solicitacao s on s.id = a.id;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select 'f3: diferenças=' || count(*) filter (where a.itens_faltando is distinct from fn_itens_faltando(s) or a.itens_sem_estoque is distinct from fn_itens_sem_estoque(s)
         or a.pode_cancelar is distinct from fn_pode_cancelar(s) or a.pode_editar is distinct from fn_pode_editar_solicitacao(s)
         or a.pode_editar_envio is distinct from fn_pode_editar_envio(s) or a.pode_aceitar is distinct from (s.status::text = 'aberta'
            and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))))
       || ' em_compra=' || count(*) filter (where a.itens_faltando <> '[]') || ' (de ' || count(*) || ')'
  from solicitacao_acoes a join solicitacao s on s.id = a.id;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \gset
select 'd1: diferenças=' || count(*) filter (where a.itens_faltando is distinct from fn_itens_faltando(s) or a.itens_sem_estoque is distinct from fn_itens_sem_estoque(s)
         or a.pode_cancelar is distinct from fn_pode_cancelar(s) or a.pode_editar is distinct from fn_pode_editar_solicitacao(s)
         or a.pode_editar_envio is distinct from fn_pode_editar_envio(s) or a.pode_aceitar is distinct from (s.status::text = 'aberta'
            and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))))
       || ' em_compra=' || count(*) filter (where a.itens_faltando <> '[]') || ' (de ' || count(*) || ')'
  from solicitacao_acoes a join solicitacao s on s.id = a.id;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'saldo operador: ' || count(*) filter (where not fn_pode_ver_local(local_id)) || ' fora do que vê' from saldo;

\echo '--- 46. Ajustes 18: trocar por equivalente'
select (select id from produto where nome='Case Tablet 10 pinos') as c10, (select id from produto where nome='Case Tablet 4 pinos') as c4,
       (select id from produto where nome='Módulo FMC 650') as f650, (select id from produto where nome='Módulo PRO5 Lite') as p5 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',:n23,'numero_nf','NF46','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:c10,'quantidade',10), jsonb_build_object('produto_id',:c4,'quantidade',10)))) is not null as entrada;
select 'grupos: ' || string_agg(g.nome || '=' || (select count(*) from produto p where p.grupo_equivalencia_id = g.id), ', ' order by g.id) from grupo_equivalencia g;
select salvar_grupo_equivalencia(null, 'Teste 46') as g46 \gset
select salvar_grupo_equivalencia(:g46, 'Teste 46 renomeado', false);
select definir_grupo_produto(:b26, :g46);
select definir_grupo_produto(:b26, null);
select 'grupo admin: ' || nome || ' ativo=' || ativo || ' buzzer=' || coalesce((select grupo_equivalencia_id::text from produto where id = :b26), 'sem') from grupo_equivalencia where id = :g46;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\set ON_ERROR_STOP off
\echo '--- agendamento cria grupo (deve falhar)'
select salvar_grupo_equivalencia(null, 'X');
\set ON_ERROR_STOP on
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','retirada_tecnico_id',:ze23,'origem_id',:n23,'unidade_id',:uk,
  'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:c10,'quantidade',5), jsonb_build_object('produto_id',:b26,'quantidade',1)))) as t46 \gset
select id as i46 from solicitacao_item where solicitacao_id = :t46 and produto_id = :c10 \gset
select id as ib46 from solicitacao_item where solicitacao_id = :t46 and produto_id = :b26 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
\set ON_ERROR_STOP off
\echo '--- trocar em aberta (deve falhar)'
select trocar_item_equivalente(:i46, :c4);
\set ON_ERROR_STOP on
select aceitar_solicitacao(:t46);
select marcar_item_separado(:i46, true);
select 'acoes: pode_trocar=' || pode_trocar_equivalente || ' trocados=' || itens_trocados from solicitacao_acoes where id = :t46;
select 'equivalentes: ' || string_agg(nome || ' livre=' || livre || case when atual then ' (atual)' else '' end, ', ') from equivalentes_item(:i46);
select 'tem_equivalente: case=' || tem_equivalente(i) from solicitacao_item i where id = :i46;
select 'tem_equivalente: buzzer=' || tem_equivalente(i) from solicitacao_item i where id = :ib46;
\echo '--- troca parcial: 2 de 5 (divide a linha)'
select trocar_item_equivalente(:i46, :c4, 2, 'faltou a de 10');
select 'linhas: ' || string_agg(p.nome || ' x' || i.quantidade || ' pedido=' || coalesce(produto_solicitado_nome(i), '-') || ' sep=' || i.separado
                               || ' por=' || coalesce(trocado_por_nome(i), '-'), ' | ' order by i.id)
  from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :t46;
\echo '--- troca do restante (junta na linha trocada)'
select trocar_item_equivalente(:i46, :c4);
select 'linhas: ' || string_agg(p.nome || ' x' || i.quantidade || ' pedido=' || coalesce(produto_solicitado_nome(i), '-'), ' | ' order by i.id)
  from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :t46;
select id as j46 from solicitacao_item where solicitacao_id = :t46 and produto_id = :c4 \gset
\echo '--- voltar 1 ao original'
select trocar_item_equivalente(:j46, :c10, 1);
select 'linhas: ' || string_agg(p.nome || ' x' || i.quantidade || ' pedido=' || coalesce(produto_solicitado_nome(i), '-') || ' motivo=' || coalesce(i.troca_motivo, '-'), ' | ' order by p.nome)
  from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :t46;
\set ON_ERROR_STOP off
\echo '--- trocar por item fora do grupo (deve falhar)'
select trocar_item_equivalente(:j46, :b26);
\echo '--- trocar o Buzzer, sem grupo (deve falhar)'
select trocar_item_equivalente(:ib46, :c4);
\echo '--- quantidade maior que a linha (deve falhar)'
select trocar_item_equivalente(:j46, :c10, 99);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
\echo '--- agendamento troca (deve falhar)'
select trocar_item_equivalente(:j46, :c10);
\echo '--- trocar linha atendida (deve falhar)'
select trocar_item_equivalente((select min(id) from solicitacao_item where atendido), :c4);
\set ON_ERROR_STOP on
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :t46;
reset role;
select coalesce(sum(delta),0) as s10 from efeito_estoque where local_id = :n23 and produto_id = :c10 \gset
select coalesce(sum(delta),0) as s4 from efeito_estoque where local_id = :n23 and produto_id = :c4 \gset
set role authenticated;
select concluir_separacao(:t46);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
\echo '--- trocar em Aguardando retirada (continua marcada)'
select trocar_item_equivalente((select id from solicitacao_item where solicitacao_id = :t46 and produto_id = :c10), :c4);
select 'aguardando: ' || string_agg(p.nome || ' x' || i.quantidade || ' sep=' || i.separado, ' | ' order by p.nome)
  from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :t46;
select confirmar_retirada(:t46) is not null as retirada;
reset role;
select 'débito: case10=' || (coalesce((select sum(delta) from efeito_estoque where local_id = :n23 and produto_id = :c10), 0) - :s10)
       || ' case4=' || (coalesce((select sum(delta) from efeito_estoque where local_id = :n23 and produto_id = :c4), 0) - :s4);
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'trajeto: ' || string_agg(detalhe, ' | ' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :t46 and evento = 'item_trocado';
\echo '--- Pro5 <-> FMC650 (mantém o chip)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:f650,'condicao','vivo','quantidade',1)))) as m46 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:m46);
select trocar_item_equivalente((select id from solicitacao_item where solicitacao_id = :m46), :p5);
select 'módulo: ' || p.nome || ' ' || i.condicao || ' pedido=' || produto_solicitado_nome(i) from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :m46;
reset role;
update solicitacao_item set atendido = true where solicitacao_id = :m46;
set role authenticated;
\set ON_ERROR_STOP off
\echo '--- trocar linha já entregue, com a solicitação em produção (deve falhar)'
select trocar_item_equivalente((select id from solicitacao_item where solicitacao_id = :m46), :f650);
\set ON_ERROR_STOP on

\echo '--- 47. Ajustes 19: a troca leva o kit; o admin edita em produção'
select (select id from produto where nome='MDVR 3404') as m34, (select id from produto where nome='MDVR 5404') as m54,
       (select id from produto where nome='Chicote MDVR') as chm, (select id from produto where nome='Extensão cameras MDVR') as ext,
       (select id from produto where nome='Antena GPS') as gps, (select id from produto where nome='Antena GSM Macho') as gsm,
       (select id from produto where nome='Tablet Samsung') as tsa, (select id from produto where nome='Tablet Multilaser') as tml,
       (select id from produto where nome='Case Tablet 10 pinos') as k10 \gset
reset role;
-- O 5404 ganha um periférico só dele, para testar o que entra.
insert into item_associado (produto_id, associado_id, quantidade) values (:m54, :ext, 1) on conflict do nothing;
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select registrar_movimentacao(jsonb_build_object('tipo','ENTRADA_COMPRA','local_id',:n23,'numero_nf','NF47','itens',jsonb_build_array(
  jsonb_build_object('produto_id',:m34,'condicao','vivo','quantidade',5), jsonb_build_object('produto_id',:m54,'condicao','vivo','quantidade',5),
  jsonb_build_object('produto_id',:chm,'quantidade',5), jsonb_build_object('produto_id',:ext,'quantidade',5),
  jsonb_build_object('produto_id',:gps,'quantidade',10), jsonb_build_object('produto_id',:gsm,'quantidade',10)))) is not null as entrada;
select salvar_grupo_equivalencia(null, 'MDVR') as gm \gset
select definir_grupo_produto(:m34, :gm), definir_grupo_produto(:m54, :gm);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
-- 2 MDVR 3404 com o kit (2 GPS, 2 GSM, 2 Chicote) e mais 1 Chicote MDVR avulso.
select criar_solicitacao(jsonb_build_object('tipo','separacao_retirada','retirada_tecnico_id',:ze23,'origem_id',:n23,'unidade_id',:uk,
  'finalidade','manutencao','prazo',:'hoje26','itens',jsonb_build_array(
    jsonb_build_object('produto_id',:m34,'condicao','vivo','quantidade',2), jsonb_build_object('produto_id',:gps,'quantidade',2),
    jsonb_build_object('produto_id',:gsm,'quantidade',2), jsonb_build_object('produto_id',:chm,'quantidade',3)))) as k47 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:k47);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :k47;
select id as mi47 from solicitacao_item where solicitacao_id = :k47 and produto_id = :m34 \gset
select 'prévia: ' || nome || ' sai=' || kit_sai::text || ' entra=' || kit_entra::text from equivalentes_item(:mi47) where produto_id = :m54;
\echo '--- troca parcial: 1 de 2 MDVR (o kit na proporção)'
select trocar_item_equivalente(:mi47, :m54, 1, 'sem 3404');
select 'linhas: ' || string_agg(p.nome || ' x' || i.quantidade || case when i.kit_troca_item_id is not null then ' (kit da troca)' else '' end
                               || case when i.produto_solicitado_id is not null then ' (pedido ' || produto_solicitado_nome(i) || ')' else '' end
                               || ' sep=' || i.separado, ' | ' order by p.nome, i.id)
  from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :k47;
select 'removido: ' || string_agg(p.nome || ' x' || r.quantidade, ', ') from solicitacao_item_removido r join produto p on p.id = r.produto_id where r.solicitacao_id = :k47;
\echo '--- troca do outro MDVR'
select trocar_item_equivalente(:mi47, :m54);
select 'linhas: ' || string_agg(p.nome || ' x' || i.quantidade || case when i.kit_troca_item_id is not null then ' (kit da troca)' else '' end, ' | ' order by p.nome, i.id)
  from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :k47;
select 'removido: ' || string_agg(p.nome || ' x' || r.quantidade, ', ') from solicitacao_item_removido r join produto p on p.id = r.produto_id where r.solicitacao_id = :k47;
\echo '--- voltar 1 ao original (restaura o kit)'
select trocar_item_equivalente((select id from solicitacao_item where solicitacao_id = :k47 and produto_id = :m54), :m34, 1);
select 'linhas: ' || string_agg(p.nome || ' x' || i.quantidade || case when i.kit_troca_item_id is not null then ' (kit da troca)' else '' end, ' | ' order by p.nome, i.id)
  from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :k47;
select 'removido: ' || string_agg(p.nome || ' x' || r.quantidade, ', ') from solicitacao_item_removido r join produto p on p.id = r.produto_id where r.solicitacao_id = :k47;
select 'acoes: removidos=' || itens_removidos_troca || ' trocados=' || itens_trocados from solicitacao_acoes where id = :k47;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select 'trajeto: ' || string_agg(detalhe, ' | ' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :k47 and evento = 'item_trocado';
\echo '--- débito: sai o que vai de fato'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :k47;
reset role;
create temp table s47 as select produto_id, sum(delta) as q from efeito_estoque where local_id = :n23 and produto_id in (:m34, :m54, :chm, :ext, :gps, :gsm) group by 1;
grant select on s47 to authenticated;
set role authenticated;
select concluir_separacao(:k47);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select confirmar_retirada(:k47) is not null as retirada;
reset role;
select 'débito: ' || string_agg(p.nome || '=' || (coalesce((select sum(delta) from efeito_estoque e where e.local_id = :n23 and e.produto_id = s47.produto_id), 0) - s47.q), ', ' order by p.nome)
  from s47 join produto p on p.id = s47.produto_id;
set role authenticated;

\echo '--- linha do kit já entregue fica intocada'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:m34,'condicao','vivo','quantidade',1), jsonb_build_object('produto_id',:chm,'quantidade',1)))) as a47 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:a47);
reset role;
update solicitacao_item set atendido = true where solicitacao_id = :a47 and produto_id = :chm;
set role authenticated;
select trocar_item_equivalente((select id from solicitacao_item where solicitacao_id = :a47 and produto_id = :m34), :m54);
select 'entregue: ' || string_agg(p.nome || ' x' || i.quantidade || case when i.atendido then ' (entregue)' else '' end, ' | ' order by p.nome)
       || ' removidos=' || (select count(*) from solicitacao_item_removido where solicitacao_id = :a47)
  from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :a47;

\echo '--- kit com grupo obrigatório (tablet)'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select salvar_grupo_equivalencia(null, 'Tablets 47') as gt \gset
select definir_grupo_produto(:tsa, :gt), definir_grupo_produto(:tml, :gt);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:tsa,'condicao','vivo','quantidade',1), jsonb_build_object('produto_id',:k10,'quantidade',1)))) as tb47 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:tb47);
select 'grupos: ' || kit_grupos::text from equivalentes_item((select id from solicitacao_item where solicitacao_id = :tb47 and produto_id = :tsa)) where produto_id = :tml;
\set ON_ERROR_STOP off
\echo '--- tablet sem escolher o grupo (deve falhar)'
select trocar_item_equivalente((select id from solicitacao_item where solicitacao_id = :tb47 and produto_id = :tsa), :tml);
\set ON_ERROR_STOP on
select trocar_item_equivalente((select id from solicitacao_item where solicitacao_id = :tb47 and produto_id = :tsa), :tml,
  p_escolhas => jsonb_build_object('Case', :k10, 'Suporte', 0));
select 'tablet: ' || string_agg(p.nome || ' x' || i.quantidade, ' | ' order by p.nome) from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :tb47;

\echo '--- admin edita em produção'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000e1',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',2), jsonb_build_object('produto_id',:cr23,'quantidade',1)))) as ed47 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:ed47);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :ed47;
select 'operador: pode_editar=' || pode_editar from solicitacao_acoes where id = :ed47;
\set ON_ERROR_STOP off
\echo '--- operador edita em produção (deve falhar)'
select editar_solicitacao(:ed47, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',2))), 'operador tentando');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\echo '--- admin sem motivo (deve falhar)'
select editar_solicitacao(:ed47, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',2))));
\set ON_ERROR_STOP on
select 'admin: pode_editar=' || pode_editar || ' exige_motivo=' || editar_exige_motivo from solicitacao_acoes where id = :ed47;
select editar_solicitacao(:ed47, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'observacao','cliente pediu mais cabo','itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',2),
  jsonb_build_object('produto_id',:cr23,'quantidade',3))), 'Cliente pediu mais cabo');
select 'editada: ' || s.status || ' resp=' || fn_nome_usuario(s.responsavel_id) || ' · '
       || (select string_agg(p.nome || ' x' || i.quantidade || ' sep=' || i.separado, ' | ' order by p.nome)
             from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = s.id)
  from solicitacao s where s.id = :ed47;
select 'trajeto: ' || string_agg(detalhe, ' | ') from operacao_linha_tempo where solicitacao_id = :ed47 and evento = 'editada';
\set ON_ERROR_STOP off
\echo '--- remover uma linha entregue (deve falhar)'
reset role;
update solicitacao_item set atendido = true where solicitacao_id = :ed47 and produto_id = :b26;
set role authenticated;
select editar_solicitacao(:ed47, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:cr23,'quantidade',3))), 'tirar o buzzer');
\set ON_ERROR_STOP on
select editar_solicitacao(:ed47, jsonb_build_object('tipo','separacao','origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',3), jsonb_build_object('produto_id',:cr23,'quantidade',3))), 'mais um buzzer');
select 'com entregue: ' || string_agg(p.nome || ' x' || i.quantidade || case when i.atendido then ' (entregue)' else ' sep=' || i.separado end, ' | ' order by p.nome, i.atendido)
  from solicitacao_item i join produto p on p.id = i.produto_id where i.solicitacao_id = :ed47;

\echo '--- 48. Ajustes 20: etapa Em transporte no envio'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1), jsonb_build_object('produto_id',:cr23,'quantidade',1)))) as t48 \gset
select criar_solicitacao(jsonb_build_object('tipo','envio_dispositivo','endereco_indefinido',true,'origem_id',:n23,'unidade_id',:uk,'finalidade','manutencao','prazo',:'hoje26',
  'itens',jsonb_build_array(jsonb_build_object('produto_id',:b26,'quantidade',1), jsonb_build_object('produto_id',:cr23,'quantidade',1)))) as p48 \gset
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select aceitar_solicitacao(:t48), aceitar_solicitacao(:p48);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :t48;
select concluir_separacao(:t48);
select marcar_item_separado(i.id, true) from solicitacao_item i where i.solicitacao_id = :p48 and i.produto_id = :b26;
select concluir_separacao_parcial(:p48, 'cabo em falta');
reset role;
insert into storage.objects (bucket_id, name) values ('notas-fiscais', 'solicitacao/' || :t48 || '/nf.pdf'), ('notas-fiscais', 'solicitacao/' || :p48 || '/nf.pdf');
select coalesce(sum(delta),0) as sb48 from efeito_estoque where local_id = :n23 and produto_id = :b26 \gset
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select concluir_envio(:t48, 'NF-48', 'solicitacao/' || :t48 || '/nf.pdf', 'BR48',
  jsonb_build_object('envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null as enviado;
reset role;
select 'em transporte: ' || s.status || ' apos=' || s.status_apos_transporte || ' parcial=' || s.transporte_parcial || ' rastreio=' || s.transporte_rastreio
       || ' por=' || fn_nome_usuario(s.enviado_transporte_por) || ' finalizado=' || coalesce(s.finalizado_em::text, 'null')
       || ' buzzer debitado=' || (:sb48 - (select coalesce(sum(delta),0) from efeito_estoque where local_id = :n23 and produto_id = :b26))
  from solicitacao s where s.id = :t48;
set role authenticated;
select 'ações (líder): situacao=' || situacao || ' pode_concluir_transporte=' || pode_concluir_transporte || ' pode_voltar=' || pode_voltar
       || ' pode_cancelar=' || pode_cancelar || ' pode_editar=' || pode_editar || ' pode_trocar=' || pode_trocar_equivalente
       || ' enviado_por=' || enviado_transporte_por_nome || ' rastreio=' || transporte_rastreio
  from solicitacao_acoes where id = :t48;
\set ON_ERROR_STOP off
\echo '--- líder volta etapa em transporte (deve falhar)'
select voltar_etapa(:t48, 'teste');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false) \gset
select 'ações (operador): pode_concluir_transporte=' || pode_concluir_transporte from solicitacao_acoes where id = :t48;
\echo '--- operador conclui o transporte (deve falhar)'
select concluir_transporte(:t48);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
\echo '--- admin cancela em transporte (deve falhar)'
select cancelar_solicitacao(:t48);
\set ON_ERROR_STOP on
select 'admin conclui: ' || concluir_transporte(:t48, 'entregue');
select 'concluída: ' || s.status || ' por=' || fn_nome_usuario(s.transporte_concluido_por) || ' obs=' || s.transporte_observacao
       || ' finalizado_por=' || coalesce(fn_nome_usuario(s.finalizado_por), '-')
  from solicitacao s where s.id = :t48;
select 'trajeto: ' || string_agg(evento, ',' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :t48;
select 'eventos: ' || string_agg(detalhe, ' | ' order by quando, ordem) from operacao_linha_tempo
 where solicitacao_id = :t48 and evento in ('envio_concluido','transporte_concluido');
\set ON_ERROR_STOP off
\echo '--- concluir transporte de novo (deve falhar)'
select concluir_transporte(:t48);
\set ON_ERROR_STOP on
\echo '--- envio parcial: em transporte -> encerrada parcial -> retomar'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000f3',false) \gset
select concluir_envio(:p48, 'NF-48P', 'solicitacao/' || :p48 || '/nf.pdf', 'BR48P',
  jsonb_build_object('envio_remetente','Ana','envio_cep','34000-000','envio_rua','Rua A','envio_numero','1','envio_cidade','Nova Lima','envio_uf','MG')) is not null as enviado;
select 'parcial em transporte: ' || situacao || ' apos=' || status_apos_transporte || ' parcial=' || transporte_parcial
       || ' pode_retomar=' || pode_retomar_restante || ' atendidos=' || itens_atendidos || '/' || itens_total
  from solicitacao_acoes where id = :p48;
\set ON_ERROR_STOP off
\echo '--- retomar restante em transporte (deve falhar)'
select retomar_restante(:p48);
\set ON_ERROR_STOP on
select 'líder conclui: ' || concluir_transporte(:p48);
select 'parcial concluída: ' || situacao || ' pode_retomar=' || pode_retomar_restante from solicitacao_acoes where id = :p48;
select retomar_restante(:p48);
select 'retomada: ' || s.status || ' apos=' || coalesce(s.status_apos_transporte::text, 'null') || ' rastreio=' || coalesce(s.transporte_rastreio, 'null')
  from solicitacao s where s.id = :p48;
select 'trajeto parcial: ' || string_agg(evento, ',' order by quando, ordem) from operacao_linha_tempo where solicitacao_id = :p48;
