-- =====================================================================
-- AJUSTE DO ADMIN (pedido 08/12/2026): no celular Admin, modificar um lote
-- depois que a etapa foi concluída, SEM contar como erro e sem aparecer para
-- os setores ("ele errou mas percebeu na hora").
--   * gaiola_admin_ajustar_dados   — cliente, peça, quantidade, quem fez,
--                                    pré-inspeção, LIBERAR/JATEAR;
--   * gaiola_admin_voltar_etapa    — desfaz a última etapa (até apagar o
--                                    apontamento, se for a primeira);
--   * gaiola_admin_ajustar_recebido — quantidade real da Expedição
--                                    (recalcula falta/sobra e o abatimento do Retrabalho).
-- Só pelo celular Admin (aparelho 'admin' + usuário admin). Nada vira erro,
-- evento na linha do tempo nem alteração da folha: o único rastro é
-- gaiola_ajustes_admin (antes/depois/o que foi apagado), que só admin lê.
-- =====================================================================

create table if not exists public.gaiola_ajustes_admin (
  id bigserial primary key,
  ciclo_id uuid,                 -- sem FK: o lote pode ter sido apagado
  lote text,
  gaiola text,
  tipo text not null check (tipo in ('dados','voltar','recebido')),
  resumo text,
  antes jsonb,
  depois jsonb,
  removidos jsonb,
  usuario_id uuid,
  usuario text,
  dispositivo_id uuid,
  dispositivo text,
  criado_em timestamptz not null default now()
);
create index if not exists gaiola_ajustes_admin_ciclo on public.gaiola_ajustes_admin(ciclo_id);
alter table public.gaiola_ajustes_admin enable row level security;
drop policy if exists gaiola_ajustes_admin_ler on public.gaiola_ajustes_admin;
create policy gaiola_ajustes_admin_ler on public.gaiola_ajustes_admin for select to authenticated
  using (exists (select 1 from gaiola_usuarios u where u.id = auth.uid() and u.ativo and 'admin' = any(u.perfis)));
revoke all on public.gaiola_ajustes_admin from anon, authenticated;
grant select on public.gaiola_ajustes_admin to authenticated;

-- A folha fechada não pede justificativa nem registra alteração quando é ajuste do admin.
create or replace function public._gaiola_trg_folha()
returns trigger language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare v_just text; v_usuario text; r record;
begin
  if coalesce(current_setting('gaiola.ajuste_admin', true), '') = '1' then return new; end if;
  if not exists (select 1 from gaiola_folhas where data = old.data_apontamento) then return new; end if;
  for r in
    select * from (values
      ('cliente', old.cliente, new.cliente),
      ('codigo_peca', old.codigo_peca, new.codigo_peca),
      ('quantidade', old.quantidade::text, new.quantidade::text),
      ('quem_fez', old.quem_fez, new.quem_fez),
      ('pre_inspecao_por', old.pre_inspecao_por, new.pre_inspecao_por),
      ('destino', old.destino, new.destino),
      ('status', case when old.status = 'cancelada' then 'cancelada' end,
                 case when new.status = 'cancelada' then 'cancelada' end)
    ) as t(campo, de, para)
    where de is distinct from para
  loop
    v_just := nullif(btrim(current_setting('gaiola.justificativa', true)), '');
    if v_just is null then
      raise exception 'A folha do dia % já foi fechada: informe a justificativa da alteração.',
        to_char(old.data_apontamento, 'DD/MM/YYYY');
    end if;
    select nome into v_usuario from gaiola_usuarios where id = auth.uid();
    insert into gaiola_folha_alteracoes(data, ciclo_id, campo, de, para, justificativa, usuario)
    values (old.data_apontamento, old.id, r.campo, r.de, r.para, v_just, coalesce(v_usuario, 'sistema'));
  end loop;
  return new;
end $$;

-- Quem ajusta: só o celular Admin.
create or replace function public._gaiola_ator_adm(p_token text)
returns gaiola_ator_t language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t;
begin
  a := _gaiola_ator(p_token);
  if a.setor <> 'admin' then raise exception 'Esse ajuste só pode ser feito pelo celular Admin.'; end if;
  perform set_config('gaiola.ajuste_admin', '1', true);   -- só nesta transação
  return a;
end $$;

