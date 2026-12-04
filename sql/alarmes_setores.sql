-- =====================================================================
-- GAIOLAS NFC — ALARMES ENTRE SETORES (notificação no celular)
--   Recusa da Esmaltação  -> alarma os celulares da PRODUÇÃO
--   Falta (Expedição ou correção de quantidade) -> alarma a ESMALTAÇÃO
-- O alarme repete a cada 2 min (até 1 h) até alguém do setor tocar em "Vi",
-- e para sozinho se o problema for resolvido antes.
-- Só ACRESCENTA (2 tabelas, funções, 1 gatilho, 1 job). Nada existente muda.
-- =====================================================================

create table if not exists public.gaiola_alarmes (
  id bigint generated always as identity primary key,
  tipo text not null check (tipo in ('recusa','falta')),
  evento_id bigint unique references public.gaiola_eventos(id),
  ciclo_id uuid not null references public.gaiola_ciclos(id),
  setor_destino text not null check (setor_destino in ('producao','esmaltacao','expedicao')),
  origem_setor text,
  criado_por text,
  titulo text not null,
  mensagem text not null,
  criado_em timestamptz not null default now(),
  ultimo_toque_em timestamptz not null default now(),
  toques integer not null default 1,
  visto_em timestamptz,
  visto_por text,
  visto_usuario uuid references public.gaiola_usuarios(id),
  visto_dispositivo uuid references public.gaiola_dispositivos(id),
  encerrado_em timestamptz,
  encerrado_motivo text
);
create index if not exists gaiola_alarmes_pend_idx on public.gaiola_alarmes (setor_destino) where visto_em is null and encerrado_em is null;
create index if not exists gaiola_alarmes_ciclo_idx on public.gaiola_alarmes (ciclo_id);

-- Celulares inscritos para receber notificação (um por navegador/aparelho)
create table if not exists public.gaiola_push_inscricoes (
  id bigint generated always as identity primary key,
  dispositivo_id uuid not null references public.gaiola_dispositivos(id),
  setor text not null,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  usuario_id uuid references public.gaiola_usuarios(id),
  ativo boolean not null default true,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  ultimo_ok_em timestamptz,
  falhas integer not null default 0
);

alter table public.gaiola_alarmes enable row level security;
alter table public.gaiola_push_inscricoes enable row level security;
revoke all on public.gaiola_alarmes, public.gaiola_push_inscricoes from anon, authenticated;
grant select on public.gaiola_alarmes to authenticated;
drop policy if exists "leitura usuarios ativos" on public.gaiola_alarmes;
create policy "leitura usuarios ativos" on public.gaiola_alarmes for select to authenticated
  using (public._gaiola_usuario_ativo());
-- gaiola_push_inscricoes: sem leitura pelo site (só o servidor)

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin execute 'alter publication supabase_realtime add table public.gaiola_alarmes';
    exception when duplicate_object then null; end;
  end if;
end $$;

-- ---------------------------------------------------------------------
-- Chaves da notificação (VAPID): geradas pela própria Edge Function e
-- guardadas no Vault. A privada nunca sai do servidor.
-- ---------------------------------------------------------------------
create or replace function public._gaiola_vapid()
returns jsonb language sql stable security definer
set search_path = public, pg_catalog
as $$
  select jsonb_build_object(
    'publica', (select decrypted_secret from vault.decrypted_secrets where name = 'gaiolas_vapid_publica'),
    'privada', (select decrypted_secret from vault.decrypted_secrets where name = 'gaiolas_vapid_privada'))
$$;

create or replace function public._gaiola_vapid_salvar(p_publica text, p_privada text)
returns jsonb language plpgsql security definer
set search_path = public, pg_catalog
as $$
begin
  perform pg_advisory_xact_lock(hashtext('gaiolas_vapid'));
  if not exists (select 1 from vault.secrets where name = 'gaiolas_vapid_publica') then
    perform vault.create_secret(p_publica, 'gaiolas_vapid_publica', 'Chave pública das notificações (VAPID)');
    perform vault.create_secret(p_privada, 'gaiolas_vapid_privada', 'Chave privada das notificações (VAPID)');
  end if;
  return _gaiola_vapid();
end $$;

