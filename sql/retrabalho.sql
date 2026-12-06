-- =====================================================================
-- SETOR RETRABALHO + "A MAIS" SÓ REGISTRADO (pedido de 05/12/2026,
-- PROMPT_retrabalho_gaiolas_v2.pdf). Aplicado no Supabase gaiolas-nfc.
--
-- * Falta encontrada pela Expedição -> pendente_justificativa, quem justifica
--   é o RETRABALHO (celular ou computador pareado). Sem alarme.
-- * A Esmaltação só confere o apontamento (inicia ou recusa). Não justifica mais.
-- * Peça a mais na Expedição -> só registra (gaiola_ciclos.excesso) e encerra.
--   Ninguém corrige, nenhum erro é criado. correcao_quantidade deixa de ser usado
--   (continua no check só para não quebrar o histórico).
-- * Motivo "Recuperadas (voltaram para o lote)" NÃO é perda: soma no que chegou
--   e baixa a falta (gaiola_motivos.nao_e_perda).
-- Não altera sql/gaiolas_nfc.sql. Pode rodar de novo sem estragar nada.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Setor / perfil "retrabalho" nos checks
-- ---------------------------------------------------------------------
alter table public.gaiola_dispositivos drop constraint if exists gaiola_dispositivos_setor_check;
alter table public.gaiola_dispositivos add constraint gaiola_dispositivos_setor_check
  check (setor in ('producao','esmaltacao','expedicao','retrabalho'));

alter table public.gaiola_ativacoes drop constraint if exists gaiola_ativacoes_setor_check;
alter table public.gaiola_ativacoes add constraint gaiola_ativacoes_setor_check
  check (setor in ('producao','esmaltacao','expedicao','retrabalho'));

alter table public.gaiola_usuarios drop constraint if exists gaiola_usuarios_perfis_check;
alter table public.gaiola_usuarios add constraint gaiola_usuarios_perfis_check
  check (cardinality(perfis) > 0 and
         perfis <@ array['producao','esmaltacao','expedicao','retrabalho','pcp','gerencia','admin']);
-- gaiola_alarmes.setor_destino NÃO ganha retrabalho: esse setor não tem alarme.

-- ---------------------------------------------------------------------
-- 2. Colunas novas e motivos
-- ---------------------------------------------------------------------
alter table public.gaiola_ciclos add column if not exists excesso integer not null default 0;
alter table public.gaiola_motivos add column if not exists nao_e_perda boolean not null default false;

insert into public.gaiola_motivos(nome, erro_producao, exige_texto, ordem, nao_e_perda)
values ('Recuperadas (voltaram para o lote)', false, false, 1, true)
on conflict (nome) do update set nao_e_perda = true, erro_producao = false, ativo = true;
insert into public.gaiola_motivos(nome, erro_producao, exige_texto, ordem)
values ('Caiu no forno', false, false, 35)
on conflict (nome) do nothing;

-- A view usada por Perdas/Relatórios ganha "excesso" (no fim, para o replace aceitar).
create or replace view public.gaiola_ciclos_resumo as
 SELECT id, codigo, origem, gaiola, numero, data_apontamento, status, destino, cliente, codigo_peca, quantidade,
    quem_fez, pre_inspecao_por, cliente_original, codigo_peca_original, quantidade_original,
    producao_por, producao_usuario, producao_em, jateamento_liberado_por, jateamento_liberado_em,
    esmaltacao_por, esmaltacao_usuario, esmaltacao_em, foto_etiqueta, ia_leitura,
    recebido_por, recebido_em, expedicao_por, expedicao_usuario, expedicao_em,
    embalagem_id, embalagem_capacidade, embalagens_qtd, total_embalado, sobra_usada, embalado_da_gaiola,
    sobra_gerada, recebido, falta, falta_justificada, obs_expedicao, recusas, teve_erro, aberto_em, encerrado_em,
    _gaiola_setor_da_vez(status, origem) AS setor_da_vez,
    round((EXTRACT(epoch FROM (esmaltacao_em - COALESCE(jateamento_liberado_em, producao_em))) / 60.0), 1) AS min_ate_esmaltacao,
    round((EXTRACT(epoch FROM (expedicao_em - esmaltacao_em)) / 60.0), 1) AS min_esmaltacao_expedicao,
    round((EXTRACT(epoch FROM (COALESCE(encerrado_em, now()) - aberto_em)) / 60.0), 1) AS min_total,
    (COALESCE(falta, 0) - falta_justificada) AS falta_pendente,
    excesso
   FROM gaiola_ciclos c;