create or replace function public._gaiola_adm_log(p_c gaiola_ciclos, a gaiola_ator_t, p_tipo text, p_resumo text,
                                                  p_depois jsonb, p_removidos jsonb)
returns void language sql security definer
set search_path = public, extensions, pg_catalog
as $$
  insert into gaiola_ajustes_admin(ciclo_id, lote, gaiola, tipo, resumo, antes, depois, removidos,
                                   usuario_id, usuario, dispositivo_id, dispositivo)
  values (p_c.id, p_c.codigo, p_c.gaiola, p_tipo, p_resumo, to_jsonb(p_c), p_depois, coalesce(p_removidos, '{}'::jsonb),
          a.usuario_id, a.nome, a.dispositivo_id, a.apelido);
$$;

-- Devolve ao saldo do Retrabalho o que foi abatido deste lote e tira as justificativas
-- automáticas (e as manuais, se p_manuais). Devolve o que apagou.
create or replace function public._gaiola_adm_tirar_retrabalho(p_id uuid, p_manuais boolean)
returns jsonb language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare v_cons jsonb; v_just jsonb; v_ev jsonb;
begin
  select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) into v_cons from gaiola_retrabalho_consumo x where x.ciclo_id = p_id;
  update gaiola_retrabalho_apont ap set consumido = greatest(ap.consumido - s.q, 0)
    from (select apont_id, sum(quantidade)::int q from gaiola_retrabalho_consumo where ciclo_id = p_id group by apont_id) s
   where ap.id = s.apont_id;
  delete from gaiola_retrabalho_consumo where ciclo_id = p_id;

  with d as (delete from gaiola_justificativas j where j.ciclo_id = p_id and (j.automatica or p_manuais) returning j.*)
  select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v_just from d;

  with d as (delete from gaiola_eventos e
              where e.ciclo_id = p_id
                and (e.acao = 'encerrar'
                     or (e.acao = 'justificar' and (p_manuais or coalesce((e.dados ->> 'automatica')::boolean, false))))
             returning e.*)
  select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v_ev from d;
  return jsonb_build_object('consumo', v_cons, 'justificativas', v_just, 'eventos', v_ev);
end $$;

-- Refaz a conta da Expedição com outro previsto/real (mesma regra de gaiola_expedicao_confirmar),
-- mantendo quem conferiu e quando. Abate de novo o retrabalho apontado no dia da conferência.
create or replace function public._gaiola_adm_refazer_expedicao(p_id uuid, p_previsto integer, p_recebido integer)
returns jsonb language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare c gaiola_ciclos; ev gaiola_eventos; r jsonb; v_er jsonb; v_man int; v_falta int; v_exc int;
        v_status text; v_alt jsonb; v_or_set text; v_or_resp text; v_dia date;