-- O celular precisa da chave PÚBLICA para se inscrever
create or replace function public.gaiola_push_chave_publica()
returns text language sql stable security definer
set search_path = public, pg_catalog
as $$ select decrypted_secret from vault.decrypted_secrets where name = 'gaiolas_vapid_publica' $$;

-- ---------------------------------------------------------------------
-- Disparo: chama a Edge Function gaiolas-push (assíncrono, pg_net)
-- ---------------------------------------------------------------------
create or replace function public._gaiola_alarme_disparar(p_id bigint)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  perform net.http_post(
    url := 'https://pbxdedltrnnsfihissuq.supabase.co/functions/v1/gaiolas-push',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-gaiolas-token', _gaiola_cron_token()),
    body := jsonb_build_object('alarme_id', p_id),
    timeout_milliseconds := 30000);
end $$;

-- Cria o alarme quando acontece uma recusa ou uma falta
create or replace function public._gaiola_trg_alarme_evento()
returns trigger language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare c gaiola_ciclos; v_campos text; v_id bigint; v_falta int;
begin
  if new.ciclo_id is null then return new; end if;
  select * into c from gaiola_ciclos where id = new.ciclo_id;
  if not found then return new; end if;

  if new.acao = 'recusar' then
    select string_agg(_gaiola_campo_nome(v), ', ') into v_campos from jsonb_array_elements_text(coalesce(new.dados -> 'campos', '[]'::jsonb)) v;
    insert into gaiola_alarmes (tipo, evento_id, ciclo_id, setor_destino, origem_setor, criado_por, titulo, mensagem)
    values ('recusa', new.id, c.id, 'producao', new.setor, new.responsavel,
            'Recusa da Esmaltação — ' || coalesce(c.gaiola, c.codigo),
            'Lote ' || c.codigo || ' (' || c.codigo_peca || ' · ' || c.cliente || '). Errado: ' || coalesce(v_campos, '—') ||
            '. Motivo: ' || coalesce(new.motivo, '—') || ' (' || coalesce(new.responsavel, '—') || ').')
    on conflict (evento_id) do nothing
    returning id into v_id;

  elsif new.acao in ('expedir', 'corrigir_quantidade') then
    v_falta := coalesce((new.dados ->> 'falta')::int, 0);
    if v_falta > 0 and c.status = 'pendente_justificativa' then
      insert into gaiola_alarmes (tipo, evento_id, ciclo_id, setor_destino, origem_setor, criado_por, titulo, mensagem)
      values ('falta', new.id, c.id, 'esmaltacao', new.setor, new.responsavel,
              'Falta para justificar — ' || c.codigo,
              case when new.acao = 'expedir'
                then 'Chegaram ' || _gaiola_fmt(c.recebido) || ' de ' || _gaiola_fmt(c.quantidade) || ': falta de ' || _gaiola_fmt(v_falta) || ' pç'
                else 'Quantidade corrigida para ' || _gaiola_fmt(c.quantidade) || ': falta de ' || _gaiola_fmt(v_falta) || ' pç' end ||
              ' (' || c.codigo_peca || ' · ' || c.cliente || '). Registrado por ' || coalesce(new.responsavel, '—') || '.')
      on conflict (evento_id) do nothing
      returning id into v_id;
    end if;
  end if;

  if v_id is not null then perform _gaiola_alarme_disparar(v_id); end if;
  return new;
end $$;

drop trigger if exists gaiola_eventos_alarme on public.gaiola_eventos;
create trigger gaiola_eventos_alarme after insert on public.gaiola_eventos
  for each row execute function public._gaiola_trg_alarme_evento();

