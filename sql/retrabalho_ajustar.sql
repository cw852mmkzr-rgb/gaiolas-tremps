-- =====================================================================
-- RETRABALHO: casa da folha FOC044 editável (pedido 08/12/2026: "pra diminuir")
-- gaiola_retrabalho_ajustar(p_token, p_codigo_peca, p_defeito_id, p_total):
-- deixa o total de HOJE daquele código × defeito igual a p_total.
--   * subir: grava um apontamento com a diferença (mesma regra de gaiola_retrabalho_apontar,
--     que já abate falta pendente);
--   * baixar: tira dos apontamentos mais novos primeiro, só a parte que ainda não abateu
--     falta de lote (consumido). Não dá para ficar abaixo do que já foi consumido.
-- =====================================================================
create or replace function public.gaiola_retrabalho_ajustar(p_token text, p_codigo_peca text, p_defeito_id bigint, p_total integer)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; d gaiola_defeitos; ap gaiola_retrabalho_apont;
        v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
        v_norm text := _gaiola_norm_peca(p_codigo_peca);
        v_atual int; v_cons int; v_tirar int; q int; r json;
begin
  a := _gaiola_ator(p_token, 'retrabalho');
  if v_norm = '' then raise exception 'Escolha o código da peça.'; end if;
  select * into d from gaiola_defeitos where id = p_defeito_id;
  if not found then raise exception 'Defeito inválido.'; end if;
  if p_total is null or p_total < 0 or p_total > 100000 then raise exception 'Quantidade inválida.'; end if;
  -- trava os apontamentos de hoje desta casa e soma
  perform 1 from gaiola_retrabalho_apont
   where data = v_hoje and defeito_id = d.id and _gaiola_norm_peca(codigo_peca) = v_norm for update;
  select coalesce(sum(quantidade), 0), coalesce(sum(consumido), 0) into v_atual, v_cons
    from gaiola_retrabalho_apont where data = v_hoje and defeito_id = d.id and _gaiola_norm_peca(codigo_peca) = v_norm;

  if p_total > v_atual then
    r := gaiola_retrabalho_apontar(p_token, p_codigo_peca, d.id, p_total - v_atual);
    return json_build_object('total', p_total, 'antes', v_atual, 'abatido', (r::jsonb ->> 'abatido')::int, 'codigo_peca', r::jsonb ->> 'codigo_peca');
  end if;
  if p_total = v_atual then
    return json_build_object('total', v_atual, 'antes', v_atual, 'abatido', 0);
  end if;
  if p_total < v_cons then
    raise exception 'Não dá para baixar para %: % peça(s) de "%" neste código já justificaram falta de lote.', p_total, v_cons, d.nome;
  end if;

  v_tirar := v_atual - p_total;
  for ap in select * from gaiola_retrabalho_apont
             where data = v_hoje and defeito_id = d.id and _gaiola_norm_peca(codigo_peca) = v_norm
               and quantidade > consumido
             order by criado_em desc, id desc
  loop
    exit when v_tirar <= 0;
    q := least(ap.quantidade - ap.consumido, v_tirar);
    if q = ap.quantidade then
      delete from gaiola_retrabalho_apont where id = ap.id;
    else
      update gaiola_retrabalho_apont set quantidade = quantidade - q where id = ap.id;
    end if;
    v_tirar := v_tirar - q;
  end loop;
  return json_build_object('total', p_total, 'antes', v_atual, 'abatido', 0);
end $$;
revoke all on function public.gaiola_retrabalho_ajustar(text, text, bigint, integer) from public, anon;
grant execute on function public.gaiola_retrabalho_ajustar(text, text, bigint, integer) to authenticated;