begin
  select * into c from gaiola_ciclos where id = p_id for update;
  if c.expedicao_em is null then raise exception 'A Expedição ainda não conferiu esse lote.'; end if;
  select * into ev from gaiola_eventos where ciclo_id = c.id and acao = 'expedir' order by criado_em desc limit 1;
  if ev.id is not null and coalesce(ev.dados ->> 'modo', '') <> 'confirmacao' then
    raise exception 'Esse lote foi expedido no modo antigo (com embalagens e sobras): ajuste pelo Admin no computador.';
  end if;
  if p_previsto is null or p_previsto <= 0 then raise exception 'Quantidade precisa ser maior que zero.'; end if;
  if p_recebido is null or p_recebido < 0 or p_recebido > 1000000 then raise exception 'Quantidade real inválida.'; end if;
  v_dia := (c.expedicao_em at time zone 'America/Sao_Paulo')::date;
  v_falta := greatest(p_previsto - p_recebido, 0);
  v_exc := greatest(p_recebido - p_previsto, 0);

  select coalesce(sum(quantidade), 0) into v_man from gaiola_justificativas where ciclo_id = c.id and not automatica;
  r := _gaiola_adm_tirar_retrabalho(c.id, v_man > v_falta);
  if v_man > v_falta then v_man := 0; end if;

  with d as (delete from gaiola_erros e where e.ciclo_id = c.id and e.campo = 'quantidade' and e.detectado_setor = 'expedicao' returning e.*)
  select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v_er from d;
  r := r || jsonb_build_object('erros', v_er);

  v_or_set := case when c.origem = 'externa' then 'esmaltacao' else 'producao' end;
  v_or_resp := case when c.origem = 'externa' then c.esmaltacao_por else c.producao_por end;
  if v_exc > 0 then   -- a mais continua sendo erro de apontamento da origem (regra da Expedição)
    insert into gaiola_erros(ciclo_id, campo, valor_errado, valor_correto, origem_setor, origem_responsavel,
                             detectado_setor, detectado_por, detectado_em, motivo, corrigido_setor, corrigido_por, corrigido_em)
    values (c.id, 'quantidade', p_previsto::text, p_recebido::text, v_or_set, v_or_resp,
            'expedicao', c.expedicao_por, c.expedicao_em,
            'Apontou ' || p_previsto || ' e chegaram ' || p_recebido || ' (+' || v_exc || '). Quantidade corrigida automaticamente',
            'expedicao', c.expedicao_por, c.expedicao_em);
  end if;

  v_status := case when v_falta > v_man then 'pendente_justificativa' else 'encerrada' end;
  update gaiola_ciclos set
    quantidade = greatest(p_previsto, p_recebido),
    quantidade_original = case when quantidade_original = c.quantidade - coalesce(c.excesso, 0) then p_previsto else quantidade_original end,
    recebido = p_recebido, total_embalado = p_recebido, embalado_da_gaiola = p_recebido,
    falta = v_falta, excesso = v_exc, falta_justificada = v_man, status = v_status,
    encerrado_em = case when v_status = 'encerrada' then coalesce(c.encerrado_em, c.expedicao_em) end,
    teve_erro = c.recusas > 0 or exists (select 1 from gaiola_erros e where e.ciclo_id = c.id)
  where id = c.id
  returning * into c;

  if ev.id is not null then
    v_alt := coalesce((select jsonb_agg(x) from jsonb_array_elements(ev.alteracoes) x where x ->> 'campo' <> 'quantidade'), '[]'::jsonb);
    if v_exc > 0 then v_alt := v_alt || jsonb_build_object('campo', 'quantidade', 'de', p_previsto, 'para', p_recebido); end if;
    update gaiola_eventos set alteracoes = v_alt,
           dados = dados || jsonb_build_object('recebido', p_recebido, 'total_embalado', p_recebido,
                                               'falta', v_falta, 'excesso', v_exc, 'previsto', p_previsto)
     where id = ev.id;
  end if;
  if v_status = 'encerrada' and not exists (select 1 from gaiola_eventos where ciclo_id = c.id and acao = 'encerrar') then
    insert into gaiola_eventos(ciclo_id, gaiola, setor, usuario_id, responsavel, acao, criado_em)
    values (c.id, c.gaiola, 'expedicao', c.expedicao_usuario, c.expedicao_por, 'encerrar', c.expedicao_em);
  end if;
  -- o saldo do retrabalho do dia é redistribuído (FIFO) entre os lotes desse código
  perform _gaiola_retrabalho_abater(v_dia, c.codigo_peca, null::gaiola_ator_t);
  return r;
end $$;

