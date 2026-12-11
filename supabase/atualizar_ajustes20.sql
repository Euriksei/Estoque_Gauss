-- Ajustes 20: nova etapa "Em transporte" no Envio (envio_dispositivo).
-- Rode uma vez depois de atualizar_ajustes19.sql. Idempotente.
--  - Fluxo do Envio: ... -> aguardando_nf -> concluir_envio -> em_transporte -> concluir_transporte -> atendida
--    (ou encerrada_parcial, se o envio foi parcial). Retirada e Separação não mudam.
--  - concluir_envio continua igual (NF, arquivo, rastreio) e DEBITA o estoque na hora; a solicitação fica em_transporte
--    com status_apos_transporte = o status final que ela teria.
--  - concluir_transporte(p_solicitacao, p_observacao): só admin e líder de estoque; não mexe em estoque.
--  - Em transporte: não volta etapa, não cancela, não edita, não troca item (como atendida). O responsável continua o
--    líder (mesma regra do Aguardando NF); a obs. do estoque ainda pode ser escrita. O chamado continua em uso.
--  - O valor novo do enum entra antes do begin: o Postgres só deixa usar um valor novo depois do commit.
alter type status_solicitacao add value if not exists 'em_transporte' before 'atendida';

begin;

-- ---------------------------------------------------------------- Colunas
alter table public.solicitacao add column if not exists status_apos_transporte status_solicitacao;
alter table public.solicitacao add column if not exists transporte_parcial boolean not null default false;
alter table public.solicitacao add column if not exists enviado_transporte_em timestamptz;
alter table public.solicitacao add column if not exists enviado_transporte_por uuid;
alter table public.solicitacao add column if not exists transporte_rastreio text;
alter table public.solicitacao add column if not exists transporte_concluido_em timestamptz;
alter table public.solicitacao add column if not exists transporte_concluido_por uuid;
alter table public.solicitacao add column if not exists transporte_observacao text;

