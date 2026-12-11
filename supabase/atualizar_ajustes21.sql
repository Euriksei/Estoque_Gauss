-- Ajustes 21: por enquanto a NF deixa de ser obrigatória no "Enviar para transporte" (concluir_envio).
-- Número e arquivo da NF são opcionais; se vier arquivo, ele precisa existir no bucket. Rastreio continua obrigatório.
-- Rode depois de atualizar_ajustes20.sql. Idempotente.
begin;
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
  -- Por enquanto a NF (número e arquivo) é opcional; o rastreio continua obrigatório.
  if v_ras is null then raise exception 'Informe o código de rastreio'; end if;
  if v_arq is not null and (v_arq not like 'solicitacao/' || s.id || '/%'
     or not exists (select 1 from storage.objects o where o.bucket_id = 'notas-fiscais' and o.name = v_arq)) then
    raise exception 'Arquivo da NF não encontrado; anexe de novo';
  end if;

  perform set_config('estoque.concluir_envio', 'on', true);
  v_mov := atender_solicitacao(p_solicitacao, coalesce(p_endereco, '{}'::jsonb) || jsonb_build_object('codigo_rastreio', v_ras));
  perform set_config('estoque.concluir_envio', '', true);

  -- O estoque já foi debitado (o item saiu); a solicitação fica Em transporte até o líder/admin concluir o transporte.
  select status::text into v_final from solicitacao where id = p_solicitacao;
  update solicitacao set nf_numero = v_nf, nf_arquivo = v_arq, nf_anexada_por = case when v_nf is not null or v_arq is not null then auth.uid() end,
                         nf_anexada_em = case when v_nf is not null or v_arq is not null then now() end,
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
commit;