-- Apaga um lote que ainda não passou da Esmaltação (desfazer o apontamento).
create or replace function public._gaiola_adm_apagar_lote(p_id uuid)
returns jsonb language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare c gaiola_ciclos; r jsonb := '{}'::jsonb; v jsonb;
begin
  select * into c from gaiola_ciclos where id = p_id for update;
  if c.expedicao_em is not null then raise exception 'A Expedição já conferiu esse lote: volte a Expedição primeiro.'; end if;
  if exists (select 1 from gaiola_folhas where data = c.data_apontamento) then
    raise exception 'A folha do dia % já foi fechada: para tirar esse lote, cancele pelo Admin no computador.',
      to_char(c.data_apontamento, 'DD/MM/YYYY');
  end if;
  with d as (delete from gaiola_alarmes x where x.ciclo_id = c.id returning x.*) select coalesce(jsonb_agg(to_jsonb(d)), '[]') into v from d; r := r || jsonb_build_object('alarmes', v);
  with d as (delete from gaiola_alertas x where x.ciclo_id = c.id returning x.*) select coalesce(jsonb_agg(to_jsonb(d)), '[]') into v from d; r := r || jsonb_build_object('alertas', v);
  with d as (delete from gaiola_folha_alteracoes x where x.ciclo_id = c.id returning x.*) select coalesce(jsonb_agg(to_jsonb(d)), '[]') into v from d; r := r || jsonb_build_object('folha_alteracoes', v);
  with d as (delete from gaiola_erros x where x.ciclo_id = c.id returning x.*) select coalesce(jsonb_agg(to_jsonb(d)), '[]') into v from d; r := r || jsonb_build_object('erros', v);
  with d as (delete from gaiola_justificativas x where x.ciclo_id = c.id returning x.*) select coalesce(jsonb_agg(to_jsonb(d)), '[]') into v from d; r := r || jsonb_build_object('justificativas', v);
  with d as (delete from gaiola_estoque_mov x where x.ciclo_id = c.id returning x.*) select coalesce(jsonb_agg(to_jsonb(d)), '[]') into v from d; r := r || jsonb_build_object('estoque_mov', v);
  with d as (delete from gaiola_eventos x where x.ciclo_id = c.id returning x.*) select coalesce(jsonb_agg(to_jsonb(d)), '[]') into v from d; r := r || jsonb_build_object('eventos', v);
  update gaiolas set ciclo_atual = null where ciclo_atual = c.id;
  if c.gaiola is not null then   -- o próximo lote reaproveita o número, se este era o último
    update gaiolas set total_ciclos = total_ciclos - 1 where codigo = c.gaiola and total_ciclos = c.numero;
  end if;
  delete from gaiola_ciclos where id = c.id;
  return r;
end $$;