-- ---------------------------------------------------------------------
-- 3. Quem é a vez / nomes de status
-- ---------------------------------------------------------------------
create or replace function public._gaiola_setor_da_vez(p_status text, p_origem text default 'interna')
returns text language sql immutable
set search_path = public, pg_catalog
as $$
  select case p_status
    when 'aguardando_jateamento'  then 'producao'
    when 'correcao_producao'      then 'producao'
    when 'disponivel_esmaltacao'  then 'esmaltacao'
    when 'pendente_justificativa' then 'retrabalho'
    when 'em_esmaltacao'          then 'expedicao'
    when 'aguardando_embalagem'   then 'expedicao'
    else null end
$$;

create or replace function public._gaiola_status_nome(p text)
returns text language sql immutable
set search_path = public, pg_catalog
as $$
  select case p
    when 'aguardando_jateamento'  then 'Aguardando jateamento'
    when 'disponivel_esmaltacao'  then 'Disponível estoque bruto'
    when 'correcao_producao'      then 'Em correção'
    when 'em_esmaltacao'          then 'Em esmaltação'
    when 'aguardando_embalagem'   then 'Aguardando embalagem'
    when 'correcao_quantidade'    then 'Correção de quantidade'
    when 'pendente_justificativa' then 'Aguardando retrabalho'
    else p end
$$;

-- "excesso" agora é a coluna gravada pela Expedição
create or replace function public._gaiola_ciclo_json(c gaiola_ciclos)
returns json language sql stable security definer
set search_path = public, extensions, pg_catalog
as $$
  select json_build_object(
    'id', c.id, 'codigo', c.codigo, 'origem', c.origem, 'gaiola', c.gaiola, 'numero', c.numero,
    'data_apontamento', c.data_apontamento,
    'folha_fechada', exists (select 1 from gaiola_folhas f where f.data = c.data_apontamento),
    'status', c.status, 'setor_da_vez', _gaiola_setor_da_vez(c.status, c.origem), 'destino', c.destino,
    'cliente', c.cliente, 'codigo_peca', c.codigo_peca, 'quantidade', c.quantidade,
    'quantidade_original', c.quantidade_original,
    'quem_fez', c.quem_fez, 'pre_inspecao_por', c.pre_inspecao_por,
    'producao_por', c.producao_por, 'producao_em', c.producao_em,
    'jateamento_liberado_por', c.jateamento_liberado_por, 'jateamento_liberado_em', c.jateamento_liberado_em,
    'esmaltacao_por', c.esmaltacao_por, 'esmaltacao_em', c.esmaltacao_em,
    'foto_etiqueta', c.foto_etiqueta,
    'recebido_por', c.recebido_por, 'recebido_em', c.recebido_em,
    'expedicao_por', c.expedicao_por, 'expedicao_em', c.expedicao_em,
    'embalagens_qtd', c.embalagens_qtd, 'embalagem_capacidade', c.embalagem_capacidade,
    'total_embalado', c.total_embalado, 'sobra_usada', c.sobra_usada,
    'embalado_da_gaiola', c.embalado_da_gaiola, 'sobra_gerada', c.sobra_gerada, 'recebido', c.recebido,
    'falta', c.falta, 'falta_justificada', c.falta_justificada,
    'excesso', c.excesso,
    'recusas', c.recusas, 'teve_erro', c.teve_erro, 'aberto_em', c.aberto_em,
    'ultima_recusa', (select json_build_object('por', e.responsavel, 'em', e.criado_em,
                                               'campos', e.dados->'campos', 'motivo', e.motivo)
                        from gaiola_eventos e where e.ciclo_id = c.id and e.acao = 'recusar'
                       order by e.criado_em desc limit 1),
    'saldo_sobras_item', _gaiola_saldo(c.cliente, c.codigo_peca),
    'eventos', (select coalesce(json_agg(json_build_object(
                  'setor', e.setor, 'responsavel', e.responsavel, 'acao', e.acao,
                  'dados', e.dados, 'alteracoes', e.alteracoes, 'motivo', e.motivo, 'em', e.criado_em)
                  order by e.criado_em), '[]'::json)
                  from gaiola_eventos e where e.ciclo_id = c.id))
$$;

