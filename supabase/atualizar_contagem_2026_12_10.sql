-- Estoque refeito pela contagem de 10/12/2026 (planilha contagem-2026-12-10_1.xlsx).
--  * Zera TODOS os saldos: livre e reservado (dedicado), em todos os locais (Nova Lima, SBC, carros de técnico).
--  * Depois, o estoque LIVRE de Nova Lima fica igual à contagem abaixo; o resto do catálogo fica 0.
--  * Pelo mecanismo do próprio sistema: um AJUSTE por local com a diferença (saldo atual -> alvo), com a
--    observação "Contagem 10/12/2026". O histórico não é apagado. As solicitações não são alteradas.
--  * Transferências em trânsito NÃO são mexidas (o saldo entra no destino quando forem recebidas): o fim
--    do script lista quantas existem.
--  * Idempotente: rodar de novo não grava nada (a diferença é 0). Se um nome não for encontrado, FALHA sem gravar.
begin;

create temp table _contagem (nomes text[], condicao text, qtd integer) on commit drop;
insert into _contagem (nomes, condicao, qtd) values
  ('{Módulo Galileo 7x / 10HUB}', 'novo', 96),
  ('{Módulo ECO 5}', 'novo', 88),
  ('{Módulo FMC 130}', 'novo', 0),
  ('{Módulo FMC 150}', 'novo', 48),
  ('{Módulo FMC 650}', 'novo', 100),
  ('{Módulo FMC 650}', 'vivo', 1),
  ('{Módulo PRO5 Lite}', 'novo', 263),
  ('{Módulo GF Pro4}', 'novo', 53),
  ('{MDVR 3404}', 'novo', 3),
  ('{MDVR 3404}', 'vivo', 35),
  ('{MDVR 5404}', 'vivo', 13),
  ('{DashCAM}', 'vivo', 5),
  ('{DashCAM}', 'claro', 7),
  ('{Tablet Samsung}', 'novo', 26),
  ('{Case Tablet 10 pinos}', 'novo', 2),
  ('{Case Tablet 4 pinos}', 'novo', 20),
  ('{Case Tablet Tipo C}', 'novo', 6),
  ('{Carregador Tablet 4 Vias}', 'novo', 32),
  ('{Carregador Tablet 10 Vias (Roboflex)}', 'novo', 15),
  ('{Chicote MDVR}', 'novo', 4),
  ('{Chicote DashCAM}', 'novo', 14),
  ('{Extensão cameras DashCAM}', 'novo', 235),
  ('{Suporte Tablet}', 'novo', 28),
  ('{Plug Carregador Tablet 4 pinos}', 'novo', 43),
  ('{Plug Carregador Tablet 10 pinos}', 'novo', 11),
  ('{Chicote FMC150,"Chicote FMC130 / FMC150"}', 'novo', 36),
  ('{Chicote ECO 5}', 'novo', 49),
  ('{Chicote Pro5}', 'novo', 147),
  ('{Chicote FMC650}', 'novo', 136),
  ('{Chicote Galileo 7x / 10HUB}', 'novo', 27),
  ('{Rotograma falado,Galileo Rotograma falado}', 'novo', 84),
  ('{Antena GSM Macho}', 'novo', 221),
  ('{Antena Wifi}', 'novo', 8),
  ('{Antena GPS}', 'novo', 265),
  ('{Antena GSM Femea}', 'novo', 128),
  ('{Camera contexto DVR}', 'novo', 117),
  ('{Camera Fadiga DashCAM}', 'novo', 76),
  ('{Camera Fadiga DVR}', 'novo', 151),
  ('{Camera IP}', 'novo', 53),
  ('{Camera frontal (Adas) DVR}', 'novo', 85),
  ('{Monitor de alarme (SmartWach)}', 'novo', 91),
  ('{Cabo rede}', 'novo', 23),
  ('{Leitor RFID 125}', 'novo', 500),
  ('{"Leitor RFID 13,56"}', 'novo', 500),
  ('{"Leitor RFID 13,56 / 125"}', 'novo', 500);

create temp table _alvo (produto_id integer, condicao condicao_item, qtd integer) on commit drop;
create temp table _antes on commit drop as
  select e.local_id, e.produto_id, e.condicao, e.reservado_unidade_id, sum(e.delta)::integer as qtd
    from efeito_estoque e group by 1, 2, 3, 4 having sum(e.delta) <> 0;

