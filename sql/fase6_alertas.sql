-- =====================================================================
-- GAIOLAS NFC — FASE 6: alertas e resumos automáticos
-- Só ACRESCENTA (extensões, 1 tabela, funções, 1 job). Nada existente muda.
-- O canal começa DESLIGADO: os alertas ficam só registrados até o admin
-- escolher o canal na aba Alertas do admin.
-- =====================================================================
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;

-- ---------------------------------------------------------------------
-- Registro de tudo que foi gerado (alertas e resumos). Nada é apagado.
-- ---------------------------------------------------------------------
create table if not exists public.gaiola_alertas (
  id bigint generated always as identity primary key,
  tipo text not null check (tipo in ('falta_lote','falta_pendente','parado','recusa','a_mais','resumo_diario','resumo_semanal')),
  chave text not null unique,                 -- evita repetir o mesmo alerta
  ciclo_id uuid references public.gaiola_ciclos(id),
  mensagem text not null,
  status text not null default 'pendente' check (status in ('pendente','enviado','sem_canal','sem_movimento','erro')),
  destinos text[],
  enviado_em timestamptz,
  erro text,
  criado_em timestamptz not null default now()
);
create index if not exists gaiola_alertas_criado_idx on public.gaiola_alertas (criado_em desc);
alter table public.gaiola_alertas enable row level security;
revoke all on public.gaiola_alertas from anon, authenticated;
grant select on public.gaiola_alertas to authenticated;
drop policy if exists "leitura usuarios ativos" on public.gaiola_alertas;
create policy "leitura usuarios ativos" on public.gaiola_alertas for select to authenticated
  using (public._gaiola_usuario_ativo());

-- ---------------------------------------------------------------------
-- Configuração (editada no admin pela RPC gaiola_salvar_parametro)
-- ---------------------------------------------------------------------
insert into public.gaiola_parametros (chave, valor, descricao) values
  ('alertas',
   jsonb_build_object(
     'canal', 'desligado',
     'whatsapp', jsonb_build_array('5511963262732'),
     'ativos', jsonb_build_object('falta_lote', true, 'falta_pendente', true, 'parado', true, 'recusa', true, 'a_mais', true),
     'silencio_inicio', '22:00', 'silencio_fim', '06:00', 'hora_semanal', '08:00'),
   'Alertas automáticos: canal (desligado | whatsapp), números, tipos ligados e horário de silêncio')
on conflict (chave) do nothing;

update public.gaiola_parametros
   set valor = jsonb_set(valor, '{whatsapp}', '["5511963262732"]'::jsonb)
 where chave = 'envio_resumo' and coalesce(jsonb_array_length(valor -> 'whatsapp'), 0) = 0;

-- ---------------------------------------------------------------------
-- Token interno (Vault): só o agendador consegue disparar o resumo
-- ---------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from vault.secrets where name = 'gaiolas_cron_token') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(24), 'hex'), 'gaiolas_cron_token',
                                'Token interno: agendador -> Edge Function gaiolas-resumo');
  end if;
end $$;

create or replace function public._gaiola_cron_token()
returns text language sql stable security definer
set search_path = public, pg_catalog
as $$ select decrypted_secret from vault.decrypted_secrets where name = 'gaiolas_cron_token' $$;