-- ---------------------------------------------------------------------
-- 1) Modificar os dados do apontamento
-- ---------------------------------------------------------------------
create or replace function public.gaiola_admin_ajustar_dados(p_token text, p_ciclo uuid, p_cliente text, p_codigo_peca text,
                                                             p_quantidade integer, p_quem_fez text default null,
                                                             p_pre_inspecao_por text default null, p_destino text default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; c0 gaiola_ciclos; v_cli text; v_pec text; v_qf text; v_pre text; v_dest text;
        v_prev int; v_status text; v_alt jsonb := '[]'::jsonb; v_rem jsonb := '{}'::jsonb; v_dia date;
begin
  a := _gaiola_ator_adm(p_token);
  select * into c from gaiola_ciclos where id = p_ciclo for update;
  if not found then raise exception 'Lote não encontrado.'; end if;
  if c.status = 'cancelada' then raise exception 'Lote cancelado não pode ser modificado.'; end if;
  c0 := c;
  v_cli := _gaiola_txt(p_cliente, 'Cliente', 120);
  v_pec := upper(_gaiola_txt(p_codigo_peca, 'Cód. / Peça'));
  if p_quantidade is null or p_quantidade <= 0 or p_quantidade > 1000000 then raise exception 'Quantidade precisa ser maior que zero.'; end if;
  if c.origem = 'interna' then
    v_qf := _gaiola_txt(p_quem_fez, 'Quem fez a gaiola');
    v_pre := _gaiola_txt(p_pre_inspecao_por, 'Pré-inspeção aprovado por');
    v_dest := coalesce(nullif(btrim(coalesce(p_destino, '')), ''), c.destino);
    if v_dest not in ('esmaltar', 'jatear') then raise exception 'Destino inválido.'; end if;
  else
    v_qf := c.quem_fez; v_pre := c.pre_inspecao_por; v_dest := c.destino;
  end if;
  v_prev := c.quantidade - coalesce(c.excesso, 0);   -- o que foi apontado (antes do "a mais" da Expedição)

  if v_cli is distinct from c.cliente then v_alt := v_alt || jsonb_build_object('campo', 'cliente', 'de', c.cliente, 'para', v_cli); end if;
  if v_pec is distinct from c.codigo_peca then v_alt := v_alt || jsonb_build_object('campo', 'codigo_peca', 'de', c.codigo_peca, 'para', v_pec); end if;
  if p_quantidade <> v_prev then v_alt := v_alt || jsonb_build_object('campo', 'quantidade', 'de', v_prev, 'para', p_quantidade); end if;
  if v_qf is distinct from c.quem_fez then v_alt := v_alt || jsonb_build_object('campo', 'quem_fez', 'de', c.quem_fez, 'para', v_qf); end if;
  if v_pre is distinct from c.pre_inspecao_por then v_alt := v_alt || jsonb_build_object('campo', 'pre_inspecao_por', 'de', c.pre_inspecao_por, 'para', v_pre); end if;
  if v_dest is distinct from c.destino then v_alt := v_alt || jsonb_build_object('campo', 'destino', 'de', c.destino, 'para', v_dest); end if;
  if jsonb_array_length(v_alt) = 0 then
    return json_build_object('status', c.status, 'alteracoes', v_alt, 'nada', true);
  end if;

  v_status := c.status;
  if v_dest is distinct from c.destino then
    if c.status = 'aguardando_jateamento' and v_dest = 'esmaltar' then v_status := 'disponivel_esmaltacao';
    elsif c.status = 'disponivel_esmaltacao' and v_dest = 'jatear' and c.jateamento_liberado_em is null then v_status := 'aguardando_jateamento';
    end if;
  end if;

  update gaiola_ciclos set
    cliente = v_cli, codigo_peca = v_pec, quem_fez = v_qf, pre_inspecao_por = v_pre, destino = v_dest, status = v_status,
    cliente_original = case when cliente_original is not distinct from c.cliente then v_cli else cliente_original end,
    codigo_peca_original = case when codigo_peca_original is not distinct from c.codigo_peca then v_pec else codigo_peca_original end,
    quantidade = case when c.expedicao_em is null then p_quantidade else quantidade end,
    quantidade_original = case when c.expedicao_em is null and quantidade_original = v_prev then p_quantidade else quantidade_original end
  where id = c.id;

  -- a linha do tempo mostra o apontamento já certo
  update gaiola_eventos set dados = dados
         || jsonb_build_object('cliente', v_cli, 'codigo_peca', v_pec, 'quantidade', p_quantidade)
         || case when c.origem = 'interna' then jsonb_build_object('quem_fez', v_qf, 'pre_inspecao_por', v_pre, 'destino', v_dest) else '{}'::jsonb end
   where ciclo_id = c.id and acao in ('abrir', 'registrar_externa');

  if c.expedicao_em is not null and (p_quantidade <> v_prev or _gaiola_norm_peca(v_pec) <> _gaiola_norm_peca(c0.codigo_peca)) then
    v_rem := _gaiola_adm_refazer_expedicao(c.id, p_quantidade, c.recebido);
    if _gaiola_norm_peca(v_pec) <> _gaiola_norm_peca(c0.codigo_peca) then
      v_dia := (c0.expedicao_em at time zone 'America/Sao_Paulo')::date;
      perform _gaiola_retrabalho_abater(v_dia, c0.codigo_peca, null::gaiola_ator_t);
    end if;
  end if;

  select * into c from gaiola_ciclos where id = c.id;
  perform _gaiola_adm_log(c0, a, 'dados',
    (select string_agg(_gaiola_campo_nome(x ->> 'campo') || ': ' || coalesce(x ->> 'de', '—') || ' → ' || coalesce(x ->> 'para', '—'), '; ')
       from jsonb_array_elements(v_alt) x),
    to_jsonb(c), v_rem);
  return json_build_object('status', c.status, 'alteracoes', v_alt, 'falta', c.falta, 'excesso', c.excesso);
end $$;

-- ---------------------------------------------------------------------
-- 2) Voltar a etapa (desfaz a última)
-- ---------------------------------------------------------------------
create or replace function public.gaiola_admin_voltar_etapa(p_token text, p_ciclo uuid)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; c0 gaiola_ciclos; ev gaiola_eventos; x jsonb; v jsonb;
        v_rem jsonb := '{}'::jsonb; v_res text; v_apagou boolean := false; v_cli text; v_pec text; v_ult text; v_dia date;
