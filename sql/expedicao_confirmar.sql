-- =====================================================================
-- EXPEDIÇÃO SIMPLIFICADA (pedido de 04/12/2026)
-- A Expedição fica num COMPUTADOR e só confirma: "está tudo certo" ou
-- "teve algo errado" (chegou outra quantidade e/ou a etiqueta estava errada).
-- Sem embalagens × capacidade e sem estoque de sobras.
-- Mesmas regras de gaiola_expedicao_registrar: falta -> Esmaltação justifica
-- (alarme pelo evento 'expedir'), a mais -> volta para quem apontou corrigir,
-- etiqueta corrigida -> gaiola_erros. Quantidade que chegou vai também em
-- total_embalado / embalado_da_gaiola (Painel e Relatórios somam esses campos).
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

  -- erros de etiqueta corrigidos aqui mesmo (cliente / código)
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

  -- chegou MAIS do que o apontado: volta para quem apontou corrigir
  if v_excesso > 0 then
    insert into gaiola_erros(ciclo_id, campo, valor_errado, origem_setor, origem_responsavel,
                             detectado_setor, detectado_por, motivo)
    values (c.id, 'quantidade', c.quantidade::text, v_origem_setor, v_origem_resp, 'expedicao', a.nome,
            'Chegaram ' || v_excesso || ' peça(s) a mais que o previsto' || coalesce(': ' || v_obs, ''));
  end if;

  v_status := case when v_excesso > 0 then 'correcao_quantidade'
                   when v_falta > 0 then 'pendente_justificativa'
                   else 'encerrada' end;
  if jsonb_array_length(v_alt) > 0 then
    perform _gaiola_justificativa('Correção na Expedição' || coalesce(': ' || v_obs, ''));
  end if;

  update gaiola_ciclos set
    cliente = v_cli, codigo_peca = v_pec,
    expedicao_por = a.nome, expedicao_usuario = a.usuario_id, expedicao_em = now(),
    embalagem_id = null, embalagem_capacidade = null, embalagens_qtd = 0,
    total_embalado = v_recebido, sobra_usada = 0, embalado_da_gaiola = v_recebido,
    sobra_gerada = 0, recebido = v_recebido, falta = v_falta, obs_expedicao = v_obs,
    status = v_status,
    encerrado_em = case when v_status = 'encerrada' then now() end,
    teve_erro = teve_erro or jsonb_array_length(v_alt) > 0 or v_excesso > 0
  where id = c.id
  returning * into c;

  perform _gaiola_evento(c, a, 'expedir',
          jsonb_build_object('modo', 'confirmacao', 'recebido', v_recebido, 'total_embalado', v_recebido,
                             'falta', v_falta, 'excesso', v_excesso),
          v_alt, v_obs);
  if c.status = 'encerrada' then perform _gaiola_evento(c, a, 'encerrar'); end if;

  -- a tag fica DISPONÍVEL: a gaiola física já foi esvaziada
  update gaiolas set ciclo_atual = null where ciclo_atual = c.id;

  return json_build_object('status', c.status, 'recebido', v_recebido, 'total_embalado', v_recebido,
                           'falta', v_falta, 'excesso', v_excesso,
                           'corrige', case when v_excesso > 0 then v_origem_setor end);
end $$;

revoke all on function public.gaiola_expedicao_confirmar(text, uuid, integer, text, text, text) from public, anon;
grant execute on function public.gaiola_expedicao_confirmar(text, uuid, integer, text, text, text) to authenticated;
