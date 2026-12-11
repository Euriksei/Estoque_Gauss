export type Perfil = "admin" | "operador" | "lider_estoque" | "tecnico" | "consulta" | "agendamento" | "servicedesk";
// Agendamento ou ServiceDesk: o ServiceDesk vale como agendamento em tudo (e também define o destino da Separação).
export const ehAgendamento = (p: string) => p === "agendamento" || p === "servicedesk";
// Operador ou líder de estoque: o líder tem tudo do operador (e conclui o envio com a NF).
export const ehOperador = (p: string) => p === "operador" || p === "lider_estoque";

// "Ver como" do administrador (view minha_visualizacao). perfil_real é o da tabela usuario; o perfil efetivo vai em Usuario.perfil.
export type Visao = {
  perfil_real: Perfil; perfil: Perfil; simulando: boolean; local_id: number | null; local_nome: string | null;
  tecnico_id: number | null; tecnico_nome: string | null; locais_operaveis: number[] | null; deve_trocar_senha?: boolean;
};
// perfil = perfil EFETIVO (o simulado, quando o administrador está vendo como outro perfil).
export type Usuario = { id: string; nome: string; email: string; perfil: Perfil; ativo: boolean; deve_trocar_senha?: boolean; visao?: Visao | null };
export type Vinculo = "pj" | "clt";
export type Tecnico = { id: number; nome: string; vinculo: Vinculo; usuario_id: string | null; ativo: boolean };
export type Local = {
  id: number; nome: string; tipo: "estoque" | "tecnico"; tecnico_id: number | null; base_id: number | null;
  tecnico?: { nome: string; vinculo: Vinculo; usuario_id: string | null } | null;
};
export type Produto = { id: number; nome: string; categoria_id: number | null; fabricante: string | null; estoque_minimo: number; usa_chip?: boolean; chip_tipo?: string | null; chip_rede?: string | null; ativo?: boolean; kit_escolha_obrigatoria?: boolean; valor_unitario?: number | null; peso_kg?: number | null; categoria?: { nome: string } | null };
export type Unidade = { id: number; nome: string; cliente_id: number; ativo?: boolean; cliente?: { nome: string; ativo?: boolean } | null };
export const nomeUnidade = (u: Unidade) => `${u.cliente?.nome ?? ""} - ${u.nome}`;
// Kit do item (item_associado): opcional vem desmarcado; mesmo grupo = escolha de um só (ex.: Case).
export type Associado = { produto_id: number; associado_id: number; quantidade: number; opcional?: boolean; grupo?: string | null };
// Tipo de chip: módulos usam M2M; MDVR e DashCAM usam Voz e Dados.
export const REDES: Record<string, string> = { m2m: "M2M", voz_dados: "Voz e Dados" };

export type ItemForm = {
  produto_id: number | "";
  quantidade: number;
  reservado_unidade_id?: number | "";
  reservar_para_unidade_id?: number | "";
  sentido?: "mais" | "menos"; // só no ajuste de inventário
  chip?: string; // chip do módulo: novo (sem chip), claro, vivo ou arqia
  kitObrigatorio?: boolean; // tablet: sem "Kit completo", escolha obrigatória em cada grupo
  kitAberto?: boolean; // "Kit completo" desmarcado: o usuário escolhe periférico a periférico
  kit?: Record<string, { on?: boolean }>; // ajustes do kit por periférico (chave: id, ou "case>plug")
  kitGrupo?: Record<string, number>; // grupo do kit -> item escolhido (0 = nenhum)
};

// Chips dos módulos de telemetria. "novo" é o valor guardado no banco para módulo sem chip.
export const CHIPS: Record<string, string> = { novo: "Sem chip", claro: "Claro", vivo: "Vivo", arqia: "Arqia" };
// Nome do item para mostrar: módulos com chip ganham o chip entre parênteses.
export const nomeItem = (nome: string | undefined | null, usaChip: boolean | undefined, chip: string | null | undefined) =>
  `${nome ?? ""}${usaChip ? ` (${CHIPS[chip ?? "novo"] ?? chip})` : ""}`;

export const TIPOS: Record<string, string> = {
  TROCA_CHIP: "Troca de chip",
  ENTRADA_COMPRA: "Entrada por compra",
  DEVOLUCAO_CLIENTE: "Devolução de cliente",
  SAIDA_CLIENTE: "Saída para cliente",
  ENVIO_TECNICO: "Envio para estoque técnico",
  CONSUMO_INTERNO: "Consumo interno / teste",
  DESCARTE: "Descarte",
  AJUSTE: "Ajuste de inventário",
  TRANSFERENCIA: "Transferência",
  SAIDA_TECNICO: "Saída para estoque técnico",
};

export const STATUS: Record<string, string> = {
  registrado: "Registrado",
  em_transito: "Em trânsito",
  recebido: "Recebido",
  cancelado: "Cancelado",
};

