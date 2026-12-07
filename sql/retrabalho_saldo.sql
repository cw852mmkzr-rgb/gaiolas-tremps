-- =====================================================================
-- RETRABALHO APONTA DEFEITOS EM TEMPO REAL + FALTA ABATIDA PELO SALDO DO DIA
-- (pedido de 07/12/2026, PROMPT_retrabalho_saldo_diario_v2.pdf). Supabase gaiolas-nfc.
--
-- * Durante a esmaltação o Retrabalho aponta, peça a peça, código + defeito (quadro do
--   FOC044 em gaiola_defeitos). Isso forma o SALDO DO DIA por código de peça (data SP).
-- * Quando a Expedição fecha um lote com falta, _gaiola_retrabalho_abater consome o saldo
--   do dia daquele código (lote que a Expedição fechou primeiro, apontamento mais antigo
--   primeiro). A parte coberta vira justificativa automática por defeito; só a diferença
--   vai para a justificativa manual (gaiola_retrabalho_justificar, motivos manuais).
-- * Apontamento que chega depois do fechamento também abate a falta pendente.
-- * Na virada do dia o saldo "zera": é calculado por data, nada é apagado.
-- Decisões do Eduardo (07/12): "Recuperadas" sai (desativado); dos motivos manuais sai
-- só o que virou defeito do papel FOC044 (Rebarba).
-- Parte de sql/expedicao_amais_corrige.sql (Expedição) e sql/retrabalho.sql (pendências,
-- resumo). Não altera sql/gaiolas_nfc.sql.
-- =====================================================================

-- Código de peça comparado só por letras e números ("401-1" = "401.1" = "4011")
create or replace function public._gaiola_norm_peca(p text)
returns text language sql immutable
set search_path = public, pg_catalog
as $$ select upper(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9]', '', 'g')) $$;