begin
  a := _gaiola_ator_adm(p_token);
  select * into c from gaiola_ciclos where id = p_ciclo for update;
  if not found then raise exception 'Lote não encontrado.'; end if;
  c0 := c;
  if c.status = 'cancelada' then raise exception 'Lote cancelado não volta de etapa.'; end if;

  if c.expedicao_em is not null then
    -- desfaz a conferência da Expedição
    select * into ev from gaiola_eventos where ciclo_id = c.id and acao = 'expedir' order by criado_em desc limit 1;
    if ev.id is not null and coalesce(ev.dados ->> 'modo', '') <> 'confirmacao' then
      raise exception 'Esse lote foi expedido no modo antigo (com embalagens e sobras): ajuste pelo Admin no computador.';
    end if;
    v_dia := (c.expedicao_em at time zone 'America/Sao_Paulo')::date;
    v_rem := _gaiola_adm_tirar_retrabalho(c.id, true);
    with d as (delete from gaiola_erros e where e.ciclo_id = c.id and e.detectado_setor = 'expedicao' returning e.*)
    select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v from d;
    v_rem := v_rem || jsonb_build_object('erros', v);
    if ev.id is not null then
      for x in select * from jsonb_array_elements(ev.alteracoes) loop
        if x ->> 'campo' = 'cliente' then v_cli := x ->> 'de'; end if;
        if x ->> 'campo' = 'codigo_peca' then v_pec := x ->> 'de'; end if;
      end loop;
    end if;
    with d as (delete from gaiola_eventos e where e.ciclo_id = c.id and e.acao in ('expedir', 'encerrar', 'justificar') returning e.*)
    select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v from d;
    v_rem := v_rem || jsonb_build_object('eventos_expedicao', v);
    update gaiola_ciclos set
      cliente = coalesce(v_cli, cliente), codigo_peca = coalesce(v_pec, codigo_peca),
      quantidade = quantidade - coalesce(excesso, 0),
      expedicao_por = null, expedicao_usuario = null, expedicao_em = null,
      embalagem_id = null, embalagem_capacidade = null, embalagens_qtd = null, total_embalado = null,
      sobra_usada = null, embalado_da_gaiola = null, sobra_gerada = null, recebido = null,
      falta = null, falta_justificada = 0, excesso = 0, obs_expedicao = null, encerrado_em = null,
      status = case when recebido_em is not null then 'aguardando_embalagem' else 'em_esmaltacao' end
    where id = c.id
    returning * into c;
    update gaiola_ciclos set teve_erro = recusas > 0 or exists (select 1 from gaiola_erros e where e.ciclo_id = c.id) where id = c.id;
    if c.gaiola is not null then   -- a tag volta para este lote, se ainda estiver livre
      update gaiolas set ciclo_atual = c.id where codigo = c.gaiola and ciclo_atual is null;
    end if;
    perform _gaiola_retrabalho_abater(v_dia, c0.codigo_peca, null::gaiola_ator_t);   -- o saldo devolvido vai para outros lotes do dia
    v_res := 'Desfeita a conferência da Expedição';

  elsif c.status = 'aguardando_embalagem' then
    with d as (delete from gaiola_eventos e where e.ciclo_id = c.id and e.acao = 'receber' returning e.*)
    select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v from d;
    v_rem := jsonb_build_object('eventos', v);
    update gaiola_ciclos set status = 'em_esmaltacao', recebido_por = null, recebido_em = null where id = c.id;
    v_res := 'Desfeito o recebimento da Expedição';

  elsif c.status = 'em_esmaltacao' and c.origem = 'externa' then
    v_rem := _gaiola_adm_apagar_lote(c.id);
    v_apagou := true;
    v_res := 'Apagado o registro da etiqueta azul';

  elsif c.status = 'em_esmaltacao' then
    with d as (delete from gaiola_eventos e where e.ciclo_id = c.id and e.acao = 'iniciar_esmaltacao' returning e.*)
    select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v from d;
    v_rem := jsonb_build_object('eventos', v);
    update gaiola_ciclos set status = 'disponivel_esmaltacao', esmaltacao_por = null, esmaltacao_usuario = null, esmaltacao_em = null
     where id = c.id;
    v_res := 'Desfeito o início da Esmaltação';

  elsif c.status = 'correcao_producao' then
    select * into ev from gaiola_eventos where ciclo_id = c.id and acao = 'recusar' order by criado_em desc limit 1;
    with d as (delete from gaiola_alarmes x where x.evento_id = ev.id returning x.*)
    select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v from d;
    v_rem := jsonb_build_object('alarmes', v, 'evento', to_jsonb(ev));
    delete from gaiola_eventos where id = ev.id;
    with d as (delete from gaiola_erros e where e.ciclo_id = c.id and e.corrigido_em is null returning e.*)
    select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v from d;
    v_rem := v_rem || jsonb_build_object('erros', v);
    update gaiola_ciclos set status = 'disponivel_esmaltacao', recusas = greatest(recusas - 1, 0) where id = c.id
    returning * into c;
    update gaiola_ciclos set teve_erro = recusas > 0 or exists (select 1 from gaiola_erros e where e.ciclo_id = c.id) where id = c.id;
    v_res := 'Desfeita a recusa da Esmaltação';

  else
    select acao into v_ult from gaiola_eventos
     where ciclo_id = c.id and acao in ('liberar_jateamento', 'corrigir') order by criado_em desc limit 1;
    if c.status = 'disponivel_esmaltacao' and c.jateamento_liberado_em is not null and v_ult = 'liberar_jateamento' then
      with d as (delete from gaiola_eventos e where e.ciclo_id = c.id and e.acao = 'liberar_jateamento' returning e.*)
      select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v from d;
      v_rem := jsonb_build_object('eventos', v);
      update gaiola_ciclos set status = 'aguardando_jateamento', jateamento_liberado_por = null, jateamento_liberado_em = null
       where id = c.id;
      v_res := 'Desfeita a liberação do jateamento';
    elsif c.status in ('aguardando_jateamento', 'disponivel_esmaltacao') and c.recusas = 0 then
      v_rem := _gaiola_adm_apagar_lote(c.id);
      v_apagou := true;
      v_res := 'Apagado o apontamento (a gaiola ficou vazia)';
    else
      raise exception 'Esse lote já teve recusa e correção da Produção: para mudar os dados, use "Modificar dados".';
    end if;
  end if;

  if not v_apagou then select * into c from gaiola_ciclos where id = c.id; end if;
  perform _gaiola_adm_log(c0, a, 'voltar', v_res, case when v_apagou then null else to_jsonb(c) end, v_rem);
  return json_build_object('apagado', v_apagou, 'status', case when v_apagou then null else c.status end,
                           'resumo', v_res, 'gaiola', c0.gaiola);
