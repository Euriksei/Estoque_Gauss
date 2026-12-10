-- Chicote FMC130 e Chicote FMC150 são a mesma peça: fica um só, "Chicote FMC130 / FMC150" (o antigo FMC150, mesmo id).
--  1. Renomeia o Chicote FMC150.
--  2. Kits (item_associado) que usam o Chicote FMC130 passam a usar o unificado (soma se o kit já tinha os dois).
--  3. Saldo do FMC130 (qualquer local, livre ou reservado) passa para o unificado por AJUSTE
--     "Chicote FMC130 unificado com FMC150" (o histórico fica).
--  4. Linhas de solicitação NÃO atendidas com o FMC130 (produto ou produto_solicitado) passam para o unificado,
--     somando na linha igual se já existir; idem os "removidos na troca" e pedidos de compra em aberto.
--     Linhas atendidas e movimentações antigas ficam como estão.
--  5. Desativa o Chicote FMC130 e tira do grupo de equivalência.
-- Idempotente: rodar de novo não muda nada. Se não achar os produtos pelo nome, FALHA sem gravar.
begin;

do $$
declare v_novo integer; v_velho integer; v_adm uuid; r record; t record; v_mov bigint; v_prod integer; v_sol integer; v_n integer := 0;
begin
  select id into v_novo from produto where nome = 'Chicote FMC130 / FMC150';
  if v_novo is null then
    select id into v_novo from produto where nome = 'Chicote FMC150';
    if v_novo is null then raise exception 'Chicote FMC150 não encontrado. Nada foi gravado.'; end if;
    update produto set nome = 'Chicote FMC130 / FMC150' where id = v_novo;
    raise notice 'Renomeado: Chicote FMC150 -> Chicote FMC130 / FMC150 (id %)', v_novo;
  end if;
  select id into v_velho from produto where nome = 'Chicote FMC130';
  if v_velho is null then raise exception 'Chicote FMC130 não encontrado. Nada foi gravado.'; end if;

  -- 2. kits
  insert into item_associado (produto_id, associado_id, quantidade, opcional, grupo)
  select ia.produto_id, v_novo, ia.quantidade, ia.opcional, ia.grupo
    from item_associado ia where ia.associado_id = v_velho and ia.produto_id <> v_novo
  on conflict (produto_id, associado_id) do update set quantidade = item_associado.quantidade + excluded.quantidade;
  delete from item_associado where associado_id = v_velho;
  insert into item_associado (produto_id, associado_id, quantidade, opcional, grupo)
  select v_novo, ia.associado_id, ia.quantidade, ia.opcional, ia.grupo
    from item_associado ia where ia.produto_id = v_velho and ia.associado_id <> v_novo
  on conflict (produto_id, associado_id) do nothing;
  delete from item_associado where produto_id = v_velho;

  -- 3. saldo
  for r in select distinct s.local_id from (select e.local_id from efeito_estoque e where e.produto_id = v_velho
              group by e.local_id, e.condicao, e.reservado_unidade_id having sum(e.delta) <> 0) s order by 1
  loop
    if v_adm is null then
      select id into v_adm from usuario where perfil = 'admin' and ativo order by criado_em limit 1;
      if v_adm is null then raise exception 'Nenhum administrador ativo para o ajuste. Nada foi gravado.'; end if;
    end if;
    insert into movimentacao (tipo, status, data, local_destino_id, observacao, criado_por)
    values ('AJUSTE', 'registrado', fn_hoje(), r.local_id, 'Chicote FMC130 unificado com FMC150', v_adm)
    returning id into v_mov;
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade, reservado_unidade_id)
    select v_mov, p.id, s.condicao, case when p.id = v_velho then -s.q else s.q end, s.reservado_unidade_id
      from (select e.condicao, e.reservado_unidade_id, sum(e.delta)::integer as q from efeito_estoque e
             where e.produto_id = v_velho and e.local_id = r.local_id group by 1, 2 having sum(e.delta) <> 0) s
     cross join (values (v_velho), (v_novo)) p(id);
    raise notice 'Saldo do FMC130 passado para o unificado em % (ajuste %)', (select nome from local where id = r.local_id), v_mov;
  end loop;
  perform fn_verificar_saldo(array(select id from local));

  -- 4. solicitações não atendidas
  for r in select * from solicitacao_item where not atendido and (produto_id = v_velho or produto_solicitado_id = v_velho) order by id loop
    v_prod := case when r.produto_id = v_velho then v_novo else r.produto_id end;
    v_sol := case when r.produto_solicitado_id = v_velho then v_novo else r.produto_solicitado_id end;
    if v_sol = v_prod then v_sol := null; end if;
    select * into t from solicitacao_item i
     where not i.atendido and i.id <> r.id and i.solicitacao_id = r.solicitacao_id and i.produto_id = v_prod
       and i.condicao = r.condicao and coalesce(i.produto_solicitado_id, 0) = coalesce(v_sol, 0)
       and (i.kit_troca_item_id is not null) = (r.kit_troca_item_id is not null)
       and coalesce(i.reservar_para_unidade_id, 0) = coalesce(r.reservar_para_unidade_id, 0)
       and coalesce(i.reservado_unidade_id, 0) = coalesce(r.reservado_unidade_id, 0);
    if found then
      update solicitacao_item set quantidade = quantidade + r.quantidade, separado = separado and r.separado where id = t.id;
      update solicitacao_item set kit_troca_item_id = t.id where kit_troca_item_id = r.id;
      update solicitacao_item_removido set item_trocado_id = t.id where item_trocado_id = r.id;
      delete from solicitacao_item where id = r.id;
    else
      update solicitacao_item set produto_id = v_prod, produto_solicitado_id = v_sol,
             trocado_por = case when v_sol is null then null else trocado_por end,
             trocado_em = case when v_sol is null then null else trocado_em end,
             troca_motivo = case when v_sol is null then null else troca_motivo end
       where id = r.id;
    end if;
    v_n := v_n + 1;
  end loop;
  if v_n > 0 then raise notice 'Linhas de solicitação passadas para o unificado: %', v_n; end if;

  insert into solicitacao_item_removido (solicitacao_id, produto_id, condicao, quantidade, item_trocado_id, por, em)
  select solicitacao_id, v_novo, condicao, quantidade, item_trocado_id, por, em
    from solicitacao_item_removido where produto_id = v_velho
  on conflict (solicitacao_id, produto_id, condicao) do update
     set quantidade = solicitacao_item_removido.quantidade + excluded.quantidade;
  delete from solicitacao_item_removido where produto_id = v_velho;
  update pedido_compra set produto_id = v_novo where produto_id = v_velho and status = 'solicitado';

  -- 5. desativa o antigo
  update produto set ativo = false, grupo_equivalencia_id = null
   where id = v_velho and (ativo or grupo_equivalencia_id is not null);
end $$;

-- ---------------------------------------------------------------- conferência
select p.id, p.nome, p.ativo, p.grupo_equivalencia_id as grupo,
       (select coalesce(sum(e.delta), 0) from efeito_estoque e where e.produto_id = p.id) as saldo_total,
       (select count(*) from item_associado ia where ia.associado_id = p.id) as em_kits,
       (select coalesce(string_agg(k.nome || ' x' || ia.quantidade, ', ' order by k.nome), '') from item_associado ia
          join produto k on k.id = ia.produto_id where ia.associado_id = p.id) as kits,
       (select count(*) from solicitacao_item i where i.produto_id = p.id and not i.atendido) as linhas_abertas,
       (select count(*) from solicitacao_item i where i.produto_id = p.id and i.atendido) as linhas_atendidas
  from produto p where p.nome in ('Chicote FMC130 / FMC150', 'Chicote FMC130') order by p.nome desc;

commit;