-- Pendências do setor. O Retrabalho vê do lote mais antigo para o mais novo (pela Expedição).
create or replace function public.gaiola_pendencias(p_token text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; v json;
begin
  a := _gaiola_ator(p_token);
  select coalesce(json_agg(json_build_object(
           'id', c.id, 'codigo', c.codigo, 'gaiola', c.gaiola, 'origem', c.origem, 'status', c.status,
           'cliente', c.cliente, 'codigo_peca', c.codigo_peca, 'quantidade', c.quantidade,
           'recebido', c.recebido, 'falta', c.falta, 'falta_justificada', c.falta_justificada,
           'falta_pendente', coalesce(c.falta,0) - c.falta_justificada,
           'excesso', c.excesso, 'expedicao_em', c.expedicao_em,
           'desde', greatest(c.producao_em, c.jateamento_liberado_em, c.esmaltacao_em, c.recebido_em,
                             c.expedicao_em, c.aberto_em))
           order by case when a.setor = 'retrabalho' then 1
                         when c.status in ('correcao_producao','pendente_justificativa') then 0 else 1 end,
                    case when a.setor = 'retrabalho' then c.expedicao_em end,
                    c.aberto_em), '[]'::json)
    into v
    from gaiola_ciclos c
   where _gaiola_setor_da_vez(c.status, c.origem) = a.setor;
  return json_build_object('setor', a.setor, 'itens', v,
    'pendente_horas', _gaiola_param_num('justificativa_pendente_horas', 4),
    'programacao', case when a.setor = 'esmaltacao' then
      (select coalesce(json_agg(row_to_json(p) order by p.ordem), '[]'::json)
         from gaiola_programacao_status p
        where p.data = (now() at time zone 'America/Sao_Paulo')::date) end);
end $$;

-- ---------------------------------------------------------------------
-- 4. Pareamento: aceita retrabalho; o app de alarme não pareia com ele
-- ---------------------------------------------------------------------
create or replace function public.gaiola_gerar_ativacao(p_setor text, p_apelido text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; v_cod text; v_exp timestamptz := now() + interval '30 minutes';
begin
  u := _gaiola_exige_perfil(array['admin']);
  if p_setor not in ('producao','esmaltacao','expedicao','retrabalho') then raise exception 'Setor inválido.'; end if;
  v_cod := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
  insert into gaiola_ativacoes(codigo, setor, apelido, criado_por, expira_em)
  values (v_cod, p_setor, _gaiola_txt(p_apelido, 'Nome do celular'), u.id, v_exp);
  return json_build_object('codigo', v_cod, 'expira_em', v_exp);
end $$;

-- p_app = true quando quem pareia é o APK "Alarme Gaiolas" (v1.7+): recusa o Retrabalho
-- ANTES de gastar o código.
drop function if exists public.gaiola_ativar_dispositivo(text);
create or replace function public.gaiola_ativar_dispositivo(p_codigo text, p_app boolean default false)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare at gaiola_ativacoes; v_token text; v_id uuid;
begin
  select * into at from gaiola_ativacoes where codigo = upper(btrim(coalesce(p_codigo,''))) for update;
  if not found then raise exception 'Código de ativação inválido.'; end if;
  if at.usado_em is not null then raise exception 'Este código de ativação já foi usado.'; end if;
  if at.expira_em < now() then raise exception 'Este código de ativação expirou. Gere outro no admin.'; end if;
  if coalesce(p_app, false) and at.setor = 'retrabalho' then raise exception 'O Retrabalho não tem alarme.'; end if;
  v_token := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into gaiola_dispositivos(token_hash, setor, apelido, criado_por)
  values (_gaiola_hash(v_token), at.setor, at.apelido, at.criado_por)
  returning id into v_id;
  update gaiola_ativacoes set usado_em = now(), dispositivo_id = v_id where codigo = at.codigo;
  return json_build_object('token', v_token, 'setor', at.setor, 'apelido', at.apelido);
end $$;
grant execute on function public.gaiola_ativar_dispositivo(text, boolean) to anon, authenticated;

-- ---------------------------------------------------------------------
-- 5. Falta -> RETRABALHO justifica (em partes)
-- ---------------------------------------------------------------------
create or replace function public.gaiola_retrabalho_justificar(p_token text, p_ciclo uuid, p_itens jsonb)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; m gaiola_motivos; it jsonb;
        v_qtd int; v_perda int := 0; v_recup int := 0; v_obs text; v_pend int;
begin
  a := _gaiola_ator(p_token, 'retrabalho');
  c := _gaiola_busca_ciclo(null, p_ciclo, true);
  if c.status <> 'pendente_justificativa' then raise exception 'Esse lote não tem falta pendente.'; end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Informe pelo menos um motivo com quantidade.';
  end if;
  v_pend := c.falta - c.falta_justificada;
  for it in select * from jsonb_array_elements(p_itens) loop
    select * into m from gaiola_motivos where id = (it->>'motivo_id')::bigint and ativo;
    if not found then raise exception 'Motivo inválido.'; end if;
    v_qtd := (it->>'quantidade')::int;
    if v_qtd is null or v_qtd <= 0 then raise exception 'Quantidade do motivo "%" precisa ser maior que zero.', m.nome; end if;
    v_obs := nullif(btrim(coalesce(it->>'obs','')), '');
    if m.exige_texto and v_obs is null then raise exception 'Descreva o motivo "%".', m.nome; end if;
    if m.nao_e_perda then v_recup := v_recup + v_qtd; else v_perda := v_perda + v_qtd; end if;
    insert into gaiola_justificativas(ciclo_id, motivo_id, motivo_nome, quantidade, obs, responsavel, usuario_id, dispositivo_id)
    values (c.id, m.id, m.nome, v_qtd, v_obs, a.nome, a.usuario_id, a.dispositivo_id);
    -- Erro de contagem: erro contra quem apontou (Produção, ou Esmaltação na etiqueta azul).
    -- Ninguém "deixou passar": a Esmaltação não confere quantidade.
    if m.erro_producao and not m.nao_e_perda then
      insert into gaiola_erros(ciclo_id, campo, valor_errado, valor_correto, origem_setor, origem_responsavel,
                               detectado_setor, detectado_por, motivo)
      values (c.id, 'quantidade', c.quantidade::text, (c.quantidade - v_qtd)::text,
              case when c.origem = 'externa' then 'esmaltacao' else 'producao' end,
              case when c.origem = 'externa' then c.esmaltacao_por else c.producao_por end,
              'retrabalho', a.nome, m.nome || coalesce(': ' || v_obs, ''));
    end if;
  end loop;
  if v_perda + v_recup > v_pend then raise exception 'A soma (%) passou da falta pendente (%).', v_perda + v_recup, v_pend; end if;

  -- Recuperadas voltam para o lote: somam no que chegou e baixam a falta (não é perda).
  update gaiola_ciclos set
         recebido = coalesce(recebido, 0) + v_recup,
         total_embalado = coalesce(total_embalado, 0) + v_recup,
         embalado_da_gaiola = coalesce(embalado_da_gaiola, 0) + v_recup,
         falta = falta - v_recup,
         falta_justificada = falta_justificada + v_perda,
         status = case when falta_justificada + v_perda = falta - v_recup then 'encerrada' else status end,
         encerrado_em = case when falta_justificada + v_perda = falta - v_recup then now() else encerrado_em end,
         teve_erro = teve_erro or exists (select 1 from gaiola_erros e where e.ciclo_id = c.id)
   where id = c.id
  returning * into c;
  perform _gaiola_evento(c, a, 'justificar',
          jsonb_build_object('itens', p_itens, 'total', v_perda + v_recup, 'perda', v_perda, 'recuperadas', v_recup));
  if c.status = 'encerrada' then perform _gaiola_evento(c, a, 'encerrar'); end if;
  return json_build_object('justificado', v_perda + v_recup, 'perda', v_perda, 'recuperadas', v_recup,
                           'pendente', c.falta - c.falta_justificada, 'status', c.status);
end $$;
revoke all on function public.gaiola_retrabalho_justificar(text, uuid, jsonb) from public, anon;
grant execute on function public.gaiola_retrabalho_justificar(text, uuid, jsonb) to authenticated;

create or replace function public.gaiola_esmaltacao_justificar(p_token text, p_ciclo uuid, p_itens jsonb)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  raise exception 'Faltas agora são justificadas pelo Retrabalho.';
end $$;

create or replace function public.gaiola_corrigir_quantidade(p_token text, p_ciclo uuid, p_quantidade integer, p_justificativa text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  raise exception 'A correção de quantidade não existe mais: peça a mais só fica registrada pela Expedição.';
end $$;

-- Expedição antiga (embalagens/sobras), fora do app desde 04/12: ainda criava correcao_quantidade.
create or replace function public.gaiola_expedicao_registrar(p_token text, p_ciclo uuid, p_cliente text, p_codigo_peca text,
  p_embalagem_id bigint, p_embalagens_qtd integer, p_sobra_usada integer, p_sobra_gerada integer, p_obs text default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  raise exception 'Use a confirmação da Expedição (gaiola_expedicao_confirmar).';
end $$;

-- ---------------------------------------------------------------------
-- 6. Expedição: falta -> Retrabalho; a mais -> só registra e encerra
-- ---------------------------------------------------------------------
create or replace function public.gaiola_expedicao_confirmar(
  p_token text, p_ciclo uuid, p_recebido integer,
  p_cliente text default null, p_codigo_peca text default null, p_obs text default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos;
        v_cli text; v_pec text; v_alt jsonb := '[]'::jsonb; x jsonb; v_status text;
        v_recebido int; v_falta int; v_excesso int; v_obs text;
        v_origem_setor text; v_origem_resp text;
begin
  a := _gaiola_ator(p_token, 'expedicao');
  c := _gaiola_busca_ciclo(null, p_ciclo, true);
  if c.status not in ('em_esmaltacao','aguardando_embalagem') then
    raise exception 'Esse lote não está liberado para a Expedição.';
  end if;
  if p_recebido is null or p_recebido < 0 then raise exception 'Informe quantas peças chegaram.'; end if;
  v_cli := case when nullif(btrim(coalesce(p_cliente,'')), '') is null then c.cliente else _gaiola_txt(p_cliente, 'Cliente', 120) end;
  v_pec := case when nullif(btrim(coalesce(p_codigo_peca,'')), '') is null then c.codigo_peca else upper(_gaiola_txt(p_codigo_peca, 'Cód. / Peça')) end;
  v_obs := nullif(btrim(coalesce(p_obs,'')), '');

  v_recebido := p_recebido;
  v_falta := greatest(c.quantidade - v_recebido, 0);
  v_excesso := greatest(v_recebido - c.quantidade, 0);
  v_origem_setor := case when c.origem = 'externa' then 'esmaltacao' else 'producao' end;
  v_origem_resp := case when c.origem = 'externa' then c.esmaltacao_por else c.producao_por end;

  -- erros de etiqueta corrigidos aqui mesmo (cliente / código) — igual a antes
  if v_cli <> c.cliente then v_alt := v_alt || jsonb_build_object('campo','cliente','de',c.cliente,'para',v_cli); end if;
  if v_pec <> c.codigo_peca then v_alt := v_alt || jsonb_build_object('campo','codigo_peca','de',c.codigo_peca,'para',v_pec); end if;
  for x in select * from jsonb_array_elements(v_alt) loop
    insert into gaiola_erros(ciclo_id, campo, valor_errado, valor_correto, origem_setor, origem_responsavel,
                             deixou_passar_setor, deixou_passar_responsavel, detectado_setor, detectado_por,
                             motivo, corrigido_setor, corrigido_por, corrigido_em)
    values (c.id, x->>'campo', x->>'de', x->>'para', v_origem_setor, v_origem_resp,
            case when c.origem = 'interna' then 'esmaltacao' end,
            case when c.origem = 'interna' then c.esmaltacao_por end,
            'expedicao', a.nome, v_obs, 'expedicao', a.nome, now());
  end loop;

  -- a mais: só fica registrado (excesso); falta: vai para o Retrabalho justificar
  v_status := case when v_falta > 0 then 'pendente_justificativa' else 'encerrada' end;
  if jsonb_array_length(v_alt) > 0 then
    perform _gaiola_justificativa('Correção na Expedição' || coalesce(': ' || v_obs, ''));
  end if;

  update gaiola_ciclos set
    cliente = v_cli, codigo_peca = v_pec,
    expedicao_por = a.nome, expedicao_usuario = a.usuario_id, expedicao_em = now(),
    embalagem_id = null, embalagem_capacidade = null, embalagens_qtd = 0,
    total_embalado = v_recebido, sobra_usada = 0, embalado_da_gaiola = v_recebido,
    sobra_gerada = 0, recebido = v_recebido, falta = v_falta, excesso = v_excesso, obs_expedicao = v_obs,
    status = v_status,
    encerrado_em = case when v_status = 'encerrada' then now() end,
    teve_erro = teve_erro or jsonb_array_length(v_alt) > 0
  where id = c.id
  returning * into c;

  perform _gaiola_evento(c, a, 'expedir',
          jsonb_build_object('modo', 'confirmacao', 'recebido', v_recebido, 'total_embalado', v_recebido,
                             'falta', v_falta, 'excesso', v_excesso),
          v_alt, v_obs);
  if c.status = 'encerrada' then perform _gaiola_evento(c, a, 'encerrar'); end if;

  -- a tag fica DISPONÍVEL: a gaiola física já foi esvaziada (a justificativa pode ficar pendente)
  update gaiolas set ciclo_atual = null where ciclo_atual = c.id;

  return json_build_object('status', c.status, 'recebido', v_recebido, 'total_embalado', v_recebido,
                           'falta', v_falta, 'excesso', v_excesso);
end $$;

revoke all on function public.gaiola_expedicao_confirmar(text, uuid, integer, text, text, text) from public, anon;
grant execute on function public.gaiola_expedicao_confirmar(text, uuid, integer, text, text, text) to authenticated;

-- Lotes que estavam em correção de quantidade: encerram com o excesso registrado.
update public.gaiola_ciclos
   set status = 'encerrada', excesso = greatest(coalesce(recebido, 0) - quantidade, 0),
       encerrado_em = coalesce(encerrado_em, now())
 where status = 'correcao_quantidade';

-- ---------------------------------------------------------------------
-- 7. Alarmes: falta não toca mais (só a recusa Esmaltação -> Produção)
-- ---------------------------------------------------------------------
create or replace function public._gaiola_trg_alarme_evento()
returns trigger language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare c gaiola_ciclos; v_campos text; v_id bigint;
begin
  if new.ciclo_id is null or new.acao <> 'recusar' then return new; end if;
  select * into c from gaiola_ciclos where id = new.ciclo_id;
  if not found then return new; end if;

  select string_agg(_gaiola_campo_nome(v), ', ') into v_campos from jsonb_array_elements_text(coalesce(new.dados -> 'campos', '[]'::jsonb)) v;
  insert into gaiola_alarmes (tipo, evento_id, ciclo_id, setor_destino, origem_setor, criado_por, titulo, mensagem)
  values ('recusa', new.id, c.id, 'producao', new.setor, new.responsavel,
          'Recusa da Esmaltação — ' || coalesce(c.gaiola, c.codigo),
          c.codigo_peca || ' · ' || c.cliente || E'\n' ||
          'Erro: ' || coalesce(nullif(btrim(new.motivo), ''), v_campos, 'dados errados'))
  on conflict (evento_id) do nothing
  returning id into v_id;

  if v_id is not null then perform _gaiola_alarme_disparar(v_id); end if;
  return new;
end $$;

update public.gaiola_alarmes
   set encerrado_em = now(), encerrado_motivo = 'Faltas agora vão para o Retrabalho (sem alarme)'
 where tipo = 'falta' and visto_em is null and encerrado_em is null;

-- ---------------------------------------------------------------------
-- 8. Alertas e resumo (fase 6): a mais pela coluna excesso; Recuperadas não é perda
-- ---------------------------------------------------------------------
create or replace function public._gaiola_alertas_verificar()
returns integer language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare
  cfg jsonb := coalesce((select valor from gaiola_parametros where chave = 'alertas'), '{}'::jsonb);
  liga jsonb;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  lim_falta numeric := _gaiola_param_num('perda_pct_lote', 5);
  lim_pend numeric := _gaiola_param_num('justificativa_pendente_horas', 4);
  lim_parado numeric := _gaiola_param_num('parada_etapa_horas', 24);
  nl text := chr(10);
  n integer := 0;
  k integer;
begin
  liga := coalesce(cfg -> 'ativos', '{}'::jsonb);

  if coalesce((liga ->> 'falta_lote')::boolean, true) then
    insert into gaiola_alertas (tipo, chave, ciclo_id, mensagem)
    select 'falta_lote', 'falta_lote:' || c.id, c.id,
           '*Gaiolas — falta de ' || _gaiola_pct(c.falta * 100.0 / c.quantidade) || ' no lote*' || nl ||
           'Lote ' || c.codigo || ' (' || c.codigo_peca || ' · ' || c.cliente || ')' || nl ||
           'Previsto ' || _gaiola_fmt(c.quantidade) || ', chegou ' || _gaiola_fmt(c.recebido) ||
           ': faltam ' || _gaiola_fmt(c.falta) || ' peças.' || nl ||
           'Registrado por ' || coalesce(c.expedicao_por, '—') || ' às ' ||
           to_char(c.expedicao_em at time zone 'America/Sao_Paulo', 'HH24:MI') || '. O Retrabalho precisa justificar.'
      from gaiola_ciclos c
     where c.expedicao_em > now() - interval '2 days'
       and coalesce(c.falta, 0) > 0
       and c.falta * 100.0 / c.quantidade > lim_falta
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  if coalesce((liga ->> 'falta_pendente')::boolean, true) then
    insert into gaiola_alertas (tipo, chave, ciclo_id, mensagem)
    select 'falta_pendente', 'falta_pendente:' || c.id || ':' || v_hoje, c.id,
           '*Gaiolas — falta sem justificar*' || nl ||
           'Lote ' || c.codigo || ' (' || c.codigo_peca || ' · ' || c.cliente || '): ' ||
           _gaiola_fmt(c.falta - c.falta_justificada) || ' peças sem justificativa há ' || _gaiola_tempo(now() - c.expedicao_em) || '.' || nl ||
           'Quem justifica: Retrabalho.'
      from gaiola_ciclos c
     where c.status = 'pendente_justificativa'
       and c.expedicao_em < now() - make_interval(hours => lim_pend::int)
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  if coalesce((liga ->> 'parado')::boolean, true) then
    insert into gaiola_alertas (tipo, chave, ciclo_id, mensagem)
    select 'parado', 'parado:' || x.id || ':' || x.status || ':' || v_hoje, x.id,
           '*Gaiolas — lote parado*' || nl ||
           coalesce('Gaiola ' || x.gaiola || ', l', 'L') || 'ote ' || x.codigo || ' (' || x.codigo_peca || ' · ' || x.cliente || ', ' ||
           _gaiola_fmt(x.quantidade) || ' pç)' || nl ||
           'Está em "' || _gaiola_status_nome(x.status) || '" há ' || _gaiola_tempo(now() - x.desde) || '.' ||
           coalesce(nl || 'Com quem: ' || case _gaiola_setor_da_vez(x.status, x.origem)
             when 'producao' then 'Produção' when 'esmaltacao' then 'Esmaltação' when 'expedicao' then 'Expedição'
             when 'retrabalho' then 'Retrabalho' end || '.', '')
      from (select c.*, greatest(c.aberto_em, c.producao_em, c.jateamento_liberado_em, c.esmaltacao_em, c.recebido_em, c.expedicao_em) as desde
              from gaiola_ciclos c
             where c.status in ('aguardando_jateamento','disponivel_esmaltacao','correcao_producao',
                                'em_esmaltacao','aguardando_embalagem')) x
     where x.desde < now() - make_interval(hours => lim_parado::int)
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  if coalesce((liga ->> 'recusa')::boolean, true) then
    insert into gaiola_alertas (tipo, chave, ciclo_id, mensagem)
    select 'recusa', 'recusa:' || e.id, c.id,
           '*Gaiolas — recusa da Esmaltação*' || nl ||
           coalesce('Gaiola ' || c.gaiola || ', l', 'L') || 'ote ' || c.codigo || ' (' || c.codigo_peca || ' · ' || c.cliente || ')' || nl ||
           'Errado: ' || coalesce((select string_agg(_gaiola_campo_nome(v), ', ') from jsonb_array_elements_text(e.dados -> 'campos') v), '—') || '.' || nl ||
           'Motivo: ' || coalesce(e.motivo, '—') || ' (' || coalesce(e.responsavel, '—') || ').' || nl ||
           'Volta para a Produção corrigir.'
      from gaiola_eventos e join gaiola_ciclos c on c.id = e.ciclo_id
     where e.acao = 'recusar' and e.criado_em > now() - interval '2 days'
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  if coalesce((liga ->> 'a_mais')::boolean, true) then
    insert into gaiola_alertas (tipo, chave, ciclo_id, mensagem)
    select 'a_mais', 'a_mais:' || c.id, c.id,
           '*Gaiolas — chegou peça a mais*' || nl ||
           'Lote ' || c.codigo || ' (' || c.codigo_peca || ' · ' || c.cliente || ')' || nl ||
           'Previsto ' || _gaiola_fmt(c.quantidade) || ', chegaram ' || _gaiola_fmt(c.recebido) ||
           ': ' || _gaiola_fmt(c.excesso) || ' a mais.' || nl ||
           'Só fica registrado (o lote encerrou).'
      from gaiola_ciclos c
     where c.excesso > 0 and c.expedicao_em > now() - interval '2 days'
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  return n;
end $$;

create or replace function public._gaiola_resumo_dados(p_ini date, p_fim date)
returns jsonb language sql stable security definer
set search_path = public, pg_catalog
as $$
with
  prod as (select * from gaiola_ciclos where data_apontamento between p_ini and p_fim and status <> 'cancelada'),
  esm  as (select * from gaiola_ciclos where status <> 'cancelada'
             and (esmaltacao_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  exp  as (select * from gaiola_ciclos where (expedicao_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  jus  as (select j.*, c.codigo_peca from gaiola_justificativas j join gaiola_ciclos c on c.id = j.ciclo_id
             join gaiola_motivos m on m.id = j.motivo_id
            where not m.nao_e_perda
              and (j.criado_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  recup as (select j.* from gaiola_justificativas j join gaiola_motivos m on m.id = j.motivo_id
            where m.nao_e_perda and (j.criado_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  ativos as (select c.*, greatest(c.aberto_em, c.producao_em, c.jateamento_liberado_em, c.esmaltacao_em, c.recebido_em, c.expedicao_em) as desde
               from gaiola_ciclos c
              where c.status in ('aguardando_jateamento','disponivel_esmaltacao','correcao_producao','em_esmaltacao',
                                 'aguardando_embalagem','pendente_justificativa')),
  prog as (select * from gaiola_programacao_status where data between p_ini and p_fim)
select jsonb_build_object(
  'periodo', jsonb_build_object('ini', p_ini, 'fim', p_fim),
  'movimento', (select count(*) from gaiola_eventos
                 where ciclo_id is not null and (criado_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  'producao', jsonb_build_object(
     'pecas', (select coalesce(sum(quantidade), 0) from prod where origem = 'interna'),
     'gaiolas', (select count(*) from prod where origem = 'interna'),
     'externas_pecas', (select coalesce(sum(quantidade), 0) from prod where origem = 'externa'),
     'externas_lotes', (select count(*) from prod where origem = 'externa'),
     'por_peca', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select codigo_peca as peca, sum(quantidade) as pecas, count(*) as gaiolas
          from prod where origem = 'interna' group by codigo_peca order by 2 desc limit 5) x)),
  'esmaltacao', jsonb_build_object('lotes', (select count(*) from esm), 'pecas', (select coalesce(sum(quantidade), 0) from esm)),
  'expedicao', jsonb_build_object(
     'lotes', (select count(*) from exp),
     'previsto', (select coalesce(sum(quantidade), 0) from exp),
     'embalado', (select coalesce(sum(total_embalado), 0) from exp),
     'sobra', (select coalesce(sum(sobra_gerada), 0) from exp),
     'falta', (select coalesce(sum(falta), 0) from exp)),
  'perda', jsonb_build_object(
     'pecas', (select coalesce(sum(quantidade), 0) from jus),
     'recuperadas', (select coalesce(sum(quantidade), 0) from recup),
     'por_motivo', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select motivo_nome as motivo, sum(quantidade) as pecas from jus group by motivo_nome order by 2 desc limit 4) x),
     'por_peca', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select codigo_peca as peca, sum(quantidade) as pecas from jus group by codigo_peca order by 2 desc limit 3) x)),
  'recusas', (select count(*) from gaiola_eventos where acao = 'recusar'
                and (criado_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  'a_mais', (select count(*) from exp where excesso > 0),
  'a_mais_pecas', (select coalesce(sum(excesso), 0) from exp),
  'a_mais_por_peca', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select codigo_peca as peca, sum(excesso) as pecas, count(*) as lotes
          from exp where excesso > 0 group by codigo_peca order by 2 desc limit 3) x),
  'programado', (select coalesce(sum(programado), 0) from prog),
  'realizado', (select coalesce(sum(least(realizado, programado)), 0) from prog),
  'agora', jsonb_build_object(
     'patio_pecas', (select coalesce(sum(quantidade), 0) from ativos where status in ('disponivel_esmaltacao','aguardando_jateamento','correcao_producao')),
     'faltas_lotes', (select count(*) from ativos where status = 'pendente_justificativa'),
     'faltas_pecas', (select coalesce(sum(falta - falta_justificada), 0) from ativos where status = 'pendente_justificativa'),
     'correcoes', (select count(*) from ativos where status = 'correcao_producao'),
     'parados', (select count(*) from ativos where status <> 'pendente_justificativa'
                   and desde < now() - make_interval(hours => _gaiola_param_num('parada_etapa_horas', 24)::int))),
  'sobras_paradas', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select codigo_peca as peca, cliente, saldo, (now()::date - (parado_desde at time zone 'America/Sao_Paulo')::date) as dias
          from gaiola_estoque_saldo
         where parado_desde < now() - make_interval(days => _gaiola_param_num('sobra_parada_dias', 15)::int)
         order by parado_desde limit 5) x),
  'limites', jsonb_build_object(
     'perda_pct_dia', _gaiola_param_num('perda_pct_dia', 3),
     'parada_etapa_horas', _gaiola_param_num('parada_etapa_horas', 24),
     'sobra_parada_dias', _gaiola_param_num('sobra_parada_dias', 15)))
$$;
