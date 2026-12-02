-- Ajustes 12: tipo Separação (etapa Separados e definir_destino), Em compra aceito por admin/líder/operador,
-- perfil ServiceDesk (= agendamento + definir destino), rótulos Envio/Retirada/Separação.
-- Rode uma vez depois de atualizar_ajustes11.sql. Idempotente.
--  - Valores novos de enum (servicedesk, separado) entram antes do begin: o Postgres só usa valor novo depois do commit.
--  - solicitacao.origem_separacao: a solicitação nasceu como Separação (o tipo efetivo muda no definir_destino).
--  - Técnico: o banco continua aceitando o perfil (técnicos existentes e testes); só a tela deixa de oferecer.
--  - Saldo 0: a view saldo não esconde linhas zeradas; item que nunca teve movimento não tem linha (a tela junta com o catálogo).
alter type perfil_acesso add value if not exists 'servicedesk';
alter type status_solicitacao add value if not exists 'separado' before 'aguardando_nf';

begin;

alter table public.solicitacao add column if not exists origem_separacao boolean not null default false;
alter table public.solicitacao drop constraint if exists solicitacao_tipo_valido;
alter table public.solicitacao add constraint solicitacao_tipo_valido
  check (tipo in ('transferencia', 'enviar_cliente', 'enviar_dedicado', 'retirar_dedicado', 'legado',
                  'envio_dispositivo', 'separacao_retirada', 'separacao'));

create or replace function public.fn_rotulo_tipo_solicitacao(p text) returns text
language sql immutable set search_path = public as $$
  select case p when 'envio_dispositivo' then 'Envio' when 'separacao_retirada' then 'Retirada' when 'separacao' then 'Separação'
                when 'enviar_cliente' then 'Enviar ao cliente' when 'enviar_dedicado' then 'Enviar dedicado'
                when 'retirar_dedicado' then 'Retirar dedicado' when 'transferencia' then 'Pedido de transferência'
                else 'Solicitação' end
$$;

-- ---------------------------------------------------------------- Perfis: ServiceDesk vale como agendamento nas regras
create or replace function public.fn_perfil() returns perfil_acesso
language sql stable security definer set search_path = public as $$
  select case fn_perfil_efetivo()::text when 'lider_estoque' then 'operador'::perfil_acesso
                                      when 'servicedesk' then 'agendamento'::perfil_acesso
              else fn_perfil_efetivo() end
$$;