-- ---------------------------------------------------------------------
-- 1. Quadro de defeitos (FOC044 – Relatório de Inspeção Final)
-- ---------------------------------------------------------------------
create table if not exists public.gaiola_defeitos (
  id bigint generated always as identity primary key,
  codigo integer not null unique check (codigo > 0),          -- número da coluna no formulário
  nome text not null unique check (length(nome) between 1 and 80),
  ordem integer not null default 100,
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
alter table public.gaiola_defeitos enable row level security;
drop policy if exists "leitura usuarios ativos" on public.gaiola_defeitos;
create policy "leitura usuarios ativos" on public.gaiola_defeitos for select to authenticated using (_gaiola_usuario_ativo());

insert into public.gaiola_defeitos(codigo, nome, ordem) values
  (16, 'Lascamento', 1), (17, 'Pelamento', 2), (18, 'Escama de Peixe', 3), (19, 'Porosidade', 4),
  (20, 'Empenamento (Quadro)', 5), (21, 'Empenamento (Queimador)', 6), (3, 'Rebarbas', 7),
  (4, 'Arames Amassados (Expedição)', 8), (1, 'Tela Solta', 9), (2, 'Quadro Solto', 10),
  (22, 'Apoio Solto', 11), (23, 'Dimensional', 12), (24, 'Lascamento por Gabaritagem', 13), (25, 'Teste de Aderência', 14)
on conflict (codigo) do nothing;
-- 26 – Total de Rejeição e 27 – Total Esmaltação são calculados (não são defeitos).

-- Admin: criar / renomear / desativar / mudar ordem
create or replace function public.gaiola_salvar_defeito(p_id bigint, p_codigo integer, p_nome text,
  p_ordem integer default null, p_ativo boolean default true)
returns bigint language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare v_id bigint;
begin
  perform _gaiola_exige_perfil(array['admin']);
  if p_codigo is null or p_codigo < 1 then raise exception 'Informe o número do defeito no formulário.'; end if;
  if p_id is null then
    insert into gaiola_defeitos(codigo, nome, ordem, ativo)
    values (p_codigo, _gaiola_txt(p_nome, 'Defeito', 80),
            coalesce(p_ordem, (select coalesce(max(ordem), 0) + 1 from gaiola_defeitos)), coalesce(p_ativo, true))
    returning id into v_id;
  else
    update gaiola_defeitos set codigo = p_codigo, nome = _gaiola_txt(p_nome, 'Defeito', 80),
           ordem = coalesce(p_ordem, ordem), ativo = coalesce(p_ativo, ativo)
     where id = p_id returning id into v_id;
    if v_id is null then raise exception 'Defeito não encontrado.'; end if;
  end if;
  return v_id;
end $$;
revoke all on function public.gaiola_salvar_defeito(bigint, integer, text, integer, boolean) from public, anon;
grant execute on function public.gaiola_salvar_defeito(bigint, integer, text, integer, boolean) to authenticated;

-- ↑ (-1) / ↓ (+1): renumera 1..n na ordem atual e troca com o vizinho
create or replace function public.gaiola_mover_defeito(p_id bigint, p_direcao integer)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare v_pos int; v_viz bigint;
begin
  perform _gaiola_exige_perfil(array['admin']);
  with r as (select id, row_number() over (order by ordem, codigo) as n from gaiola_defeitos)
  update gaiola_defeitos d set ordem = r.n from r where r.id = d.id;
  select ordem into v_pos from gaiola_defeitos where id = p_id;
  if v_pos is null then raise exception 'Defeito não encontrado.'; end if;
  select id into v_viz from gaiola_defeitos where ordem = v_pos + sign(coalesce(p_direcao, 0))::int;
  if v_viz is null then return; end if;
  update gaiola_defeitos set ordem = v_pos where id = v_viz;
  update gaiola_defeitos set ordem = v_pos + sign(p_direcao)::int where id = p_id;
end $$;
revoke all on function public.gaiola_mover_defeito(bigint, integer) from public, anon;
grant execute on function public.gaiola_mover_defeito(bigint, integer) to authenticated;

-- ---------------------------------------------------------------------
-- 2. Motivos da justificativa MANUAL (só a diferença que o retrabalho não cobriu)
-- ---------------------------------------------------------------------
update public.gaiola_motivos set ativo = false where nome in ('Rebarba', 'Recuperadas (voltaram para o lote)');
insert into public.gaiola_motivos(nome, erro_producao, exige_texto, ordem) values
  ('Perda de peça', false, false, 5), ('Falta de apontamento', false, false, 6)
on conflict (nome) do update set ativo = true;
update public.gaiola_motivos set ativo = true where nome in ('Caiu no forno', 'Erro de contagem na produção', 'Outro');
update public.gaiola_motivos set erro_producao = true where nome = 'Erro de contagem na produção';
update public.gaiola_motivos set exige_texto = true where nome = 'Outro';

-- ---------------------------------------------------------------------
-- 3. Apontamentos do Retrabalho, consumo e justificativa automática
-- ---------------------------------------------------------------------
create table if not exists public.gaiola_retrabalho_apont (
  id bigint generated always as identity primary key,
  data date not null,                                        -- dia em São Paulo
  codigo_peca text not null check (length(codigo_peca) between 1 and 60),
  defeito_id bigint not null references public.gaiola_defeitos(id),
  defeito_nome text not null,
  quantidade integer not null check (quantidade > 0),
  consumido integer not null default 0,
  responsavel text not null,
  usuario_id uuid references public.gaiola_usuarios(id) on delete set null,
  dispositivo_id uuid references public.gaiola_dispositivos(id) on delete set null,
  criado_em timestamptz not null default now(),
  constraint gaiola_retrabalho_apont_consumido check (consumido >= 0 and consumido <= quantidade)
);
create index if not exists gaiola_retrabalho_apont_dia on public.gaiola_retrabalho_apont (data, codigo_peca, criado_em);
alter table public.gaiola_retrabalho_apont enable row level security;
drop policy if exists "leitura usuarios ativos" on public.gaiola_retrabalho_apont;
create policy "leitura usuarios ativos" on public.gaiola_retrabalho_apont for select to authenticated using (_gaiola_usuario_ativo());

-- de onde veio cada pedaço abatido (apontamento -> lote), para o Histórico
create table if not exists public.gaiola_retrabalho_consumo (
  id bigint generated always as identity primary key,
  apont_id bigint not null references public.gaiola_retrabalho_apont(id),
  ciclo_id uuid not null references public.gaiola_ciclos(id),
  quantidade integer not null check (quantidade > 0),
  criado_em timestamptz not null default now()
);
create index if not exists gaiola_retrabalho_consumo_ciclo on public.gaiola_retrabalho_consumo (ciclo_id);
alter table public.gaiola_retrabalho_consumo enable row level security;
drop policy if exists "leitura usuarios ativos" on public.gaiola_retrabalho_consumo;
create policy "leitura usuarios ativos" on public.gaiola_retrabalho_consumo for select to authenticated using (_gaiola_usuario_ativo());

do $$ begin
  alter publication supabase_realtime add table public.gaiola_retrabalho_apont;
exception when duplicate_object then null; end $$;

alter table public.gaiola_justificativas add column if not exists automatica boolean not null default false;
alter table public.gaiola_justificativas add column if not exists defeito_id bigint references public.gaiola_defeitos(id);
alter table public.gaiola_justificativas alter column motivo_id drop not null;
alter table public.gaiola_justificativas drop constraint if exists gaiola_justificativas_motivo_ou_auto;
alter table public.gaiola_justificativas add constraint gaiola_justificativas_motivo_ou_auto check (motivo_id is not null or automatica);

-- Abate o saldo do dia nos lotes com falta daquele código (FIFO). Devolve quanto abateu.
create or replace function public._gaiola_retrabalho_abater(p_data date, p_codigo_peca text, a gaiola_ator_t default null)
returns integer language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare c gaiola_ciclos; ap gaiola_retrabalho_apont; ar gaiola_ator_t;
        v_norm text := _gaiola_norm_peca(p_codigo_peca);
        v_pend int; q int; v_tot int; v_total int := 0; v_def jsonb;
begin
  if v_norm = '' or p_data is null then return 0; end if;
  ar := row(a.dispositivo_id, 'retrabalho', 'Retrabalho', a.usuario_id, 'Retrabalho (automático)')::gaiola_ator_t;
  for c in select * from gaiola_ciclos
            where status = 'pendente_justificativa' and _gaiola_norm_peca(codigo_peca) = v_norm
              and (expedicao_em at time zone 'America/Sao_Paulo')::date = p_data
            order by expedicao_em, id for update
  loop
    v_pend := coalesce(c.falta, 0) - c.falta_justificada;
    continue when v_pend <= 0;
    v_tot := 0; v_def := '{}'::jsonb;
    for ap in select * from gaiola_retrabalho_apont
               where data = p_data and _gaiola_norm_peca(codigo_peca) = v_norm and consumido < quantidade
               order by criado_em, id for update
    loop
      exit when v_pend <= 0;
      q := least(ap.quantidade - ap.consumido, v_pend);
      update gaiola_retrabalho_apont set consumido = consumido + q where id = ap.id;
      insert into gaiola_retrabalho_consumo(apont_id, ciclo_id, quantidade) values (ap.id, c.id, q);
      v_def := jsonb_set(v_def, array[ap.defeito_id::text],
                 jsonb_build_object('defeito_id', ap.defeito_id, 'nome', ap.defeito_nome,
                   'quantidade', coalesce((v_def -> ap.defeito_id::text ->> 'quantidade')::int, 0) + q));
      v_pend := v_pend - q;
      v_tot := v_tot + q;
    end loop;
    continue when v_tot = 0;
    insert into gaiola_justificativas(ciclo_id, motivo_id, motivo_nome, quantidade, obs, responsavel, automatica, defeito_id)
    select c.id, null, x ->> 'nome', (x ->> 'quantidade')::int, null, 'Retrabalho (automático)', true, (x ->> 'defeito_id')::bigint
      from jsonb_each(v_def) e(k, x);
    update gaiola_ciclos set falta_justificada = falta_justificada + v_tot,
           status = case when falta_justificada + v_tot >= falta then 'encerrada' else status end,
           encerrado_em = case when falta_justificada + v_tot >= falta then now() else encerrado_em end
     where id = c.id
    returning * into c;
    perform _gaiola_evento(c, ar, 'justificar',
            jsonb_build_object('automatica', true, 'total', v_tot,
                               'defeitos', (select jsonb_agg(x) from jsonb_each(v_def) e(k, x))));
    if c.status = 'encerrada' then perform _gaiola_evento(c, ar, 'encerrar'); end if;
    v_total := v_total + v_tot;
  end loop;
  return v_total;
end $$;
revoke all on function public._gaiola_retrabalho_abater(date, text, gaiola_ator_t) from public, anon, authenticated;

-- Aponta: código + defeito (+ quantidade, normalmente 1) e já abate faltas pendentes do dia
create or replace function public.gaiola_retrabalho_apontar(p_token text, p_codigo_peca text, p_defeito_id bigint, p_quantidade integer default 1)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; d gaiola_defeitos; v_cod text; v_id bigint; v_abat int;
        v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  a := _gaiola_ator(p_token, 'retrabalho');
  if nullif(btrim(coalesce(p_codigo_peca, '')), '') is null then raise exception 'Escolha o código da peça.'; end if;
  select * into d from gaiola_defeitos where id = p_defeito_id and ativo;
  if not found then raise exception 'Defeito inválido.'; end if;
  if p_quantidade is null or p_quantidade < 1 or p_quantidade > 100000 then raise exception 'Quantidade inválida.'; end if;
  -- igual ao cadastro ignorando traço, ponto e espaço (como na etiqueta azul); sem cadastro,
  -- igual ao código de um lote recente (36-92 = 3692), para a planilha não separar o mesmo código
  select codigo into v_cod from gaiola_pecas
   where ativo and _gaiola_norm_peca(codigo) = _gaiola_norm_peca(p_codigo_peca) order by codigo limit 1;
  if v_cod is null then
    select codigo_peca into v_cod from gaiola_ciclos
     where _gaiola_norm_peca(codigo_peca) = _gaiola_norm_peca(p_codigo_peca) order by aberto_em desc limit 1;
  end if;
  v_cod := coalesce(v_cod, upper(_gaiola_txt(p_codigo_peca, 'Código da peça', 60)));
  insert into gaiola_retrabalho_apont(data, codigo_peca, defeito_id, defeito_nome, quantidade, responsavel, usuario_id, dispositivo_id)
  values (v_hoje, v_cod, d.id, d.nome, p_quantidade, a.nome, a.usuario_id, a.dispositivo_id)
  returning id into v_id;
  v_abat := _gaiola_retrabalho_abater(v_hoje, v_cod, a);
  return json_build_object('id', v_id, 'codigo_peca', v_cod, 'defeito', d.nome, 'quantidade', p_quantidade, 'abatido', v_abat);
end $$;
revoke all on function public.gaiola_retrabalho_apontar(text, text, bigint, integer) from public, anon;
grant execute on function public.gaiola_retrabalho_apontar(text, text, bigint, integer) to authenticated;

create or replace function public.gaiola_retrabalho_desfazer(p_token text, p_apont_id bigint)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; ap gaiola_retrabalho_apont;
begin
  a := _gaiola_ator(p_token, 'retrabalho');
  select * into ap from gaiola_retrabalho_apont where id = p_apont_id for update;
  if not found then raise exception 'Apontamento não encontrado.'; end if;
  if ap.consumido > 0 then raise exception 'Esse apontamento já justificou falta de um lote e não pode ser desfeito.'; end if;
  if ap.data <> (now() at time zone 'America/Sao_Paulo')::date then raise exception 'Só dá para desfazer apontamento de hoje.'; end if;
  delete from gaiola_retrabalho_apont where id = ap.id;
  return json_build_object('id', ap.id, 'codigo_peca', ap.codigo_peca, 'defeito', ap.defeito_nome, 'quantidade', ap.quantidade);
end $$;
revoke all on function public.gaiola_retrabalho_desfazer(text, bigint) from public, anon;
grant execute on function public.gaiola_retrabalho_desfazer(text, bigint) to authenticated;

-- Saldo do dia por peça e por defeito
create or replace function public.gaiola_retrabalho_saldo(p_data date default null)
returns table(codigo_peca text, defeito_id bigint, defeito_codigo integer, defeito_nome text, ordem integer,
              apontado bigint, consumido bigint, saldo bigint)
language sql stable security definer
set search_path = public, extensions, pg_catalog
as $$
  select a.codigo_peca, a.defeito_id, d.codigo, a.defeito_nome, d.ordem,
         sum(a.quantidade), sum(a.consumido), sum(a.quantidade - a.consumido)
    from gaiola_retrabalho_apont a join gaiola_defeitos d on d.id = a.defeito_id
   where _gaiola_usuario_ativo() and a.data = coalesce(p_data, (now() at time zone 'America/Sao_Paulo')::date)
   group by a.codigo_peca, a.defeito_id, d.codigo, a.defeito_nome, d.ordem
   order by a.codigo_peca, d.ordem
$$;
revoke all on function public.gaiola_retrabalho_saldo(date) from public, anon;
grant execute on function public.gaiola_retrabalho_saldo(date) to authenticated;


-- ---------------------------------------------------------------------
-- 4. Expedição: depois de gravar a falta, abate o saldo do dia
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
        v_origem_setor text; v_origem_resp text; v_abat int := 0;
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

  -- falta: abate primeiro o saldo do retrabalho de hoje daquele código (sql/retrabalho_saldo.sql)
  if v_falta > 0 then
    v_abat := _gaiola_retrabalho_abater((now() at time zone 'America/Sao_Paulo')::date, c.codigo_peca, a);
    select * into c from gaiola_ciclos where id = c.id;
  end if;

  return json_build_object('status', c.status, 'recebido', v_recebido, 'total_embalado', v_recebido,
                           'falta', v_falta, 'excesso', v_excesso,
                           'do_retrabalho', case when v_falta > 0 then c.falta_justificada else 0 end,
                           'falta_restante', greatest(coalesce(c.falta, 0) - c.falta_justificada, 0));
end $$;

revoke all on function public.gaiola_expedicao_confirmar(text, uuid, integer, text, text, text) from public, anon;
grant execute on function public.gaiola_expedicao_confirmar(text, uuid, integer, text, text, text) to authenticated;


-- ---------------------------------------------------------------------
-- 5. Pendências: a fila do Retrabalho mostra quanto veio do retrabalho (falta_auto)
-- ---------------------------------------------------------------------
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
           'falta_auto', (select coalesce(sum(j.quantidade), 0) from gaiola_justificativas j where j.ciclo_id = c.id and j.automatica),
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
-- 6. Resumo: retrabalho por defeito/peça, falta automática × manual, saldo sem lote
-- ---------------------------------------------------------------------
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
             left join gaiola_motivos m on m.id = j.motivo_id        -- automáticas (retrabalho) não têm motivo
            where not coalesce(m.nao_e_perda, false)
              and (j.criado_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  recup as (select j.* from gaiola_justificativas j join gaiola_motivos m on m.id = j.motivo_id
            where m.nao_e_perda and (j.criado_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  ativos as (select c.*, greatest(c.aberto_em, c.producao_em, c.jateamento_liberado_em, c.esmaltacao_em, c.recebido_em, c.expedicao_em) as desde
               from gaiola_ciclos c
              where c.status in ('aguardando_jateamento','disponivel_esmaltacao','correcao_producao','em_esmaltacao',
                                 'aguardando_embalagem','pendente_justificativa')),
  prog as (select * from gaiola_programacao_status where data between p_ini and p_fim),
  apt  as (select a.*, d.codigo as defeito_codigo from gaiola_retrabalho_apont a join gaiola_defeitos d on d.id = a.defeito_id
            where a.data between p_ini and p_fim)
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
  'retrabalho', jsonb_build_object(
     'pecas', (select coalesce(sum(quantidade), 0) from apt),
     'por_defeito', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select defeito_codigo as codigo, defeito_nome as defeito, sum(quantidade) as pecas
          from apt group by defeito_codigo, defeito_nome order by 3 desc limit 5) x),
     'por_peca', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select codigo_peca as peca, sum(quantidade) as pecas from apt group by codigo_peca order by 2 desc limit 5) x),
     'falta_auto', (select coalesce(sum(quantidade), 0) from jus where automatica),
     'falta_manual', (select coalesce(sum(quantidade), 0) from jus where not automatica),
     'saldo_sem_lote', (select coalesce(sum(quantidade - consumido), 0) from apt)),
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