end $$;

-- ---------------------------------------------------------------------
-- 3) Quantidade real da Expedição
-- ---------------------------------------------------------------------
create or replace function public.gaiola_admin_ajustar_recebido(p_token text, p_ciclo uuid, p_recebido integer)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; c0 gaiola_ciclos; v_rem jsonb;
begin
  a := _gaiola_ator_adm(p_token);
  select * into c from gaiola_ciclos where id = p_ciclo for update;
  if not found then raise exception 'Lote não encontrado.'; end if;
  if c.expedicao_em is null then raise exception 'A Expedição ainda não conferiu esse lote.'; end if;
  c0 := c;
  if p_recebido is not distinct from c.recebido then
    return json_build_object('status', c.status, 'nada', true);
  end if;
  v_rem := _gaiola_adm_refazer_expedicao(c.id, c.quantidade - coalesce(c.excesso, 0), p_recebido);
  select * into c from gaiola_ciclos where id = c.id;
  perform _gaiola_adm_log(c0, a, 'recebido', 'Quantidade real: ' || coalesce(c0.recebido::text, '—') || ' → ' || p_recebido,
                          to_jsonb(c), v_rem);
  return json_build_object('status', c.status, 'recebido', c.recebido, 'falta', c.falta, 'excesso', c.excesso,
                           'falta_justificada', c.falta_justificada);
end $$;

revoke all on function public._gaiola_ator_adm(text) from public, anon, authenticated;
revoke all on function public._gaiola_adm_log(gaiola_ciclos, gaiola_ator_t, text, text, jsonb, jsonb) from public, anon, authenticated;
revoke all on function public._gaiola_adm_tirar_retrabalho(uuid, boolean) from public, anon, authenticated;
revoke all on function public._gaiola_adm_refazer_expedicao(uuid, integer, integer) from public, anon, authenticated;
revoke all on function public._gaiola_adm_apagar_lote(uuid) from public, anon, authenticated;
revoke all on function public.gaiola_admin_ajustar_dados(text, uuid, text, text, integer, text, text, text) from public, anon;
revoke all on function public.gaiola_admin_voltar_etapa(text, uuid) from public, anon;
revoke all on function public.gaiola_admin_ajustar_recebido(text, uuid, integer) from public, anon;
grant execute on function public.gaiola_admin_ajustar_dados(text, uuid, text, text, integer, text, text, text) to authenticated;
grant execute on function public.gaiola_admin_voltar_etapa(text, uuid) to authenticated;
grant execute on function public.gaiola_admin_ajustar_recebido(text, uuid, integer) to authenticated;