create or replace function public.definir_visualizacao(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_perfil text := nullif(btrim(coalesce(p->>'perfil','')), '');
  v_local integer := nullif(p->>'local_id','')::int;
  v_tec integer := nullif(p->>'tecnico_id','')::int;
begin
  if fn_perfil_real() is distinct from 'admin' then
    raise exception 'Só o administrador pode ver como outro perfil' using errcode = '42501';
  end if;

  if v_perfil is null or v_perfil = 'admin' then
    delete from visualizacao where usuario_id = auth.uid();
    insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
    values (auth.uid(), 'visualizacao', auth.uid()::text, 'VER_COMO', jsonb_build_object('perfil', 'admin'));
    return;
  end if;

  if v_perfil not in ('operador','lider_estoque','tecnico','consulta','agendamento','servicedesk') then
    raise exception 'Perfil inválido: use operador, lider_estoque, consulta, agendamento ou servicedesk';
  end if;
  if v_perfil in ('operador','lider_estoque','agendamento','servicedesk') then
    if v_local is null or not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'Escolha o estoque fixo (por exemplo, Nova Lima ou SBC)';
    end if;
    v_tec := null;
  elsif v_perfil = 'tecnico' then
    if v_tec is null or not exists (select 1 from tecnico where id = v_tec) then raise exception 'Escolha o técnico'; end if;
    if not exists (select 1 from local where tecnico_id = v_tec) then
      raise exception 'Este técnico não tem estoque (carro) cadastrado';
    end if;
    select l.base_id into v_local from local l where l.tecnico_id = v_tec order by l.id limit 1;
  else  -- consulta
    if v_local is not null and not exists (select 1 from local where id = v_local and tipo = 'estoque') then
      raise exception 'Escolha um estoque fixo';
    end if;
    v_tec := null;
  end if;

  insert into visualizacao (usuario_id, perfil, local_id, tecnico_id, atualizado_em)
  values (auth.uid(), v_perfil::perfil_acesso, v_local, v_tec, now())
  on conflict (usuario_id) do update
    set perfil = excluded.perfil, local_id = excluded.local_id, tecnico_id = excluded.tecnico_id, atualizado_em = now();
  insert into auditoria (usuario_id, tabela, registro_id, acao, depois)
  values (auth.uid(), 'visualizacao', auth.uid()::text, 'VER_COMO',
          jsonb_build_object('perfil', v_perfil, 'local_id', v_local, 'tecnico_id', v_tec));
end $$;

create or replace function public.fn_usuario_estoque_auto() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_local integer;
begin
  if not new.ativo or new.perfil::text not in ('operador', 'lider_estoque', 'agendamento', 'servicedesk') then return new; end if;
  if (select count(*) from local where tipo = 'estoque' and ativo) <> 1 then return new; end if;
  select id into v_local from local where tipo = 'estoque' and ativo;
  insert into usuario_local (usuario_id, local_id) values (new.id, v_local) on conflict do nothing;
  return new;
end $$;

-- ---------------------------------------------------------------- Em compra (inclui Separação) e itens sem estoque no checklist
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
   where s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'aberta'
     and s.origem_id is not null and l.livre < l.q
$$;

create or replace function public.fn_marcar_em_compra() returns trigger
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = new.solicitacao_id;
  if s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'aberta' then
    update solicitacao set em_compra_na_criacao = (fn_itens_faltando(s) <> '[]'::jsonb) where id = s.id;
  end if;
  return null;
end $$;

-- Itens pendentes (não entregues) sem saldo livre na origem, em aberta ou em produção (aviso "sem estoque" no checklist).
create or replace function public.fn_itens_sem_estoque(s solicitacao) returns jsonb
language sql stable security definer set search_path = public as $$
  with ped as (
    select produto_id, condicao::text as condicao, sum(quantidade) as q
      from solicitacao_item where solicitacao_id = s.id and reservado_unidade_id is null and not atendido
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
   where s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text in ('aberta','em_producao')
     and s.origem_id is not null and l.livre < l.q
$$;

create or replace function public.aceitar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer; v_falta jsonb; v_em_compra boolean;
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
  -- Em compra: admin, líder e operador aceitam; segue com o que tem (Encerrar parcialmente). O atender confere o saldo.
  v_falta := fn_itens_faltando(s);
  v_em_compra := v_falta <> '[]'::jsonb;
  update solicitacao set status = 'em_producao', prazo_producao = now() + interval '1 day', responsavel_id = auth.uid(),
                         aceita_em_compra = v_em_compra
   where id = p_id;
  if v_em_compra then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_id::text, 'ACEITA_EM_COMPRA', null, jsonb_build_object('itens_faltando', v_falta));
  end if;
end $$;

-- ---------------------------------------------------------------- Criar: + Separação (sem endereço e sem técnico)
create or replace function public.criar_solicitacao(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_tipo text := nullif(p->>'tipo',''); v_un integer := nullif(p->>'unidade_id','')::int;
  v_orig integer := nullif(p->>'origem_id','')::int; v_id bigint; v_v text;
  v_n integer := coalesce(jsonb_array_length(nullif(p->'itens','null'::jsonb)), 0);
  v_chamado text := nullif(btrim(p->>'chamado_url'), '');
  v_fin text := lower(nullif(btrim(p->>'finalidade'), ''));
  v_prazo date; v_total integer; v_sla jsonb;
  v_indef boolean := coalesce(nullif(p->>'endereco_indefinido','')::boolean, false);
  v_tec integer := nullif(p->>'retirada_tecnico_id','')::int;
  v_tec_nome text := nullif(btrim(p->>'retirada_tecnico_nome'), '');
  v_tec_nc boolean := coalesce(nullif(p->>'tecnico_nao_cadastrado','')::boolean, false);
  v_avulso text := nullif(btrim(p->>'cliente_avulso'), '');
begin
  if fn_perfil() is null or fn_perfil()::text not in ('agendamento','admin') then
    raise exception 'Só o agendamento e o administrador criam solicitação (transferência entre estoques é pedido de transferência)' using errcode = '42501';
  end if;
  if v_tipo is null or v_tipo not in ('envio_dispositivo','separacao_retirada','separacao') then
    raise exception 'Tipo de solicitação inválido: use envio_dispositivo, separacao_retirada ou separacao';
  end if;
  if v_un is null and v_avulso is null then raise exception 'Informe o cliente'; end if;
  if v_un is not null then
    if not exists (select 1 from unidade_cliente where id = v_un) then raise exception 'Informe o cliente'; end if;
    v_avulso := null;
  end if;
  if v_orig is null or not exists (select 1 from local where id = v_orig and tipo = 'estoque') then
    raise exception 'Informe o estoque de onde sai';
  end if;
  if v_fin is null or v_fin not in ('mobilizacao','manutencao') then
    raise exception 'Informe a finalidade: mobilizacao ou manutencao';
  end if;
  if v_chamado is not null and v_chamado !~* '^https?://' then
    raise exception 'O link do chamado deve começar com http:// ou https://';
  end if;
  if v_n = 0 then raise exception 'Informe ao menos um item'; end if;

  begin
    v_prazo := nullif(p->>'prazo','')::date;
  exception when others then raise exception 'Prazo inválido';
  end;
  if v_prazo is null then raise exception 'Informe o prazo'; end if;
  if v_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;

  if v_tipo = 'envio_dispositivo' then
    if not v_indef then
      select string_agg(r, ', ') into v_v from (values
        ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
        ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
       where nullif(btrim(p->>c.k), '') is null;
      if v_v is not null then
        raise exception 'Preencha os dados de envio (%) ou marque "Endereço ainda não definido"', v_v;
      end if;
    end if;
    v_tec := null; v_tec_nome := null; v_tec_nc := false;
  elsif v_tipo = 'separacao' then
    -- Separação: o destino (envio ou retirada) é definido depois, em definir_destino.
    v_indef := null; v_tec := null; v_tec_nome := null; v_tec_nc := false;
  else
    v_indef := null;
    if v_tec is not null then
      if not exists (select 1 from tecnico where id = v_tec and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = v_tec and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_tec_nome := null; v_tec_nc := false;
    elsif v_tec_nome is null and not v_tec_nc then
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    else
      v_tec_nc := true;
    end if;
  end if;

  insert into solicitacao (tipo, tecnico_id, origem_id, unidade_id, chamado_url, observacao, finalidade, prazo,
                           endereco_indefinido, envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento,
                           envio_bairro, envio_cidade, envio_uf, retirada_tecnico_id, retirada_tecnico_nome,
                           cliente_avulso, tecnico_nao_cadastrado, destinatario_documento, origem_separacao)
  select v_tipo, auth.uid(), v_orig, v_un, v_chamado, nullif(p->>'observacao',''), v_fin, v_prazo, v_indef,
         case when e then nullif(btrim(p->>'envio_remetente'), '') end, case when e then nullif(btrim(p->>'envio_cep'), '') end,
         case when e then nullif(btrim(p->>'envio_rua'), '') end, case when e then nullif(btrim(p->>'envio_numero'), '') end,
         case when e then nullif(btrim(p->>'envio_complemento'), '') end, case when e then nullif(btrim(p->>'envio_bairro'), '') end,
         case when e then nullif(btrim(p->>'envio_cidade'), '') end, case when e then upper(nullif(btrim(p->>'envio_uf'), '')) end,
         v_tec, v_tec_nome, v_avulso, v_tec_nc, case when e then nullif(btrim(p->>'destinatario_documento'), '') end,
         v_tipo = 'separacao'
    from (select v_tipo = 'envio_dispositivo' as e) x
  returning id into v_id;
  perform fn_gravar_itens_pedido(v_id, p->'itens', false);

  select string_agg(distinct pr.nome, ', ') into v_v
    from solicitacao_item i join produto pr on pr.id = i.produto_id
   where i.solicitacao_id = v_id and pr.usa_chip and i.condicao is null;
  if v_v is not null then raise exception 'Escolha o chip de: %', v_v; end if;

  select sum(quantidade) into v_total from solicitacao_item where solicitacao_id = v_id;
  v_sla := calcular_sla(v_total);
  update solicitacao set sla_dias = (v_sla->>'sla_dias')::int, sla_data = (v_sla->>'sla_data')::date where id = v_id;
  return v_id;
end $$;

-- ---------------------------------------------------------------- Separação concluída: Separação -> Separados
create or replace function public.fn_concluir_separacao(p_solicitacao bigint, p_parcial boolean, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp integer; v_antes uuid; v_novo uuid; v_total integer; v_marc integer;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador, operador ou líder de estoque concluem a separação' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo not in ('envio_dispositivo','separacao_retirada','separacao') then
    raise exception 'Só Envio, Retirada e Separação têm a etapa Separação concluída';
  end if;
  if s.status::text <> 'em_producao' then raise exception 'A solicitação não está em produção'; end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de origem (%) dá andamento a esta solicitação',
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;
  if s.responsavel_id is not null and s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode concluir a separação. Assuma a solicitação.' using errcode = '42501';
  end if;
  -- Linhas já entregues (atendido) ficam fora: valem só as pendentes.
  select count(*), count(*) filter (where separado) into v_total, v_marc
    from solicitacao_item where solicitacao_id = p_solicitacao and not atendido;
  if p_parcial then
    if v_marc = 0 then raise exception 'Marque pelo menos 1 item para encerrar parcialmente'; end if;
    if v_marc = v_total then raise exception 'Todos os itens estão marcados: use Separação concluída'; end if;
  elsif v_marc < v_total then
    raise exception 'Marque todos os itens como separados antes de concluir';
  end if;

  v_antes := coalesce(s.responsavel_id, auth.uid());
  v_novo := coalesce(fn_lider_estoque(), v_antes);
  update solicitacao
     set status = (case s.tipo when 'envio_dispositivo' then 'aguardando_nf' when 'separacao' then 'separado' else 'aguardando_retirada' end)::status_solicitacao,
         separado_por = auth.uid(), separado_em = now(), responsavel_id = v_novo,
         parcial = p_parcial, primeira_separacao_em = coalesce(primeira_separacao_em, now())
   where id = p_solicitacao;
  if p_parcial then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_solicitacao::text, 'SEPARACAO_PARCIAL', null,
            jsonb_build_object('itens', v_marc, 'total', v_total, 'motivo', nullif(btrim(p_motivo), '')));
  end if;
  if v_novo is distinct from v_antes then
    insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
    values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL_LIDER',
            jsonb_build_object('responsavel_id', v_antes), jsonb_build_object('responsavel_id', v_novo));
  end if;
end $$;

-- ---------------------------------------------------------------- Definir destino (agendamento, ServiceDesk, líder ou admin)
-- p_destino 'retirada': técnico (p_tecnico_id cadastrado com carro, ou não cadastrado com nome opcional) e prazo obrigatórios
--   -> tipo separacao_retirada, aguardando_retirada.
-- p_destino 'envio': p_endereco {envio_remetente, envio_cep, envio_rua, envio_numero, envio_complemento?, envio_bairro?,
--   envio_cidade, envio_uf, destinatario_documento?} obrigatório -> tipo envio_dispositivo, aguardando_nf. p_prazo opcional.
create or replace function public.definir_destino(p_solicitacao bigint, p_destino text, p_tecnico_id integer default null,
                                                  p_tecnico_nome text default null, p_tecnico_nao_cadastrado boolean default false,
                                                  p_prazo date default null, p_endereco jsonb default null) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_dest text := lower(nullif(btrim(p_destino), '')); v_nome text := nullif(btrim(p_tecnico_nome), '');
        v_e jsonb := coalesce(p_endereco, '{}'::jsonb); v_falta text; v_nc boolean;
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque','agendamento','servicedesk') then
    raise exception 'Só agendamento, ServiceDesk, líder de estoque ou administrador definem o destino' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'separacao' or s.status::text <> 'separado' then raise exception 'A solicitação não está em Separados'; end if;
  if p_prazo is not null and p_prazo < fn_hoje() then raise exception 'O prazo não pode ser no passado'; end if;

  if v_dest = 'retirada' then
    if p_tecnico_id is not null then
      if not exists (select 1 from tecnico where id = p_tecnico_id and ativo) then raise exception 'Técnico inválido'; end if;
      if not exists (select 1 from local where tecnico_id = p_tecnico_id and tipo = 'tecnico') then
        raise exception 'Este técnico não tem estoque (carro) cadastrado';
      end if;
      v_nome := null; v_nc := false;
    elsif coalesce(p_tecnico_nao_cadastrado, false) or v_nome is not null then
      v_nc := true;
    else
      raise exception 'Informe o técnico que vai retirar (ou marque Técnico não cadastrado)';
    end if;
    if p_prazo is null then raise exception 'Informe o prazo da retirada'; end if;
    update solicitacao set tipo = 'separacao_retirada', status = 'aguardando_retirada', prazo = p_prazo,
                           retirada_tecnico_id = p_tecnico_id, retirada_tecnico_nome = v_nome, tecnico_nao_cadastrado = v_nc,
                           endereco_indefinido = null
     where id = p_solicitacao;
  elsif v_dest = 'envio' then
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', 'envio_remetente'), ('CEP', 'envio_cep'), ('rua', 'envio_rua'), ('número', 'envio_numero'),
      ('cidade', 'envio_cidade'), ('UF', 'envio_uf')) as c(r, k)
     where nullif(btrim(v_e->>c.k), '') is null;
    if v_falta is not null then raise exception 'Preencha o endereço de envio (%)', v_falta; end if;
    update solicitacao set tipo = 'envio_dispositivo', status = 'aguardando_nf', prazo = coalesce(p_prazo, prazo),
                           endereco_indefinido = false,
                           envio_remetente = btrim(v_e->>'envio_remetente'), envio_cep = btrim(v_e->>'envio_cep'),
                           envio_rua = btrim(v_e->>'envio_rua'), envio_numero = btrim(v_e->>'envio_numero'),
                           envio_complemento = nullif(btrim(v_e->>'envio_complemento'), ''),
                           envio_bairro = nullif(btrim(v_e->>'envio_bairro'), ''),
                           envio_cidade = btrim(v_e->>'envio_cidade'), envio_uf = upper(btrim(v_e->>'envio_uf')),
                           destinatario_documento = nullif(btrim(v_e->>'destinatario_documento'), ''),
                           retirada_tecnico_id = null, retirada_tecnico_nome = null, tecnico_nao_cadastrado = false
     where id = p_solicitacao;
  else
    raise exception 'Destino inválido: use retirada ou envio';
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'DESTINO_DEFINIDO', jsonb_build_object('status', 'separado'),
          jsonb_build_object('destino', v_dest, 'tecnico_id', p_tecnico_id, 'tecnico_nome', v_nome, 'prazo', p_prazo));
end $$;

-- ---------------------------------------------------------------- atender: Separação não encerra direto
create or replace function public.atender_solicitacao(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  s solicitacao; v_mov bigint; v_status text; v_qtd integer; v_itens jsonb; v_resp integer; v_un integer; v_ded jsonb; v_falta text;
  v_obs text := coalesce(nullif(p->>'observacao',''), null);
  v_rastreio text := nullif(btrim(p->>'codigo_rastreio'), '');
  v_concluir boolean := coalesce(current_setting('estoque.concluir_envio', true), '') = 'on'
                        or coalesce(current_setting('estoque.confirmar_retirada', true), '') = 'on';
begin
  if fn_perfil()::text not in ('admin','operador') or fn_perfil() is null then
    raise exception 'Só administrador e operador atendem solicitações' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo = 'separacao' then
    raise exception 'Separação: conclua a separação e defina o destino (envio ou retirada)';
  end if;
  -- Envio de dispositivo só encerra por concluir_envio (líder de estoque ou administrador, com NF).
  if s.tipo = 'envio_dispositivo' and not v_concluir then
    raise exception 'Envio de dispositivo: use Separação concluída e depois Concluir envio (líder de estoque ou administrador)';
  end if;
  -- Separação para retirada só encerra por confirmar_retirada (líder de estoque ou administrador).
  if s.tipo = 'separacao_retirada' and not v_concluir then
    raise exception 'Retirada: use Separação concluída e depois Confirmar retirada (líder de estoque ou administrador)';
  end if;
  if s.status::text not in ('aberta','em_producao','aguardando_nf','aguardando_retirada') then raise exception 'Solicitação já encerrada'; end if;
  if v_concluir then
    if s.status::text not in ('aguardando_nf','aguardando_retirada') then raise exception 'A separação ainda não foi concluída'; end if;
  elsif s.tipo <> 'legado' and s.status::text <> 'em_producao' then
    raise exception 'Aceite a solicitação antes de atender';
  end if;
  v_resp := fn_local_responsavel(s);
  if not fn_pode_operar_local(v_resp) then
    raise exception 'Só quem opera o estoque de % (%) dá andamento a esta solicitação',
      case when s.tipo = 'retirar_dedicado' then 'destino' else 'origem' end,
      coalesce((select nome from local where id = v_resp), '?') using errcode = '42501';
  end if;

  -- Só o responsável encerra. Sem responsável (antigas): quem encerra vira o responsável.
  if v_concluir then
    null;  -- concluir_envio: líder de estoque ou administrador
  elsif s.responsavel_id is null then
    update solicitacao set responsavel_id = auth.uid() where id = p_id;
    s.responsavel_id := auth.uid();
  elsif s.responsavel_id <> auth.uid() then
    raise exception 'Só o responsável pode encerrar. Assuma a solicitação para encerrar.' using errcode = '42501';
  end if;

  -- Separação para retirada: todos os itens marcados no checklist.
  if s.tipo = 'separacao_retirada' then
    if not s.parcial and exists (select 1 from solicitacao_item where solicitacao_id = p_id and not separado and not atendido) then
      raise exception 'Marque todos os itens como separados antes de concluir';
    end if;
end if;

  -- Envio de dispositivo: rastreio e endereço completos para encerrar.
  if s.tipo = 'envio_dispositivo' then
    if v_rastreio is null then raise exception 'Informe o código de rastreio'; end if;
    if coalesce(s.endereco_indefinido, false) then
      update solicitacao set
        endereco_indefinido = false,
        envio_remetente = nullif(btrim(p->>'envio_remetente'), ''), envio_cep = nullif(btrim(p->>'envio_cep'), ''),
        envio_rua = nullif(btrim(p->>'envio_rua'), ''), envio_numero = nullif(btrim(p->>'envio_numero'), ''),
        envio_complemento = nullif(btrim(p->>'envio_complemento'), ''), envio_bairro = nullif(btrim(p->>'envio_bairro'), ''),
        envio_cidade = nullif(btrim(p->>'envio_cidade'), ''), envio_uf = upper(nullif(btrim(p->>'envio_uf'), ''))
       where id = p_id
      returning * into s;
    end if;
    select string_agg(r, ', ') into v_falta from (values
      ('remetente', s.envio_remetente), ('CEP', s.envio_cep), ('rua', s.envio_rua), ('número', s.envio_numero),
      ('cidade', s.envio_cidade), ('UF', s.envio_uf)) as c(r, v)
     where c.v is null;
    if v_falta is not null then raise exception 'Preencha o endereço de entrega (%) para encerrar o envio', v_falta; end if;
  end if;

  if s.tipo = 'legado' then
    if s.origem_id is null or s.destino_id is null then raise exception 'Pedido sem origem ou destino'; end if;
    select jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', reservar_para_unidade_id,
                                        'reservado_unidade_id', reservado_unidade_id,
                                        'condicao', coalesce(p->'chips'->>(id::text),
                                                             p->'chips'->>(produto_id::text || '|' || coalesce(reservar_para_unidade_id::text, '')),
                                                             condicao::text, 'novo')))
      into v_itens from solicitacao_item where solicitacao_id = p_id
         and not atendido and (not v_concluir or separado);
    v_mov := criar_transferencia(p || jsonb_build_object('origem_id', s.origem_id, 'destino_id', s.destino_id, 'itens', v_itens));

  else
    select coalesce(jsonb_agg(jsonb_build_object('produto_id', produto_id, 'quantidade', quantidade,
                                        'reservar_para_unidade_id', case when s.tipo = 'retirar_dedicado' then s.unidade_id
                                                                         else reservar_para_unidade_id end,
                                        'condicao', coalesce(p->'chips'->>(id::text), condicao::text, 'novo'))), '[]'::jsonb)
      into v_itens from solicitacao_item where solicitacao_id = p_id
         and not atendido and (not v_concluir or separado);

    if s.tipo = 'transferencia' then
      for v_un in select unidade_id from solicitacao_dedicado where solicitacao_id = p_id order by unidade_id loop
        v_ded := fn_itens_dedicado(s.origem_id, v_un);
        if v_ded = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(v_un), (select nome from local where id = s.origem_id);
        end if;
        v_itens := v_itens || v_ded;
      end loop;
      if nullif(p->>'modo_envio','') is null then raise exception 'Informe o meio de envio'; end if;
      v_mov := criar_transferencia(jsonb_build_object(
        'origem_id', s.origem_id, 'destino_id', s.destino_id, 'data', p->>'data', 'modo_envio', p->>'modo_envio',
        'codigo_rastreio', p->>'codigo_rastreio', 'prazo_chegada', p->>'prazo_chegada',
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      update movimentacao set chamado_url = s.chamado_url where id = v_mov;

    elsif s.tipo = 'separacao_retirada' and s.retirada_tecnico_id is not null then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'ENVIO_TECNICO', 'local_id', s.origem_id, 'tecnico_id', s.retirada_tecnico_id, 'modo_envio', 'tecnico',
        'data', p->>'data', 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    elsif s.tipo = 'separacao_retirada' then
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data', 'modo_envio', 'tecnico', 'tecnico_nao_cadastrado', true, 'tecnico_nome', s.retirada_tecnico_nome,
        'finalidade', s.finalidade, 'chamado_url', s.chamado_url,
        'observacao', concat_ws(E'\n', 'Retirado por: ' || coalesce(s.retirada_tecnico_nome || ' (sem cadastro)', 'técnico não cadastrado'),
                                s.observacao, v_obs),
        'itens', v_itens));

    elsif s.tipo in ('enviar_cliente','enviar_dedicado','envio_dispositivo') then
      if s.tipo = 'enviar_dedicado' then
        v_itens := fn_itens_dedicado(s.origem_id, s.unidade_id);
        if v_itens = '[]'::jsonb then
          raise exception 'Não há mais estoque dedicado de % em %', fn_nome_unidade(s.unidade_id), (select nome from local where id = s.origem_id);
        end if;
      end if;
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'SAIDA_CLIENTE', 'local_id', s.origem_id, 'unidade_id', s.unidade_id, 'cliente_avulso', s.cliente_avulso,
        'data', p->>'data',
        'modo_envio', case when s.tipo = 'envio_dispositivo' then coalesce(nullif(p->>'modo_envio',''), 'correios') else p->>'modo_envio' end,
        'tecnico_id', p->>'tecnico_id', 'codigo_rastreio', p->>'codigo_rastreio',
        'finalidade', case when s.tipo = 'envio_dispositivo' then s.finalidade end,
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));

    else  -- retirar_dedicado: o material chegou ao destino; entra como devolução já dedicada à unidade
      perform set_config('estoque.retirar_dedicado', 'on', true);
      v_mov := registrar_movimentacao(jsonb_build_object(
        'tipo', 'DEVOLUCAO_CLIENTE', 'local_id', s.destino_id, 'unidade_id', s.unidade_id, 'data', p->>'data',
        'chamado_url', s.chamado_url, 'observacao', concat_ws(E'\n', s.observacao, v_obs), 'itens', v_itens));
      perform set_config('estoque.retirar_dedicado', '', true);
    end if;
  end if;

  -- Marca as linhas entregues; sobrando alguma, fica encerrada parcialmente.
  update solicitacao_item set atendido = true, atendido_em = now(), atendido_movimentacao_id = v_mov
   where solicitacao_id = p_id and not atendido and (not v_concluir or separado);
  get diagnostics v_qtd = row_count;
  if v_concluir and v_qtd = 0 then raise exception 'Nenhum item separado para entregar'; end if;
  v_status := case when exists (select 1 from solicitacao_item where solicitacao_id = p_id and not atendido)
                   then 'encerrada_parcial' else 'atendida' end;
  if v_concluir then
    insert into solicitacao_entrega (solicitacao_id, movimentacao_id, itens, total, parcial, por)
    values (p_id, v_mov, v_qtd, (select count(*) from solicitacao_item where solicitacao_id = p_id),
            v_status = 'encerrada_parcial', auth.uid());
  end if;
  update solicitacao set status = v_status::status_solicitacao, movimentacao_id = v_mov, parcial = false where id = p_id;
  return v_mov;