-- ---------------------------------------------------------------- Funções alteradas
CREATE OR REPLACE FUNCTION public.concluir_envio(p_solicitacao bigint, p_nf_numero text, p_nf_arquivo text, p_rastreio text, p_endereco jsonb DEFAULT NULL::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s solicitacao; v_mov bigint; v_final text;
  v_nf text := nullif(btrim(p_nf_numero), '');
  v_arq text := nullif(btrim(p_nf_arquivo), '');
  v_ras text := nullif(btrim(p_rastreio), '');
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque') then
    raise exception 'Só o líder de estoque ou o administrador conclui o envio' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.tipo <> 'envio_dispositivo' then raise exception 'Só envio de dispositivo é concluído com NF'; end if;
  if s.status::text <> 'aguardando_nf' then raise exception 'A solicitação não está aguardando NF'; end if;
  if v_nf is null then raise exception 'Informe o número da NF'; end if;
  if v_ras is null then raise exception 'Informe o código de rastreio'; end if;
  if v_arq is null or v_arq not like 'solicitacao/' || s.id || '/%'
     or not exists (select 1 from storage.objects o where o.bucket_id = 'notas-fiscais' and o.name = v_arq) then
    raise exception 'Anexe a NF (PDF ou imagem) antes de concluir';
  end if;

  perform set_config('estoque.concluir_envio', 'on', true);
  v_mov := atender_solicitacao(p_solicitacao, coalesce(p_endereco, '{}'::jsonb) || jsonb_build_object('codigo_rastreio', v_ras));
  perform set_config('estoque.concluir_envio', '', true);

  -- O estoque já foi debitado (o item saiu); a solicitação fica Em transporte até o líder/admin concluir o transporte.
  select status::text into v_final from solicitacao where id = p_solicitacao;
  update solicitacao set nf_numero = v_nf, nf_arquivo = v_arq, nf_anexada_por = auth.uid(), nf_anexada_em = now(),
                         status = 'em_transporte', status_apos_transporte = v_final::status_solicitacao,
                         transporte_parcial = (v_final = 'encerrada_parcial'),
                         enviado_transporte_em = now(), enviado_transporte_por = auth.uid(), transporte_rastreio = v_ras,
                         transporte_concluido_em = null, transporte_concluido_por = null, transporte_observacao = null,
                         finalizado_por = null, finalizado_em = null
   where id = p_solicitacao;
  update movimentacao set numero_nf = v_nf, nf_arquivo = v_arq where id = v_mov;
  update solicitacao_entrega set nf_numero = v_nf, nf_arquivo = v_arq, codigo_rastreio = v_ras where movimentacao_id = v_mov;
  return v_mov;
end $function$
;

CREATE OR REPLACE FUNCTION public.voltar_etapa(p_solicitacao bigint, p_motivo text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s solicitacao; v_para text; v_resp uuid;
begin
  if fn_perfil() is null then raise exception 'Sem permissão' using errcode = '42501'; end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text = 'em_transporte' then
    raise exception 'Em transporte: o estoque já foi debitado, não volta etapa. Conclua o transporte.';
  end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION public.definir_responsavel(p_solicitacao bigint, p_usuario uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s solicitacao; u usuario;
begin
  if fn_perfil() is null or fn_perfil()::text not in ('admin','operador') then
    raise exception 'Só administrador e operador trocam o responsável' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte') then raise exception 'Solicitação já encerrada'; end if;
  select * into u from usuario where id = p_usuario;
  if not found or not u.ativo then raise exception 'Escolha um usuário ativo'; end if;
  if u.perfil::text not in ('admin','operador','lider_estoque') then
    raise exception 'O responsável precisa ser administrador, operador ou líder de estoque ativo';
  end if;
  if s.status::text in ('aguardando_nf','em_transporte') and u.perfil::text <> 'lider_estoque' then
    raise exception 'Em Aguardando NF e Em transporte o responsável é o líder de estoque.';
  end if;
  if s.responsavel_id is not distinct from p_usuario then return; end if;
  update solicitacao set responsavel_id = p_usuario where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RESPONSAVEL',
          jsonb_build_object('responsavel_id', s.responsavel_id), jsonb_build_object('responsavel_id', p_usuario));
end $function$
;

CREATE OR REPLACE FUNCTION public.salvar_obs_estoque(p_solicitacao bigint, p_texto text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s solicitacao; v text := nullif(btrim(p_texto), '');
begin
  if coalesce(fn_perfil()::text, '') not in ('admin','operador') then
    raise exception 'Só operador, líder de estoque ou administrador escrevem a observação do estoque' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text not in ('em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte','encerrada_parcial') then
    raise exception 'A observação do estoque só pode ser editada a partir de Em produção, antes de encerrar';
  end if;
  if char_length(v) > 1000 then raise exception 'A observação do estoque tem no máximo 1000 caracteres'; end if;
  if s.obs_estoque is not distinct from v then return; end if;
  update solicitacao set obs_estoque = v,
                         obs_estoque_por = case when v is null then null else auth.uid() end,
                         obs_estoque_em = case when v is null then null else now() end
   where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'OBS_ESTOQUE',
          jsonb_build_object('obs_estoque', s.obs_estoque), jsonb_build_object('obs_estoque', v));
end $function$
;

CREATE OR REPLACE FUNCTION public.retomar_restante(p_solicitacao bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
                         nf_solicitada = false, nf_solicitada_por = null, nf_solicitada_em = null,
                         status_apos_transporte = null, transporte_parcial = false, enviado_transporte_em = null,
                         enviado_transporte_por = null, transporte_rastreio = null, transporte_concluido_em = null,
                         transporte_concluido_por = null, transporte_observacao = null
   where id = p_solicitacao;
  update solicitacao_item set separado = false, separado_por = null, separado_em = null
   where solicitacao_id = p_solicitacao and not atendido;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'RETOMAR_RESTANTE',
          jsonb_build_object('status', 'encerrada_parcial', 'responsavel_id', s.responsavel_id),
          jsonb_build_object('status', 'em_producao', 'responsavel_id', v_resp));
end $function$
;

CREATE OR REPLACE FUNCTION public.fn_eventos_solicitacao(p_sol bigint)
 RETURNS TABLE(quando timestamp with time zone, usuario_id uuid, acao text, antes jsonb, depois jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.em, a.usuario_id, a.acao, a.antes, a.depois
    from auditoria a
   where a.tabela = 'solicitacao' and a.registro_id = p_sol::text and a.acao in ('RESPONSAVEL_LIDER','VOLTAR_ETAPA','NF_SOLICITADA','SEPARACAO_PARCIAL','RETOMAR_RESTANTE','DESTINO_DEFINIDO','OBS_ESTOQUE','SOLICITACAO_EDITADA','TROCA_EQUIVALENTE','TRANSPORTE_CONCLUIDO')
$function$
;

-- ---------------------------------------------------------------- Concluir transporte
create or replace function public.concluir_transporte(p_solicitacao bigint, p_observacao text default null)
returns text language plpgsql security definer set search_path = public as $$
declare s solicitacao; v_final text; v_obs text := nullif(btrim(p_observacao), '');
begin
  if coalesce(fn_perfil_efetivo()::text, '') not in ('admin','lider_estoque') then
    raise exception 'Só o líder de estoque ou o administrador conclui o transporte' using errcode = '42501';
  end if;
  select * into s from solicitacao where id = p_solicitacao for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if s.status::text <> 'em_transporte' then raise exception 'A solicitação não está em transporte'; end if;
  if char_length(v_obs) > 1000 then raise exception 'A observação tem no máximo 1000 caracteres'; end if;
  v_final := coalesce(s.status_apos_transporte::text,
                      case when exists (select 1 from solicitacao_item where solicitacao_id = s.id and not atendido)
                           then 'encerrada_parcial' else 'atendida' end);
  update solicitacao set status = v_final::status_solicitacao, transporte_concluido_em = now(),
                         transporte_concluido_por = auth.uid(), transporte_observacao = v_obs
   where id = p_solicitacao;
  insert into auditoria (usuario_id, tabela, registro_id, acao, antes, depois)
  values (auth.uid(), 'solicitacao', p_solicitacao::text, 'TRANSPORTE_CONCLUIDO',
          jsonb_build_object('status', 'em_transporte'),
          jsonb_build_object('status', v_final, 'observacao', v_obs, 'rastreio', s.transporte_rastreio));
  return v_final;
end $$;

-- ---------------------------------------------------------------- Trajeto e ações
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
    join (select s0.id as sid, s0.movimentacao_id as mid from solicitacao s0 where s0.movimentacao_id is not null
          union
          select e.solicitacao_id, e.movimentacao_id from solicitacao_entrega e where e.movimentacao_id is not null) x on x.mid = m.id
    join solicitacao s on s.id = x.sid
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
  union all
  -- Movimento sem solicitação.
  select null::bigint, m.id, 'movimento', m.criado_em, 5, m.criado_por, fn_nome_usuario(m.criado_por),
         fn_rotulo_movimento(m.tipo::text, m.tipo::text = 'TRANSFERENCIA' and m.tecnico_id is not null),
         m.tipo::text, lo.nome, coalesce(ld.nome, (select c.nome || ' - ' || u.nome from unidade_cliente u join cliente c on c.id = u.cliente_id where u.id = m.unidade_id),
                  m.cliente_avulso || ' (não cadastrado)'),
         (select jsonb_agg(jsonb_build_object('produto_id', i.produto_id, 'nome', p.nome, 'condicao', i.condicao,
                                              'quantidade', i.quantidade) order by p.nome, i.condicao)
            from movimentacao_item i join produto p on p.id = i.produto_id where i.movimentacao_id = m.id),
         m.codigo_rastreio, m.cliente_avulso, m.nf_arquivo
    from movimentacao m
    left join local lo on lo.id = m.local_origem_id
    left join local ld on ld.id = m.local_destino_id
   where not exists (select 1 from solicitacao s where s.movimentacao_id = m.id)
     and not exists (select 1 from solicitacao_entrega e where e.movimentacao_id = m.id)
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
         'NF nº ' || coalesce(s.nf_numero, '?') || ' anexada · Envio concluído por ' || coalesce(fn_nome_usuario(s.nf_anexada_por), '?')
           || case when s.enviado_transporte_em is not null
                   then ' · Em transporte' || coalesce(' (rastreio ' || s.transporte_rastreio || ')', '') else '' end,
         null, null, null, null, null, null, s.nf_arquivo
    from solicitacao s where s.nf_anexada_em is not null and s.status::text <> 'encerrada_parcial'
     and not (s.status::text = 'em_transporte' and coalesce(s.transporte_parcial, false))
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
              when 'DESTINO_DEFINIDO' then 'destino_definido' when 'OBS_ESTOQUE' then 'obs_estoque'
              when 'SOLICITACAO_EDITADA' then 'editada' when 'TROCA_EQUIVALENTE' then 'item_trocado'
              when 'TRANSPORTE_CONCLUIDO' then 'transporte_concluido' else 'responsavel_trocado' end, e.quando,
         case e.acao when 'VOLTAR_ETAPA' then 7 when 'RETOMAR_RESTANTE' then 7 when 'DESTINO_DEFINIDO' then 5 when 'OBS_ESTOQUE' then 5 when 'SOLICITACAO_EDITADA' then 2 when 'TROCA_EQUIVALENTE' then 5 when 'NF_SOLICITADA' then 5 when 'TRANSPORTE_CONCLUIDO' then 7 else 4 end, e.usuario_id, fn_nome_usuario(e.usuario_id),
         case when e.acao = 'SEPARACAO_PARCIAL'
              then 'Separação parcial concluída (' || coalesce(e.depois->>'itens', '?') || ' de ' || coalesce(e.depois->>'total', '?')
                   || ' itens), por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'TRANSPORTE_CONCLUIDO'
              then 'Transporte concluído por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' — ' || nullif(e.depois->>'observacao', ''), '')
              when e.acao = 'TROCA_EQUIVALENTE'
              then 'Item trocado: ' || coalesce(e.depois->>'quantidade', '?') || '× ' || coalesce(e.antes->>'nome', '?') || ' → '
                   || coalesce(e.depois->>'nome', '?')
                   || case when coalesce((e.depois->>'original')::boolean, false) then ' (voltou ao pedido)' else '' end
                   || coalesce(' (kit: ' || nullif(concat_ws(', ',
                        (select string_agg('−' || (k->>'quantidade') || ' ' || (k->>'nome'), ', ') from jsonb_array_elements(e.depois->'kit_sai') k),
                        (select string_agg('+' || (k->>'quantidade') || ' ' || (k->>'nome'), ', ') from jsonb_array_elements(e.depois->'kit_entra') k)), '')
                        || ')', '')
                   || ', por ' || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(' · Motivo: ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'SOLICITACAO_EDITADA'
              then case when coalesce((e.depois->>'em_producao')::boolean, false) then 'Editada em produção, por ' else 'Editada, por ' end
                   || coalesce(fn_nome_usuario(e.usuario_id), '?') || coalesce(' — ' || nullif(e.depois->>'motivo', ''), '')
              when e.acao = 'OBS_ESTOQUE'
              then case when nullif(e.depois->>'obs_estoque', '') is null then 'Obs. do estoque removida, por '
                        else 'Obs. do estoque, por ' end || coalesce(fn_nome_usuario(e.usuario_id), '?')
                   || coalesce(': ' || nullif(e.depois->>'obs_estoque', ''), '')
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
with lv as materialized (select * from fn_livre_pedidos())
select s.id, s.tipo, s.status::text as status,
       case
         when s.status::text = 'aberta' and f.itens_faltando <> '[]'::jsonb then 'em_compra'
         when s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte','encerrada_parcial','cancelada') then s.status::text
         when s.tipo in ('transferencia','legado') then
           coalesce((select case m.status::text when 'em_transito' then 'em_transito' when 'recebido' then 'recebido'
                                                when 'cancelado' then 'cancelada' else 'atendida' end
                       from movimentacao m where m.id = s.movimentacao_id), 'atendida')
         else 'atendida'
       end as situacao,
       (s.status::text = 'aberta' and (select fn_perfil())::text in ('admin','operador')
          and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])) as pode_aceitar,
       ((s.status::text = 'em_producao' or (s.tipo = 'legado' and s.status::text = 'aberta'))
          and (select fn_perfil())::text in ('admin','operador') and fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid())) and s.tipo not in ('envio_dispositivo','separacao_retirada','separacao')) as pode_atender,
       coalesce(s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','encerrada_parcial')
          and ((select fn_perfil())::text = 'admin' or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))), false) as pode_cancelar,
       f.itens_faltando <> '[]'::jsonb as em_compra,
       f.itens_faltando as itens_faltando,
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
       (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())) as sou_responsavel,
       (s.status::text in ('aberta','em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte') and (select fn_perfil())::text in ('admin','operador')) as pode_trocar_responsavel,
       s.aceita_em_compra,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_separacao,
       (s.tipo = 'envio_dispositivo' and s.status::text = 'aguardando_nf'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_concluir_envio,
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
       coalesce(s.tipo = 'envio_dispositivo' and s.status::text in ('aberta','em_producao','aguardando_nf')
          and ((select fn_perfil_efetivo())::text in ('admin','lider_estoque')
               or ((select fn_perfil())::text = 'operador' and s.responsavel_id = (select auth.uid()))), false) as pode_editar_envio,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.separado and not i.atendido)::int as itens_separados,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id)::int as itens_total,
       (s.tipo = 'separacao_retirada' and s.status::text = 'aguardando_retirada'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_confirmar_retirada,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))
               or (s.origem_separacao and s.status::text in ('aguardando_nf','aguardando_retirada')
                   and coalesce((select fn_perfil_efetivo())::text in ('agendamento','servicedesk'), false)))) as pode_voltar,
       s.nf_solicitada, fn_nome_usuario(s.nf_solicitada_por) as nf_solicitada_por_nome, s.nf_solicitada_em,
       (s.status::text = 'aguardando_nf' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_marcar_nf_solicitada,
       (s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.status::text = 'em_producao' and (select fn_perfil())::text in ('admin','operador')
          and (s.responsavel_id is null or s.responsavel_id = (select auth.uid()))) as pode_concluir_parcial,
       (s.status::text = 'encerrada_parcial' and (select fn_perfil()) is not null
          and (coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)
               or (s.responsavel_id is not null and s.responsavel_id = (select auth.uid())))) as pode_retomar_restante,
       s.parcial,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.atendido)::int as itens_atendidos,
       (s.status::text = 'separado'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque','agendamento','servicedesk'), false)) as pode_definir_destino,
       s.origem_separacao,
       f.itens_sem_estoque as itens_sem_estoque,
       s.obs_estoque, fn_nome_usuario(s.obs_estoque_por) as obs_estoque_por_nome, s.obs_estoque_em,
       (s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada','em_transporte','encerrada_parcial') and coalesce((select fn_perfil())::text in ('admin','operador'), false)) as pode_editar_obs_estoque,
       coalesce(s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
          and ((s.status::text = 'aberta' and s.aceito_em is null
                and ((select fn_perfil())::text in ('admin','agendamento') or s.tecnico_id = (select auth.uid())))
               or (s.status::text = 'em_producao' and (select fn_perfil())::text = 'admin')), false) as pode_editar,
       s.prazo, s.prazo_indefinido, s.chamado_chave,
       coalesce(s.status::text in ('em_producao','separado','aguardando_nf','aguardando_retirada') and s.tipo in ('envio_dispositivo','separacao_retirada','separacao')
          and ((select fn_perfil())::text = 'admin'
               or ((select fn_perfil())::text = 'operador'
                   and ((s.responsavel_id is not null and s.responsavel_id = (select auth.uid()))
                        or (select fn_perfil_efetivo())::text = 'lider_estoque'
                        or fn_local_responsavel(s) = any ((select fn_locais_operaveis())::integer[])))), false) as pode_trocar_equivalente,
       (select count(*) from solicitacao_item i where i.solicitacao_id = s.id and i.produto_solicitado_id is not null)::int as itens_trocados,
       (s.status::text <> 'aberta') as editar_exige_motivo,
       (select coalesce(sum(r.quantidade), 0) from solicitacao_item_removido r where r.solicitacao_id = s.id)::int as itens_removidos_troca,
       (s.status::text = 'em_transporte'
          and coalesce((select fn_perfil_efetivo())::text in ('admin','lider_estoque'), false)) as pode_concluir_transporte,
       s.status_apos_transporte::text as status_apos_transporte,
       coalesce(s.transporte_parcial, false) as transporte_parcial,
       s.enviado_transporte_em, s.enviado_transporte_por, fn_nome_usuario(s.enviado_transporte_por) as enviado_transporte_por_nome,
       s.transporte_rastreio,
       s.transporte_concluido_em, s.transporte_concluido_por, fn_nome_usuario(s.transporte_concluido_por) as transporte_concluido_por_nome,
       s.transporte_observacao
  from solicitacao s
  -- Em compra e sem estoque: o saldo livre (lv) é calculado uma vez por consulta, e não uma vez por solicitação e item;
  -- o resultado é o mesmo de fn_itens_faltando / fn_itens_sem_estoque.
  cross join lateral (select case when s.status::text = 'aberta' and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_faltando,
                             case when s.status::text in ('aberta','em_producao') and s.tipo in ('envio_dispositivo','separacao_retirada','separacao') and s.origem_id is not null then (
           select coalesce(jsonb_agg(jsonb_build_object('produto_id', p.produto_id, 'nome', pr.nome, 'condicao', p.condicao, 'pedido', p.q,
                                                        'livre', greatest(p.livre, 0), 'falta', p.q - greatest(p.livre, 0))
                                     order by pr.nome, p.condicao), '[]'::jsonb)
             from (select i.produto_id, i.condicao::text as condicao, sum(i.quantidade) as q,
                          coalesce((select sum(l.livre) from lv l where l.local_id = s.origem_id and l.produto_id = i.produto_id
                                       and (i.condicao is null or l.condicao = i.condicao::text)), 0) as livre
                     from solicitacao_item i where i.solicitacao_id = s.id and i.reservado_unidade_id is null and not i.atendido
                    group by i.produto_id, i.condicao) p
             join produto pr on pr.id = p.produto_id
            where p.livre < p.q) else '[]'::jsonb end as itens_sem_estoque
                      offset 0) f;
revoke all on solicitacao_acoes from public, anon, authenticated;
grant select on solicitacao_acoes to authenticated;

revoke execute on function public.concluir_transporte(bigint, text) from public, anon;
grant execute on function public.concluir_transporte(bigint, text) to authenticated;

commit;