// Pedidos (tabela solicitacao). Transferências: tipo transferencia (e os antigos, legado); Solicitações: os três do agendamento.
export const TIPOS_PEDIDO: Record<string, string> = {
  transferencia: "Pedido de transferência",
  enviar_cliente: "Enviar ao cliente",
  enviar_dedicado: "Enviar dedicado",
  retirar_dedicado: "Retirar dedicado",
  legado: "Pedido antigo",
  envio_dispositivo: "Envio",
  separacao_retirada: "Retirada",
  separacao: "Separação",
};
// solicitacao_acoes.situacao (em_transito/recebido seguem a transferência gerada).
export const SITUACOES: Record<string, string> = {
  aberta: "Pendente", em_compra: "Em compra", em_producao: "Em produção", separado: "Separados", aguardando_nf: "Aguardando NF", em_transporte: "Em transporte", aguardando_retirada: "Aguardando retirada", encerrada_parcial: "Encerrada parcialmente", em_transito: "Em trânsito", recebido: "Recebido", atendida: "Atendida", cancelada: "Cancelada",
};
export type Pedido = {
  id: number; tipo: string; status: string; origem_id: number | null; destino_id: number | null; unidade_id: number | null;
  chamado_url: string | null; observacao: string | null; finalidade?: string | null; prazo_producao: string | null; movimentacao_id: number | null; criado_em: string;
  criador: { nome: string } | null;
  prazo?: string | null; prazo_indefinido?: boolean | null; sla_dias?: number | null; sla_data?: string | null; endereco_indefinido?: boolean | null;
  envio_remetente?: string | null; envio_cep?: string | null; envio_rua?: string | null; envio_numero?: string | null; envio_complemento?: string | null;
  envio_bairro?: string | null; envio_cidade?: string | null; envio_uf?: string | null; retirada_tecnico_id?: number | null; retirada_tecnico_nome?: string | null;
  cliente_avulso?: string | null; tecnico_nao_cadastrado?: boolean | null; destinatario_documento?: string | null;
  // Em transporte (envio despachado): para onde vai ao concluir, quando saiu, rastreio e a conclusão.
  status_apos_transporte?: string | null; transporte_parcial?: boolean | null; enviado_transporte_em?: string | null; transporte_rastreio?: string | null;
  transporte_concluido_em?: string | null; transporte_observacao?: string | null;
  solicitacao_item: { id: number; produto_id: number; quantidade: number; condicao: string | null; reservar_para_unidade_id: number | null; reservado_unidade_id: number | null; separado?: boolean; atendido?: boolean;
    // Troca por equivalente: produto_solicitado_* = o que foi pedido (sem FK de propósito; use o nome calculado).
    produto_solicitado_id?: number | null; produto_solicitado_nome?: string | null; trocado_por_nome?: string | null; troca_motivo?: string | null; trocado_em?: string | null; tem_equivalente?: boolean;
    kit_troca_item_id?: number | null; // linha que entrou com o kit de uma troca (selo "kit da troca")
    produto: { nome: string; usa_chip: boolean } | null }[];
  solicitacao_dedicado: { unidade_id: number }[];
  // Periféricos que saíram na troca com kit: sem débito, fora do checklist (aparecem riscados).
  solicitacao_item_removido?: { id: number; produto_id: number; condicao: string | null; quantidade: number; item_trocado_id: number | null; produto: { nome: string } | null }[];
};
// Item que falta no estoque livre da origem (solicitação em compra).
export type ItemFaltando = { produto_id: number; nome: string; condicao: string | null; pedido: number; livre: number; falta: number };
export type AcoesPedido = { id: number; situacao: string; pode_aceitar: boolean; pode_atender: boolean; pode_cancelar: boolean; em_compra?: boolean; itens_faltando?: ItemFaltando[]; responsavel_id?: string | null; responsavel_nome?: string | null;
  finalizado_por_nome?: string | null; finalizado_em?: string | null; cancelado_por_nome?: string | null; cancelado_em?: string | null; movimentacao_id?: number | null; chamado_url?: string | null; codigo_rastreio?: string | null;
  sou_responsavel?: boolean; pode_trocar_responsavel?: boolean; aceita_em_compra?: boolean;
  pode_concluir_transporte?: boolean; enviado_transporte_por_nome?: string | null; transporte_concluido_por_nome?: string | null;
  pode_concluir_separacao?: boolean; pode_concluir_envio?: boolean; nf_numero?: string | null; nf_arquivo?: string | null;
  nf_anexada_por_nome?: string | null; nf_anexada_em?: string | null; separado_por_nome?: string | null; separado_em?: string | null;
  sla_cumprido?: boolean | null; pode_editar_envio?: boolean; itens_separados?: number; itens_total?: number; pode_confirmar_retirada?: boolean; pode_voltar?: boolean;
  nf_solicitada?: boolean; nf_solicitada_por_nome?: string | null; nf_solicitada_em?: string | null; pode_marcar_nf_solicitada?: boolean;
  pode_concluir_parcial?: boolean; pode_retomar_restante?: boolean; parcial?: boolean; itens_atendidos?: number;
  pode_definir_destino?: boolean; origem_separacao?: boolean; itens_sem_estoque?: ItemFaltando[] | null;
  obs_estoque?: string | null; obs_estoque_por_nome?: string | null; obs_estoque_em?: string | null; pode_editar_obs_estoque?: boolean; pode_editar?: boolean;
  pode_trocar_equivalente?: boolean; itens_trocados?: number | null;
  itens_removidos_troca?: number | null; editar_exige_motivo?: boolean };