end $$;

-- ---------------------------------------------------------------- Voltar etapa: Separados -> em produção; destino desfeito -> Separados
create or replace function public.voltar_etapa(p_solicitacao bigint, p_motivo text default null) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_para text; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text = 'encerrada_parcial' then raise exception 'Encerrada parcialmente: use Retomar restante'; end if;
  if s.status::text in ('atendida','cancelada') then raise exception 'Solicitação encerrada não volta etapa'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())
          or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
              and coalesce(fn_perfil_efetivo()::text in ('agendamento','servicedesk'), false))) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável volta a etapa' using errcode = '42501';
  end if;

  if s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada') then
    -- Nasceu como Separação: desfaz o destino e volta para Separados (a separação e o responsável continuam).
    v_para := 'separado';
    v_resp := s.responsavel_id;
    update solicitacao set status = 'separado', tipo = 'separacao',
                           nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                           nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null
     where id = p_solicitacao;
  elsif s.status::text in ('separado','aguardando_nf','aguardando_retirada') then
    -- Volta para a separação: o responsável volta a ser quem separou; o checklist continua marcado.
    -- A NF já anexada continua no Storage, mas sai da solicitação.
    v_para := 'em_producao';
    v_resp := coalesce(s.separado_por, s.responsavel_id);
    update solicitacao set status = 'em_producao', responsavel_id = v_resp, separado_por = null, separado_em = null,
                           nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                           nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null, parcial = false,
                           primeira_separacao_em = case when exists (select 1 from solicitacao_item where solicitacao_id = p_solicitacao and atendido)
                                                        then primeira_separacao_em end
     where id = p_solicitacao;
  elsif s.status::text = 'em_producao' then
    -- Desfaz o aceite: sem responsável e com o checklist desmarcado.
    v_para := 'aberta';
    v_resp := null;
    update solicitacao set status = 'aberta', responsavel_id = null, aceito_por = null, aceito_em = null,
                           prazo_producao = null, aceita_em_compra = false
     where id = p_solicitacao;
    update solicitacao_item set separado = false, separado_por = null, separado_em = null where solicitacao_id = p_solicitacao and not atendido;
  else
    raise exception 'A solicitação já está na primeira etapa';
  end if;

  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'VOLTAR_ETAPA',
          jsonb_build_object('status', s.status::text, 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', v_para, 'responsavel_id', v_resp, 'motivo', nullif(btrim(p_motivo), '')));
end $$;

create or replace function public.fn_eventos_solicitacao(p_sol bigint)
returns table (quando timestamptz, usuario_id uuid, acao text, antes jsonb, depois jsonb)
language sql stable security definer set search_path = public as $$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA','NF_SOLICITADA','SEPARACAO_PARCIAL','RETOMAR_RESTANTE','DESTINO_DEFINIDO')
$$;

-- Retomar o restante de uma Separação: o restante volta a ser Separação (o destino é definido de novo).
create or replace function public.retomar_restante(p_solicitacao bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'encerrada_parcial' then raise exception 'A solicitação não está encerrada parcialmente'; end if;
  if not (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
          or (s.responsavel_id is not null and s.responsavel_id = auth.uid())) then
    raise exception 'Só o líder de estoque, o administrador ou o responsável retoma o restante' using errcode = '42501';
  end if;
  -- As entregas anteriores (movimentações, NFs e rastreios) ficam em solicitacao_entrega e na auditoria.
  v_resp := coalesce(s.separado_por, auth.uid());
  update solicitacao set status = 'em_producao', responsavel_id = v_resp,
                         tipo = case when origem_separacao then 'separacao' else tipo end, parcial = false, movimentacao_id = null,
                         separado_por = null, separado_em = null,
                         nf_numero = null, nf_arquivo = null, nf_anexada_por = null, nf_anexada_em = null,
                         nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null
   where id = p_solicitacao;
  update solicitacao_item set separado = false, separado_por = null, separado_em = null
   where solicitacao_id = p_solicitacao and not atendido;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RETOMAR_RESTANTE',
          jsonb_build_object('status', 'encerrada_parcial', 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', 'em_producao', 'responsavel_id', v_resp));
end $$;

-- ---------------------------------------------------------------- Cancelar e trocar responsável: + separado
create or replace function public.fn_pode_cancelar(s solicitacao) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial')
    and (fn_perfil()::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = auth.uid())), false)
$$;

create or replace function public.cancelar_solicitacao(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao;
begin
  select * into s from solicitacao where id = p_id for update;
  if not found or s.status::text not in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial') then
    raise exception 'Solicitação não está em andamento';
  end if;
  if not fn_pode_cancelar(s) then
    raise exception 'Só o responsável ou o administrador pode cancelar.' using errcode = '42501';
  end if;
  update solicitacao set status = 'cancelada' where id = p_id;
end $$;

create or replace function public.definir_responsavel(p_solicitacao bigint, p_usuario uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text not in ('admin','operador','lider_estoque') then
    raise exception 'O responsável precisa ser administrador, operador ou líder de estoque ativo';
  end if;
  if s.status::text = 'aguardando_nf' and u.perfil::text <> 'lider_estoque' then
    raise exception 'Em Aguardando NF o responsável é o líder de estoque.';
  end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $$;

-- ---------------------------------------------------------------- Views (colunas novas no fim)
create or replace view operacao_linha_tempo with (security_invoker = true) as
  select s.id as solicitacao_id, null::bigint as movimentacao_id, 'aberta'::text as evento, s.criado_em as quando, 1 as ordem,
         s.tecnico_id as usuario_id, fn_nome_usuario(s.tecnico_id) as usuario_nome,
         fn_rotulo_tipo_solicitacao(s.tipo) as detalhe,
         null::text as tipo_movimento, null::text as origem_nome, null::text as destino_nome, null::jsonb as itens, null::text as codigo_rastreio, null::text as cliente_avulso, null::text as nf_arquivo
    from solicitacao s
  union all
  select s.id, null, 'em_compra', s.criado_em, 2, null, null, 'Item sem estoque: foi para compra', null, null, null, null, null, null, null
    from solicitacao s where s.em_compra_na_criacao
  union all
  select s.id, null, 'aceita', s.aceito_em, 3, s.aceito_por, fn_nome_usuario(s.aceito_por),
         'Responsável: ' || coalesce(fn_nome_usuario(s.aceito_por), '?')
           || case when s.aceita_em_compra then ' (aceita em compra)' else '' end, null, null, null, null, null, null, null
    from solicitacao s where s.aceito_em is not null
  union all
  select s.id, null, 'responsavel_trocado', t.quando, 4, t.usuario_id, fn_nome_usuario(t.usuario_id),
         'Responsável: ' || coalesce(fn_nome_usuario(t.antes), '—') || ' → ' || coalesce(fn_nome_usuario(t.depois), '—'),
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_trocas_responsavel(s.id) t
  union all
  select s.id, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join solicitacao s on s.movimentacao_id = m.id
                            or s.id = (select e.solicitacao_id from solicitacao_entrega e where e.movimentacao_id = m.id)
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  select s.id, null, 'finalizada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Finalizado por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?')
           || case when s.responsavel_id is not null and s.finalizado_por is distinct from s.responsavel_id
                   then ' (responsável: ' || coalesce(fn_nome_usuario(s.responsavel_id), '?') || ')' else '' end,
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.nf_anexada_em is null and s.tipo <> 'separacao_retirada'
  union all
  select s.id, null, 'separacao_concluida', s.separado_em, 4, s.separado_por, fn_nome_usuario(s.separado_por),
         'Separação concluída por ' || coalesce(fn_nome_usuario(s.separado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.separado_em is not null and not s.parcial and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'envio_concluido', s.nf_anexada_em, 6, s.nf_anexada_por, fn_nome_usuario(s.nf_anexada_por),
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?'),
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
  union all
  select s.id, null, 'retirada_confirmada', s.finalizado_em, 6, s.finalizado_por, fn_nome_usuario(s.finalizado_por),
         'Retirada confirmada por ' || coalesce(fn_nome_usuario(s.finalizado_por), '?') || ' (técnico '
           || coalesce((select t.nome from tecnico t where t.id = s.retirada_tecnico_id),
                       s.retirada_tecnico_nome || ' (sem cadastro)', 'não cadastrado') || ')',
         null, null, null, null, null, null, null
    from solicitacao s where s.finalizado_em is not null and s.tipo = 'separacao_retirada'
  union all
  select s.id, null, case e.acao when 'VOLTAR_ETAPA' then 'voltou_etapa' when 'NF_SOLICITADA' then 'nf_solicitada'
              when 'SEPARACAO_PARCIAL' then 'separacao_parcial' when 'RETOMAR_RESTANTE' then 'restante_retomado'
              when 'DESTINO_DEFINIDO' then 'destino_definido' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'DESTINO_DEFINIDO' then 5 when 'NF_SOLICITADA' then 5 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'DESTINO_DEFINIDO'
              then 'Destino definido: ' || case e.depois->>'destino' when 'retirada' then 'Retirada' else 'Envio' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'RETOMAR_RESTANTE'
              then 'Restante retomado, por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'NF_SOLICITADA'
              then case when coalesce((e.depois->>'nf_solicitada')::boolean, false) then 'NF solicitada' else 'NF solicitada desmarcada' end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
              when e.acao = 'VOLTAR_ETAPA'
              then 'Voltou para ' || case e.depois->>'status' when 'aberta' then 'Aberta' when 'em_producao' then 'Em produção' when 'separado' then 'Separados'
                                                               else coalesce(e.depois->>'status', '?') end
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              else 'Responsável: ' || coalesce(fn_nome_usuario(nullif(e.antes->>'responsavel_id', '')::uuid), '—') || ' → '
                   || coalesce(fn_nome_usuario(nullif(e.depois->>'responsavel_id', '')::uuid), '—') || ', ao concluir a separação'
         end,
         null, null, null, null, null, null, null
    from solicitacao s cross join lateral fn_eventos_solicitacao(s.id) e
  union all
  select s.id, e.movimentacao_id, 'entrega_parcial', e.em, 6, e.por, fn_nome_usuario(e.por),
         'Entrega parcial: ' || e.itens || ' de ' || e.total || ' itens'
           || coalesce(' · NF nº ' || e.nf_numero, '') || ', por ' || coalesce(fn_nome_usuario(e.por), '?'),
         null, null, null, null, e.codigo_rastreio, null, e.nf_arquivo
    from solicitacao_entrega e join solicitacao s on s.id = e.solicitacao_id where e.parcial
  union all
  select s.id, null, 'cancelada', s.cancelado_em, 6, s.cancelado_por, fn_nome_usuario(s.cancelado_por),
         'Cancelado por ' || coalesce(fn_nome_usuario(s.cancelado_por), '?'), null, null, null, null, null, null, null
    from solicitacao s where s.cancelado_em is not null;
revoke all on operacao_linha_tempo from public, anon, authenticated;
grant select on operacao_linha_tempo to authenticated;

create or replace view solicitacao_acoes with (security_invoker = true) as
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and fn_itens_faltando(s) <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and fn_perfil()::text in ('admin','operador')
          and fn_pode_operar_local(fn_local_responsavel(s))) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and fn_perfil()::text in ('admin','operador') and fn_pode_operar_local(fn_local_responsavel(s))
          and (s.responsavel_id is null or s.responsavel_id = auth.uid()) and s.tipo not in ('envio_dispositivo','separacao_retirada','separacao')) as pode_atender,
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
       s.chamado_url,
       s.aceito_em,
       s.aceito_por,
       fn_nome_usuario(s.aceito_por) as aceito_por_nome,
       s.sla_dias,
       s.sla_data,
       s.unidade_id,
       s.criado_em,
       fn_nome_usuario(s.tecnico_id) as criado_por_nome,
       (select m.codigo_rastreio from movimentacao m where m.id = s.movimentacao_id) as codigo_rastreio,
       s.cliente_avulso,
       s.tecnico_nao_cadastrado,
       (s.responsavel_id is not null and s.responsavel_id = auth.uid()) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada') and fn_perfil()::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
       s.nf_numero,
       s.nf_arquivo,
       fn_nome_usuario(s.nf_anexada_por) as nf_anexada_por_nome,
       s.nf_anexada_em,
       s.separado_por,
       fn_nome_usuario(s.separado_por) as separado_por_nome,
       s.separado_em,
       case when s.sla_data is null or coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) is null then null
            else (coalesce(s.primeira_separacao_em, s.separado_em, s.finalizado_em) at time zone 'America/Sao_Paulo')::date <= s.sla_data end as sla_cumprido,
       s.destinatario_documento,
       fn_pode_editar_envio(s) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid())
               or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
                   and coalesce(fn_perfil_efetivo()::text in ('agendamento','servicedesk'), false)))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and fn_perfil()::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = auth.uid())) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and fn_perfil() is not null
          and (coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = auth.uid()))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos,
       (s.status::text = 'separado'
          and coalesce(fn_perfil_efetivo()::text in ('admin','lider_estoque','agendamento','servicedesk'), false)) as pode_definir_destino,
       s.origem_separacao,
       fn_itens_sem_estoque(s) as itens_sem_estoque
  from solicitacao s;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.fn_itens_sem_estoque(solicitacao), public.definir_destino(bigint, text, integer, text, boolean, date, jsonb)
  from public, anon;
grant execute on function public.fn_itens_sem_estoque(solicitacao), public.definir_destino(bigint, text, integer, text, boolean, date, jsonb),
  public.fn_itens_faltando(solicitacao), public.aceitar_solicitacao(bigint), public.criar_solicitacao(jsonb),
  public.atender_solicitacao(bigint, jsonb), public.voltar_etapa(bigint, text), public.fn_eventos_solicitacao(bigint),
  public.retomar_restante(bigint), public.cancelar_solicitacao(bigint), public.fn_pode_cancelar(solicitacao),
  public.definir_responsavel(bigint, uuid), public.definir_visualizacao(jsonb), public.concluir_separacao(bigint),
  public.concluir_separacao_parcial(bigint, text) to authenticated;
revoke execute on function public.fn_concluir_separacao(bigint, boolean, text) from public, anon, authenticated;

commit;
