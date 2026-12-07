-- =====================================================================
-- PEÇA A MAIS NA EXPEDIÇÃO CORRIGE A QUANTIDADE (pedido de 07/12/2026)
-- "Quando a expedição colocar que veio a mais, corrige automaticamente na
-- primeira etapa (Produção) e na Esmaltação, mas ainda assim acusa o erro na
-- Produção, apenas marcando que o setor da Produção errou."
-- * gaiola_ciclos.quantidade passa a ser o que chegou (quantidade_original guarda
--   o apontado); excesso continua gravado para os relatórios de "a mais".
-- * gaiola_erros: campo quantidade, origem = quem apontou (Produção; Esmaltação na
--   etiqueta azul), sem "deixou passar", já corrigido pela Expedição.
-- Substitui as versões de sql/retrabalho.sql destas duas funções.
-- =====================================================================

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

  -- a mais (07/12/2026): a quantidade do lote é corrigida sozinha para o que chegou e fica
  -- registrado erro de apontamento de quem apontou (Produção; Esmaltação na etiqueta azul).
  -- Ninguém "deixou passar": a Esmaltação não confere quantidade. excesso continua gravado.
  if v_excesso > 0 then
    v_alt := v_alt || jsonb_build_object('campo','quantidade','de',c.quantidade,'para',v_recebido);
    insert into gaiola_erros(ciclo_id, campo, valor_errado, valor_correto, origem_setor, origem_responsavel,
                             detectado_setor, detectado_por, motivo, corrigido_setor, corrigido_por, corrigido_em)
    values (c.id, 'quantidade', c.quantidade::text, v_recebido::text, v_origem_setor, v_origem_resp,
            'expedicao', a.nome,
            'Apontou ' || c.quantidade || ' e chegaram ' || v_recebido || ' (+' || v_excesso || '). Quantidade corrigida automaticamente'
              || coalesce(': ' || v_obs, ''),
            'expedicao', a.nome, now());
  end if;
  -- falta: vai para o Retrabalho justificar
  v_status := case when v_falta > 0 then 'pendente_justificativa' else 'encerrada' end;
  if jsonb_array_length(v_alt) > 0 then
    perform _gaiola_justificativa('Correção na Expedição' || coalesce(': ' || v_obs, ''));
  end if;

  update gaiola_ciclos set
    cliente = v_cli, codigo_peca = v_pec,
    quantidade = greatest(c.quantidade, v_recebido),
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
                             'falta', v_falta, 'excesso', v_excesso, 'previsto', v_recebido - v_excesso + v_falta),
          v_alt, v_obs);
  if c.status = 'encerrada' then perform _gaiola_evento(c, a, 'encerrar'); end if;

  -- a tag fica DISPONÍVEL: a gaiola física já foi esvaziada (a justificativa pode ficar pendente)
  update gaiolas set ciclo_atual = null where ciclo_atual = c.id;

  return json_build_object('status', c.status, 'recebido', v_recebido, 'total_embalado', v_recebido,
                           'falta', v_falta, 'excesso', v_excesso);
end $$;

revoke all on function public.gaiola_expedicao_confirmar(text, uuid, integer, text, text, text) from public, anon;
grant execute on function public.gaiola_expedicao_confirmar(text, uuid, integer, text, text, text) to authenticated;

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
           'Apontado ' || _gaiola_fmt(c.quantidade - c.excesso) || ', chegaram ' || _gaiola_fmt(c.recebido) ||
           ': ' || _gaiola_fmt(c.excesso) || ' a mais.' || nl ||
           'Quantidade corrigida automaticamente; erro de apontamento registrado para a ' ||
           case when c.origem = 'externa' then 'Esmaltação' else 'Produção' end || '.'
      from gaiola_ciclos c
     where c.excesso > 0 and c.expedicao_em > now() - interval '2 days'
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  return n;
end $$;