-- ---------------------------------------------------------------------
-- Ajudantes de texto
-- ---------------------------------------------------------------------
create or replace function public._gaiola_param_num(p_chave text, p_padrao numeric)
returns numeric language sql stable security definer
set search_path = public, pg_catalog
as $$ select coalesce((select (valor #>> '{}')::numeric from gaiola_parametros where chave = p_chave), p_padrao) $$;

create or replace function public._gaiola_fmt(p numeric)
returns text language sql immutable
set search_path = public, pg_catalog
as $$ select replace(to_char(coalesce(p, 0), 'FM999G999G990'), ',', '.') $$;

create or replace function public._gaiola_pct(p numeric)
returns text language sql immutable
set search_path = public, pg_catalog
as $$ select replace(to_char(coalesce(p, 0), 'FM9990.0'), '.', ',') || '%' $$;

create or replace function public._gaiola_tempo(p interval)
returns text language sql immutable
set search_path = public, pg_catalog
as $$
  select case
    when p < interval '1 hour' then floor(extract(epoch from p) / 60)::int || ' min'
    when p < interval '48 hours' then floor(extract(epoch from p) / 3600)::int || ' h'
    else floor(extract(epoch from p) / 86400)::int || ' dias' end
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
    when 'pendente_justificativa' then 'Falta pendente'
    else p end
$$;

create or replace function public._gaiola_campo_nome(p text)
returns text language sql immutable
set search_path = public, pg_catalog
as $$
  select case p
    when 'cliente' then 'cliente' when 'codigo_peca' then 'peça' when 'quantidade' then 'quantidade'
    when 'quem_fez' then 'quem fez' when 'pre_inspecao_por' then 'pré-inspeção' else p end
$$;

-- ---------------------------------------------------------------------
-- 1) Detecta os alertas (cada um uma vez; lembretes 1x por dia)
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

  -- Falta acima do limite num lote (no registro da Expedição)
  if coalesce((liga ->> 'falta_lote')::boolean, true) then
    insert into gaiola_alertas (tipo, chave, ciclo_id, mensagem)
    select 'falta_lote', 'falta_lote:' || c.id, c.id,
           '*Gaiolas — falta de ' || _gaiola_pct(c.falta * 100.0 / c.quantidade) || ' no lote*' || nl ||
           'Lote ' || c.codigo || ' (' || c.codigo_peca || ' · ' || c.cliente || ')' || nl ||
           'Previsto ' || _gaiola_fmt(c.quantidade) || ', chegou ' || _gaiola_fmt(c.recebido) ||
           ': faltam ' || _gaiola_fmt(c.falta) || ' peças.' || nl ||
           'Registrado por ' || coalesce(c.expedicao_por, '—') || ' às ' ||
           to_char(c.expedicao_em at time zone 'America/Sao_Paulo', 'HH24:MI') || '. A Esmaltação precisa justificar.'
      from gaiola_ciclos c
     where c.expedicao_em > now() - interval '2 days'
       and coalesce(c.falta, 0) > 0
       and c.falta * 100.0 / c.quantidade > lim_falta
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  -- Falta sem justificar há mais de X horas (lembrete 1x por dia)
  if coalesce((liga ->> 'falta_pendente')::boolean, true) then
    insert into gaiola_alertas (tipo, chave, ciclo_id, mensagem)
    select 'falta_pendente', 'falta_pendente:' || c.id || ':' || v_hoje, c.id,
           '*Gaiolas — falta sem justificar*' || nl ||
           'Lote ' || c.codigo || ' (' || c.codigo_peca || ' · ' || c.cliente || '): ' ||
           _gaiola_fmt(c.falta - c.falta_justificada) || ' peças sem justificativa há ' || _gaiola_tempo(now() - c.expedicao_em) || '.' || nl ||
           'Quem justifica: Esmaltação.'
      from gaiola_ciclos c
     where c.status = 'pendente_justificativa'
       and c.expedicao_em < now() - make_interval(hours => lim_pend::int)
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  -- Lote parado na mesma etapa há mais de X horas (lembrete 1x por dia)
  if coalesce((liga ->> 'parado')::boolean, true) then
    insert into gaiola_alertas (tipo, chave, ciclo_id, mensagem)
    select 'parado', 'parado:' || x.id || ':' || x.status || ':' || v_hoje, x.id,
           '*Gaiolas — lote parado*' || nl ||
           coalesce('Gaiola ' || x.gaiola || ', l', 'L') || 'ote ' || x.codigo || ' (' || x.codigo_peca || ' · ' || x.cliente || ', ' ||
           _gaiola_fmt(x.quantidade) || ' pç)' || nl ||
           'Está em "' || _gaiola_status_nome(x.status) || '" há ' || _gaiola_tempo(now() - x.desde) || '.' ||
           coalesce(nl || 'Com quem: ' || case _gaiola_setor_da_vez(x.status, x.origem)
             when 'producao' then 'Produção' when 'esmaltacao' then 'Esmaltação' when 'expedicao' then 'Expedição' end || '.', '')
      from (select c.*, greatest(c.aberto_em, c.producao_em, c.jateamento_liberado_em, c.esmaltacao_em, c.recebido_em, c.expedicao_em) as desde
              from gaiola_ciclos c
             where c.status in ('aguardando_jateamento','disponivel_esmaltacao','correcao_producao',
                                'em_esmaltacao','aguardando_embalagem','correcao_quantidade')) x
     where x.desde < now() - make_interval(hours => lim_parado::int)
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  -- Recusa da Esmaltação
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

  -- Chegou peça a mais
  if coalesce((liga ->> 'a_mais')::boolean, true) then
    insert into gaiola_alertas (tipo, chave, ciclo_id, mensagem)
    select 'a_mais', 'a_mais:' || r.id, c.id,
           '*Gaiolas — chegou peça a mais*' || nl ||
           'Lote ' || c.codigo || ' (' || c.codigo_peca || ' · ' || c.cliente || ')' || nl ||
           r.motivo || '.' || nl ||
           'Volta para a ' || case when c.origem = 'externa' then 'Esmaltação' else 'Produção' end || ' corrigir a quantidade.'
      from gaiola_erros r join gaiola_ciclos c on c.id = r.ciclo_id
     where r.detectado_setor = 'expedicao' and r.campo = 'quantidade' and r.motivo like 'Chegaram %'
       and r.detectado_em > now() - interval '2 days'
    on conflict (chave) do nothing;
    get diagnostics k = row_count; n := n + k;
  end if;

  return n;
end $$;

-- ---------------------------------------------------------------------
-- 2) Envia os alertas pendentes (MR.ROBOT), respeitando canal e silêncio
-- ---------------------------------------------------------------------
create or replace function public._gaiola_alertas_enviar()
returns integer language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare
  cfg jsonb := coalesce((select valor from gaiola_parametros where chave = 'alertas'), '{}'::jsonb);
  agora time := (now() at time zone 'America/Sao_Paulo')::time;
  ini time;
  fim time;
  fones text[];
  r record;
  f text;
  n integer := 0;
begin
  if coalesce(cfg ->> 'canal', 'desligado') <> 'whatsapp' then
    -- sem canal: fica só registrado (aparece no admin), nunca é enviado depois
    update gaiola_alertas set status = 'sem_canal' where status = 'pendente' and tipo not like 'resumo%';
    return 0;
  end if;

  ini := coalesce(nullif(cfg ->> 'silencio_inicio', ''), '22:00')::time;
  fim := coalesce(nullif(cfg ->> 'silencio_fim', ''), '06:00')::time;
  if (ini > fim and (agora >= ini or agora < fim)) or (ini < fim and agora >= ini and agora < fim) then
    return 0;   -- horário de silêncio: fica pendente e sai depois
  end if;

  select array_agg(distinct x) into fones
    from jsonb_array_elements_text(coalesce(cfg -> 'whatsapp', '[]'::jsonb)) x
   where x ~ '^[0-9]{10,15}$';
  if fones is null then
    update gaiola_alertas set status = 'erro', erro = 'Nenhum número de WhatsApp cadastrado.'
     where status = 'pendente' and tipo not like 'resumo%';
    return 0;
  end if;

  for r in select * from gaiola_alertas
            where status = 'pendente' and tipo not like 'resumo%'
            order by id limit 30 for update skip locked
  loop
    foreach f in array fones loop
      perform net.http_post(
        url := 'https://dtsrisqueekmommmoqxf.supabase.co/functions/v1/whatsapp-bot',
        headers := '{"Content-Type": "application/json"}'::jsonb,
        body := jsonb_build_object('tipo', 'alerta', 'phone', f, 'mensagem', r.mensagem,
                                   'dedup_key', 'gaiolas_' || r.chave || '_' || f),
        timeout_milliseconds := 20000);
    end loop;
    update gaiola_alertas set status = 'enviado', destinos = fones, enviado_em = now() where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------------
-- 3) Números do resumo (diário ou semanal) — usados pela Edge Function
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
            where (j.criado_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  ativos as (select c.*, greatest(c.aberto_em, c.producao_em, c.jateamento_liberado_em, c.esmaltacao_em, c.recebido_em, c.expedicao_em) as desde
               from gaiola_ciclos c
              where c.status in ('aguardando_jateamento','disponivel_esmaltacao','correcao_producao','em_esmaltacao',
                                 'aguardando_embalagem','correcao_quantidade','pendente_justificativa')),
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
     'por_motivo', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select motivo_nome as motivo, sum(quantidade) as pecas from jus group by motivo_nome order by 2 desc limit 4) x),
     'por_peca', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select codigo_peca as peca, sum(quantidade) as pecas from jus group by codigo_peca order by 2 desc limit 3) x)),
  'recusas', (select count(*) from gaiola_eventos where acao = 'recusar'
                and (criado_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  'a_mais', (select count(*) from gaiola_erros where detectado_setor = 'expedicao' and campo = 'quantidade' and motivo like 'Chegaram %'
               and (detectado_em at time zone 'America/Sao_Paulo')::date between p_ini and p_fim),
  'programado', (select coalesce(sum(programado), 0) from prog),
  'realizado', (select coalesce(sum(least(realizado, programado)), 0) from prog),
  'agora', jsonb_build_object(
     'patio_pecas', (select coalesce(sum(quantidade), 0) from ativos where status in ('disponivel_esmaltacao','aguardando_jateamento','correcao_producao')),
     'faltas_lotes', (select count(*) from ativos where status = 'pendente_justificativa'),
     'faltas_pecas', (select coalesce(sum(falta - falta_justificada), 0) from ativos where status = 'pendente_justificativa'),
     'correcoes', (select count(*) from ativos where status in ('correcao_producao','correcao_quantidade')),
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

-- ---------------------------------------------------------------------
-- 4) Agendador: a cada 15 min confere alertas e, na hora certa, pede o resumo
-- ---------------------------------------------------------------------
create or replace function public._gaiola_chamar_resumo(p_tipo text, p_ini date, p_fim date, p_chave text)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  perform net.http_post(
    url := 'https://pbxdedltrnnsfihissuq.supabase.co/functions/v1/gaiolas-resumo',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-gaiolas-token', _gaiola_cron_token()),
    body := jsonb_build_object('tipo', p_tipo, 'ini', p_ini, 'fim', p_fim, 'chave', p_chave),
    timeout_milliseconds := 60000);
end $$;

create or replace function public._gaiola_cron()
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare
  cfg jsonb := coalesce((select valor from gaiola_parametros where chave = 'alertas'), '{}'::jsonb);
  res jsonb := coalesce((select valor from gaiola_parametros where chave = 'envio_resumo'), '{}'::jsonb);
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  agora time := (now() at time zone 'America/Sao_Paulo')::time;
  h time;
  v_chave text;
begin
  perform _gaiola_alertas_verificar();
  perform _gaiola_alertas_enviar();

  -- Resumos só com canal ligado (sem canal não gasta IA à toa)
  if coalesce(cfg ->> 'canal', 'desligado') <> 'whatsapp' then return; end if;

  if coalesce((res ->> 'diario')::boolean, true) then
    h := coalesce(nullif(res ->> 'hora_diario', ''), '18:00')::time;
    if agora >= h and agora < h + interval '2 hours' then
      v_chave := 'resumo_diario:' || v_hoje;
      insert into gaiola_alertas (tipo, chave, mensagem) values ('resumo_diario', v_chave, '(gerando o resumo)')
      on conflict (chave) do nothing;
      if found then perform _gaiola_chamar_resumo('diario', v_hoje, v_hoje, v_chave); end if;
    end if;
  end if;

  -- Semanal: segunda-feira, semana anterior (segunda a domingo)
  if coalesce((res ->> 'semanal')::boolean, true) and extract(isodow from v_hoje) = 1 then
    h := coalesce(nullif(cfg ->> 'hora_semanal', ''), '08:00')::time;
    if agora >= h and agora < h + interval '2 hours' then
      v_chave := 'resumo_semanal:' || (v_hoje - 7);
      insert into gaiola_alertas (tipo, chave, mensagem) values ('resumo_semanal', v_chave, '(gerando o resumo)')
      on conflict (chave) do nothing;
      if found then perform _gaiola_chamar_resumo('semanal', v_hoje - 7, v_hoje - 1, v_chave); end if;
    end if;
  end if;
end $$;

-- ---------------------------------------------------------------------
-- Permissões: nada disso é chamável pelo site (só o banco e a Edge Function)
-- ---------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array[
    'public._gaiola_cron_token()', 'public._gaiola_param_num(text, numeric)', 'public._gaiola_fmt(numeric)',
    'public._gaiola_pct(numeric)', 'public._gaiola_tempo(interval)', 'public._gaiola_status_nome(text)',
    'public._gaiola_campo_nome(text)', 'public._gaiola_alertas_verificar()', 'public._gaiola_alertas_enviar()',
    'public._gaiola_resumo_dados(date, date)', 'public._gaiola_chamar_resumo(text, date, date, text)', 'public._gaiola_cron()']
  loop
    execute 'revoke all on function ' || f || ' from public, anon, authenticated';
    execute 'grant execute on function ' || f || ' to service_role';
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- Job a cada 15 minutos
-- ---------------------------------------------------------------------
select cron.unschedule(jobid) from cron.job where jobname = 'gaiolas_cron';
select cron.schedule('gaiolas_cron', '*/15 * * * *', 'select public._gaiola_cron()');