do $$
declare v_nl integer; v_adm uuid; v_falta text; r record; v_mov bigint; v_n integer := 0; v_l integer := 0;
begin
  select id into v_nl from local where nome = 'Nova Lima' and tipo = 'estoque';
  if v_nl is null then raise exception 'Contagem: estoque Nova Lima não encontrado. Nada foi gravado.'; end if;
  select id into v_adm from usuario where perfil = 'admin' and ativo order by criado_em limit 1;
  if v_adm is null then raise exception 'Contagem: nenhum administrador ativo. Nada foi gravado.'; end if;

  -- cada linha precisa achar exatamente 1 produto pelo nome
  select string_agg(array_to_string(c.nomes, ' / ') || ' (' || n || ' encontrados)', '; ') into v_falta
    from (select c.nomes, (select count(*) from produto p where lower(p.nome) = any (select lower(x) from unnest(c.nomes) x)) as n
            from _contagem c) c where n <> 1;
  if v_falta is not null then raise exception 'Contagem: produto não encontrado pelo nome: %. Nada foi gravado.', v_falta; end if;
  select string_agg(p.nome, ', ') into v_falta from _contagem c join produto p on lower(p.nome) = any (select lower(x) from unnest(c.nomes) x)
   where not p.usa_chip and c.condicao <> 'novo';
  if v_falta is not null then raise exception 'Contagem: condição de chip em item sem chip: %', v_falta; end if;

  insert into _alvo
  select p.id, c.condicao::condicao_item, c.qtd from _contagem c
    join produto p on lower(p.nome) = any (select lower(x) from unnest(c.nomes) x);
  if exists (select 1 from _alvo group by produto_id, condicao having count(*) > 1) then
    raise exception 'Contagem: produto/condição repetido na lista';
  end if;

  -- diferença por local/produto/condição/reserva: tudo vai a 0, menos o livre de Nova Lima listado
  create temp table _dif on commit drop as
  select coalesce(a.local_id, v_nl) as local_id, coalesce(a.produto_id, t.produto_id) as produto_id,
         coalesce(a.condicao, t.condicao) as condicao, a.reservado_unidade_id,
         coalesce(t.qtd, 0) - coalesce(a.qtd, 0) as delta
    from _antes a
    full join (select v_nl as local_id, produto_id, condicao, qtd from _alvo) t
      on t.local_id = a.local_id and t.produto_id = a.produto_id and t.condicao = a.condicao and a.reservado_unidade_id is null
   where coalesce(t.qtd, 0) - coalesce(a.qtd, 0) <> 0;

  for r in select local_id from _dif group by local_id order by local_id loop
    insert into movimentacao (tipo, status, data, local_destino_id, observacao, criado_por)
    values ('AJUSTE', 'registrado', fn_hoje(), r.local_id, 'Contagem 10/12/2026', v_adm)
    returning id into v_mov;
    insert into movimentacao_item (movimentacao_id, produto_id, condicao, quantidade, reservado_unidade_id)
    select v_mov, produto_id, condicao, delta, reservado_unidade_id from _dif where local_id = r.local_id;
    get diagnostics v_n = row_count;
    v_l := v_l + 1;
    raise notice 'Contagem: ajuste % em % (% linhas)', v_mov, (select nome from local where id = r.local_id), v_n;
  end loop;
  if v_l = 0 then raise notice 'Contagem: saldos já iguais à contagem, nada gravado'; end if;

  perform fn_verificar_saldo(array(select id from local));
  if exists (select 1 from efeito_estoque e group by e.local_id, e.produto_id, e.condicao, e.reservado_unidade_id
              having sum(e.delta) <> coalesce((select qtd from _alvo t where t.produto_id = e.produto_id and t.condicao = e.condicao
                                                 and e.local_id = v_nl and e.reservado_unidade_id is null), 0)) then
    raise exception 'Contagem: conferência final não bateu';
  end if;
end $$;

-- ---------------------------------------------------------------- conferência
select p.nome as produto, case when p.usa_chip then fn_rotulo_chip(x.condicao::text) else '' end as "condição",
       x.antes, x.depois
  from (select coalesce(a.produto_id, d.produto_id) as produto_id, coalesce(a.condicao, d.condicao) as condicao,
               coalesce(a.qtd, 0) as antes, coalesce(d.qtd, 0) as depois
          from (select produto_id, condicao, qtd from _antes
                 where local_id = (select id from local where nome = 'Nova Lima' and tipo = 'estoque') and reservado_unidade_id is null) a
          full join (select e.produto_id, e.condicao, sum(e.delta)::integer as qtd from efeito_estoque e
                      where e.local_id = (select id from local where nome = 'Nova Lima' and tipo = 'estoque') and e.reservado_unidade_id is null
                      group by 1, 2 having sum(e.delta) <> 0) d
            on d.produto_id = a.produto_id and d.condicao = a.condicao) x
  join produto p on p.id = x.produto_id
 order by p.nome, x.condicao;

select 'técnicos' as onde,
       coalesce(sum(a.qtd) filter (where l.tipo = 'tecnico'), 0) as zerado,
       (select coalesce(sum(e.delta), 0) from efeito_estoque e join local l2 on l2.id = e.local_id where l2.tipo = 'tecnico') as saldo_agora
  from _antes a join local l on l.id = a.local_id
union all
select 'reservados (dedicados)', coalesce(sum(a.qtd) filter (where a.reservado_unidade_id is not null), 0),
       (select coalesce(sum(e.delta), 0) from efeito_estoque e where e.reservado_unidade_id is not null)
  from _antes a
union all
select 'outros estoques (livre)', coalesce(sum(a.qtd) filter (where l.tipo = 'estoque' and l.nome <> 'Nova Lima' and a.reservado_unidade_id is null), 0),
       (select coalesce(sum(e.delta), 0) from efeito_estoque e join local l2 on l2.id = e.local_id
         where l2.tipo = 'estoque' and l2.nome <> 'Nova Lima' and e.reservado_unidade_id is null)
  from _antes a join local l on l.id = a.local_id
union all
select 'transferências em trânsito (não mexidas)', count(*)::bigint, null
  from movimentacao where tipo = 'TRANSFERENCIA' and status = 'em_transito';

commit;