// Colunas do select de pedidos (o criador é solicitacao.tecnico_id, nome antigo da coluna).
export const SELECT_PEDIDO = "id,tipo,status,origem_id,destino_id,unidade_id,chamado_url,observacao,finalidade,prazo_producao,movimentacao_id,criado_em,prazo,prazo_indefinido,sla_dias,sla_data,endereco_indefinido,envio_remetente,envio_cep,envio_rua,envio_numero,envio_complemento,envio_bairro,envio_cidade,envio_uf,retirada_tecnico_id,retirada_tecnico_nome,cliente_avulso,tecnico_nao_cadastrado,destinatario_documento,status_apos_transporte,transporte_parcial,enviado_transporte_em,transporte_rastreio,transporte_concluido_em,transporte_observacao, criador:usuario!solicitacao_tecnico_id_fkey(nome), solicitacao_item(id,produto_id,quantidade,condicao,reservar_para_unidade_id,reservado_unidade_id,separado,atendido,produto_solicitado_id,produto_solicitado_nome,trocado_por_nome,troca_motivo,trocado_em,tem_equivalente,kit_troca_item_id, produto(nome,usa_chip)), solicitacao_item_removido(id,produto_id,condicao,quantidade,item_trocado_id, produto(nome)), solicitacao_dedicado(unidade_id)";

export const PERFIS: Record<Perfil, string> = {
  admin: "Administrador",
  operador: "Operador de estoque",
  lider_estoque: "Líder de estoque",
  tecnico: "Técnico",
  consulta: "Consulta",
  agendamento: "Agendamento",
  servicedesk: "ServiceDesk",
};
// Opções de perfil nas telas (Usuários e Ver como): o Técnico saiu (os técnicos que existem continuam funcionando).
export const PERFIS_OPCOES: Perfil[] = (Object.keys(PERFIS) as Perfil[]).filter((p) => p !== "tecnico");

export const VINCULOS: Record<Vinculo, string> = { pj: "PJ", clt: "CLT" };

export const MODOS: Record<string, string> = {
  correios: "Correios",
  tecnico: "Retirada pelo técnico",
};
// Modos antigos: o banco não aceita mais em movimento novo, mas o Histórico continua mostrando.
const MODOS_ANTIGOS: Record<string, string> = { retirada: "Retirada", transportadora: "Transportadora", sedex: "Sedex" };
// Link de rastreio dos Correios (só o link; não consulta API).
export const linkCorreios = (codigo: string) => `https://rastreamento.correios.com.br/app/index.php?objeto=${encodeURIComponent(codigo.trim())}`;

// Modos de envio que têm código de rastreio.
export const MODOS_COM_RASTREIO = ["correios"];
// Nome do meio de envio para leitura (registro antigo "sedex" aparece como Correios).
export const nomeModo = (m: string) => MODOS[m] ?? MODOS_ANTIGOS[m] ?? m;
// Hoje (AAAA-MM-DD) no fuso de São Paulo: valor padrão e limite (max) dos campos de data, que não aceitam data futura.
export const hojeSP = () => new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo", year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date());

// Usuários: estoque do usuário (estoques do operador, estoque do agendamento, carro do técnico) escondido por enquanto.
// Para voltar a mostrar a coluna e a edição, troque para true.
export const MOSTRAR_ESTOQUE_USUARIO = false;

// Opções especiais dos seletores (não são ids do banco).
export const CLIENTE_NOVO = -2; // cliente novo, avulso: só o nome fica gravado no registro (cliente_avulso)
export const TECNICO_NAO_CADASTRADO = -1; // técnico sem cadastro: o nome é opcional
export const OPCAO_CLIENTE_NOVO = { value: CLIENTE_NOVO, label: "+ Cliente novo (não cadastrado)" };
// Rótulo do técnico sem cadastro (histórico, card, trajeto).
export const nomeTecnicoSemCadastro = (nome?: string | null) => (nome?.trim() ? `${nome.trim()} (sem cadastro)` : "Técnico não cadastrado");

// Número do chamado no Jira (ex.: HW-9760) tirado da URL ou do texto, em maiúsculas (igual à chamado_chave do banco).
export function numeroChamado(url: string | null | undefined): string | null {
  const t = (url ?? "").trim();
  if (!t) return null;
  return t.match(/[A-Za-z][A-Za-z0-9]*-\d+/)?.[0].toUpperCase() ?? null;
}
// Erro de chamado repetido (23505 ou o índice solicitacao_chamado_unico numa corrida) vira a mensagem amigável.
export function msgChamadoRepetido(msg: string, chamado: string): string {
  if (!/solicitacao_chamado_unico|duplicate key/i.test(msg)) return msg;
  const n = numeroChamado(chamado);
  return `Já existe uma solicitação com o chamado${n ? ` ${n}` : ""}.`;
}