-- ---------------------------------------------------------------------
-- Repetição: a cada minuto, toca de novo o que ninguém viu (de 2 em 2 min, até 1 h)
-- e encerra o que já foi resolvido
-- ---------------------------------------------------------------------
create or replace function public._gaiola_alarmes_repetir()
returns integer language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare r record; n integer := 0;
begin
  update gaiola_alarmes a set encerrado_em = now(), encerrado_motivo = 'Resolvido antes de alguém tocar em Vi'
    from gaiola_ciclos c
   where c.id = a.ciclo_id and a.visto_em is null and a.encerrado_em is null
     and ((a.tipo = 'recusa' and c.status <> 'correcao_producao')
       or (a.tipo = 'falta' and c.status <> 'pendente_justificativa'));

  update gaiola_alarmes set encerrado_em = now(), encerrado_motivo = 'Parou de repetir depois de 1 hora sem ninguém ver'
   where visto_em is null and encerrado_em is null and criado_em < now() - interval '1 hour' and toques >= 30;

  for r in update gaiola_alarmes set ultimo_toque_em = now(), toques = toques + 1
            where visto_em is null and encerrado_em is null
              and ultimo_toque_em < now() - interval '115 seconds' and toques < 30
            returning id
  loop
    perform _gaiola_alarme_disparar(r.id);
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------------
-- RPCs do celular pareado
-- ---------------------------------------------------------------------
create or replace function public.gaiola_push_inscrever(p_token text, p_endpoint text, p_p256dh text, p_auth text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t;
begin
  a := _gaiola_ator(p_token);
  if coalesce(p_endpoint, '') !~ '^https://' or coalesce(p_p256dh, '') = '' or coalesce(p_auth, '') = '' then
    raise exception 'Inscrição de notificação inválida.';
  end if;
  insert into gaiola_push_inscricoes (dispositivo_id, setor, endpoint, p256dh, auth, usuario_id)
  values (a.dispositivo_id, a.setor, p_endpoint, p_p256dh, p_auth, a.usuario_id)
  on conflict (endpoint) do update set dispositivo_id = excluded.dispositivo_id, setor = excluded.setor,
    p256dh = excluded.p256dh, auth = excluded.auth, usuario_id = excluded.usuario_id,
    ativo = true, falhas = 0, atualizado_em = now();
  return json_build_object('ok', true, 'setor', a.setor);
end $$;

create or replace function public.gaiola_alarmes_pendentes(p_token text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; v json;
begin
  a := _gaiola_ator(p_token);
  select coalesce(json_agg(json_build_object(
           'id', al.id, 'tipo', al.tipo, 'titulo', al.titulo, 'mensagem', al.mensagem, 'criado_em', al.criado_em,
           'criado_por', al.criado_por, 'toques', al.toques, 'ciclo_id', al.ciclo_id, 'gaiola', c.gaiola, 'lote', c.codigo)
           order by al.criado_em), '[]'::json)
    into v
    from gaiola_alarmes al join gaiola_ciclos c on c.id = al.ciclo_id
   where al.setor_destino = a.setor and al.visto_em is null and al.encerrado_em is null;
  return v;
end $$;

create or replace function public.gaiola_alarme_visto(p_token text, p_id bigint)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; al gaiola_alarmes;
begin
  a := _gaiola_ator(p_token);
  select * into al from gaiola_alarmes where id = p_id for update;
  if not found then raise exception 'Alarme não encontrado.'; end if;
  if al.setor_destino <> a.setor then
    raise exception 'Este alarme é para a %.', case al.setor_destino when 'producao' then 'Produção' when 'esmaltacao' then 'Esmaltação' else 'Expedição' end;
  end if;
  if al.visto_em is null then
    update gaiola_alarmes set visto_em = now(), visto_por = a.nome, visto_usuario = a.usuario_id, visto_dispositivo = a.dispositivo_id
     where id = al.id returning * into al;
  end if;
  return json_build_object('id', al.id, 'visto_em', al.visto_em, 'visto_por', al.visto_por);
end $$;

-- ---------------------------------------------------------------------
-- Permissões
-- ---------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['public._gaiola_vapid()', 'public._gaiola_vapid_salvar(text, text)', 'public._gaiola_alarme_disparar(bigint)',
                           'public._gaiola_trg_alarme_evento()', 'public._gaiola_alarmes_repetir()']
  loop
    execute 'revoke all on function ' || f || ' from public, anon, authenticated';
    execute 'grant execute on function ' || f || ' to service_role';
  end loop;
  foreach f in array array['public.gaiola_push_chave_publica()', 'public.gaiola_push_inscrever(text, text, text, text)',
                           'public.gaiola_alarmes_pendentes(text)', 'public.gaiola_alarme_visto(text, bigint)']
  loop
    execute 'revoke all on function ' || f || ' from public, anon';
    execute 'grant execute on function ' || f || ' to authenticated';
  end loop;
end $$;

select cron.unschedule(jobid) from cron.job where jobname = 'gaiolas_alarmes';
select cron.schedule('gaiolas_alarmes', '* * * * *', 'select public._gaiola_alarmes_repetir()');
