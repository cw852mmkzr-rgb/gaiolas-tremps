-- =====================================================================
-- GAIOLAS NFC — Tremps  (versão 3)
-- Projeto Supabase: gaiolas-nfc (pbxdedltrnnsfihissuq)
--
-- Acesso: usuário + PIN (Supabase Auth)  E  celular pareado (token).
--   A ação só é aceita se o PERFIL do usuário permitir o SETOR do celular.
--   Leitura das tabelas: só usuários ativos. Visualização de uma gaiola
--   (gaiola_ver) é pública, para qualquer celular que ler a tag.
--
-- Fluxo:
--   1. PRODUÇÃO abre (ESMALTAR ou JATEAR; JATEAR só segue após a Produção liberar).
--   2. ESMALTAÇÃO inicia ou recusa; registra etiqueta azul (externa).
--   3. EXPEDIÇÃO recebe (opcional) e registra embalagens / sobras.
--      Falta  > 0 → Esmaltação justifica.
--      Sobrou MAIS que o previsto → volta para quem apontou corrigir a quantidade
--      (Produção nas internas, Esmaltação nas externas).
--   Folha do dia (PCP): depois de FECHADA, qualquer alteração exige justificativa.
--
-- ATENÇÃO: recria tudo do zero (apaga dados de gaiolas). Só rodar em banco vazio.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------
-- LIMPEZA
-- ---------------------------------------------------------------------
drop view if exists public.gaiola_programacao_status;
drop view if exists public.gaiola_ciclos_resumo;
drop view if exists public.gaiola_estoque_saldo;
drop view if exists public.gaiola_dispositivos_publico;
do $$
declare r record;
begin
  for r in select p.oid::regprocedure as f
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and (p.proname like 'gaiola\_%' or p.proname like '\_gaiola\_%')
  loop
    execute 'drop function if exists ' || r.f || ' cascade';
  end loop;
end $$;
drop table if exists public.gaiola_folha_alteracoes cascade;
drop table if exists public.gaiola_folhas cascade;
drop table if exists public.gaiola_programacao cascade;
drop table if exists public.gaiola_parametros cascade;
drop table if exists public.gaiola_estoque_mov cascade;
drop table if exists public.gaiola_justificativas cascade;
drop table if exists public.gaiola_erros cascade;
drop table if exists public.gaiola_eventos cascade;
drop table if exists public.gaiola_ciclos cascade;
drop table if exists public.gaiolas cascade;
drop table if exists public.gaiola_embalagens cascade;
drop table if exists public.gaiola_motivos cascade;
drop table if exists public.gaiola_pecas cascade;
drop table if exists public.gaiola_clientes cascade;
drop table if exists public.gaiola_ativacoes cascade;
drop table if exists public.gaiola_dispositivos cascade;
drop table if exists public.gaiola_usuarios cascade;
drop table if exists public.gaiola_config cascade;
drop sequence if exists public.gaiola_externa_seq;
drop type if exists public.gaiola_ator_t cascade;

-- ---------------------------------------------------------------------
-- USUÁRIOS E CELULARES
-- ---------------------------------------------------------------------
-- Login: e-mail interno "<usuario>@gaiolas.local" + PIN de 6 dígitos (senha do Supabase Auth).
create table public.gaiola_usuarios (
  id uuid primary key references auth.users(id) on delete cascade,
  usuario text not null unique check (usuario ~ '^[a-z0-9._-]{3,30}$'),
  nome text not null check (length(nome) between 1 and 60),
  perfis text[] not null check (cardinality(perfis) > 0 and
         perfis <@ array['producao','esmaltacao','expedicao','pcp','gerencia','admin']),
  ativo boolean not null default true,
  criado_em timestamptz not null default now(),
  ultimo_acesso timestamptz
);

create table public.gaiola_dispositivos (
  id uuid primary key default gen_random_uuid(),
  token_hash text not null unique,
  setor text not null check (setor in ('producao','esmaltacao','expedicao')),
  apelido text not null check (length(apelido) between 1 and 60),
  ativo boolean not null default true,         -- false = BLOQUEADO
  bloqueado_em timestamptz,
  bloqueado_motivo text,
  criado_em timestamptz not null default now(),
  criado_por uuid references public.gaiola_usuarios(id),
  ultimo_uso timestamptz,
  ultimo_usuario uuid references public.gaiola_usuarios(id)
);

-- Código de pareamento (vira QR no admin). Uso único, expira em 30 min.
create table public.gaiola_ativacoes (
  codigo text primary key,
  setor text not null check (setor in ('producao','esmaltacao','expedicao')),
  apelido text not null,
  criado_por uuid references public.gaiola_usuarios(id),
  criado_em timestamptz not null default now(),
  expira_em timestamptz not null,
  usado_em timestamptz,
  dispositivo_id uuid references public.gaiola_dispositivos(id)
);

-- ---------------------------------------------------------------------
-- CADASTROS
-- ---------------------------------------------------------------------
create table public.gaiola_clientes (
  id bigint generated always as identity primary key,
  nome text not null unique check (length(nome) between 1 and 120),
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);

create table public.gaiola_pecas (
  codigo text primary key check (length(codigo) between 1 and 60),
  descricao text check (descricao is null or length(descricao) <= 160),
  cliente text,
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);

create table public.gaiola_embalagens (
  id bigint generated always as identity primary key,
  codigo text not null unique check (length(codigo) between 1 and 40),
  descricao text check (descricao is null or length(descricao) <= 160),
  capacidade integer not null check (capacidade > 0),
  cliente text,
  codigo_peca text,
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);

create table public.gaiola_motivos (
  id bigint generated always as identity primary key,
  nome text not null unique check (length(nome) between 1 and 80),
  erro_producao boolean not null default false,
  exige_texto boolean not null default false,
  ativo boolean not null default true,
  ordem integer not null default 100
);
insert into public.gaiola_motivos(nome, erro_producao, exige_texto, ordem) values
  ('Esmaltação ruim / não esmaltou', false, false, 10),
  ('Rebarba',                        false, false, 20),
  ('Retrabalho',                     false, false, 30),
  ('Peça danificada',                false, false, 40),
  ('Erro de contagem na produção',   true,  false, 50),
  ('Outro',                          false, true,  90);

-- Limites dos alertas e configurações (editáveis pelo admin).
create table public.gaiola_parametros (
  chave text primary key,
  valor jsonb not null,
  descricao text,
  atualizado_por text,
  atualizado_em timestamptz not null default now()
);
insert into public.gaiola_parametros(chave, valor, descricao) values
  ('perda_pct_lote',               '5',   'Alerta: perda acima de X% num lote'),
  ('perda_pct_dia',                '3',   'Alerta: perda acima de X% no dia'),
  ('justificativa_pendente_horas', '4',   'Alerta: falta sem justificativa há mais de X horas'),
  ('parada_etapa_horas',           '24',  'Alerta: lote parado na mesma etapa há mais de X horas'),
  ('sobra_parada_dias',            '15',  'Alerta: sobra parada no estoque há mais de X dias'),
  ('telao_troca_segundos',         '20',  'Telão: tempo de cada página'),
  ('envio_resumo', '{"whatsapp": [], "email": [], "diario": true, "semanal": true, "hora_diario": "18:00"}',
                                          'Destinatários e horários dos resumos automáticos');

-- ---------------------------------------------------------------------
-- GAIOLAS (TAGS), LOTES, HISTÓRICO
-- ---------------------------------------------------------------------
create table public.gaiolas (
  codigo text primary key check (codigo ~ '^ART-[0-9]{4}$'),
  descricao text check (descricao is null or length(descricao) <= 120),
  tag_uid text unique,
  situacao text not null default 'ativa' check (situacao in ('ativa','perdida','danificada')),
  situacao_motivo text,
  ativo boolean not null default true,
  ciclo_atual uuid,                 -- null = tag DISPONÍVEL
  total_ciclos integer not null default 0,   -- quantas vezes já foi usada
  criado_em timestamptz not null default now()
);

create sequence public.gaiola_externa_seq;

create table public.gaiola_ciclos (
  id uuid primary key default gen_random_uuid(),
  codigo text not null unique,               -- ART-0001/3  ou  EXT-000001
  origem text not null check (origem in ('interna','externa')),
  gaiola text references public.gaiolas(codigo),
  numero integer,
  data_apontamento date not null,            -- dia da folha (fuso de São Paulo)
  status text not null check (status in (
    'aguardando_jateamento','disponivel_esmaltacao','correcao_producao',
    'em_esmaltacao','aguardando_embalagem','correcao_quantidade',
    'pendente_justificativa','encerrada','cancelada')),
  destino text check (destino in ('esmaltar','jatear')),

  cliente text not null check (length(cliente) between 1 and 120),
  codigo_peca text not null check (length(codigo_peca) between 1 and 60),
  quantidade integer not null check (quantidade > 0),   -- PREVISTO
  quem_fez text,
  pre_inspecao_por text,

  cliente_original text not null,
  codigo_peca_original text not null,
  quantidade_original integer not null,

  producao_por text, producao_usuario uuid references public.gaiola_usuarios(id), producao_em timestamptz,
  jateamento_liberado_por text, jateamento_liberado_em timestamptz,
  esmaltacao_por text, esmaltacao_usuario uuid references public.gaiola_usuarios(id), esmaltacao_em timestamptz,
  foto_etiqueta text,
  ia_leitura jsonb,
  recebido_por text, recebido_em timestamptz,
  expedicao_por text, expedicao_usuario uuid references public.gaiola_usuarios(id), expedicao_em timestamptz,
  embalagem_id bigint references public.gaiola_embalagens(id),
  embalagem_capacidade integer,
  embalagens_qtd integer,
  total_embalado integer,
  sobra_usada integer,
  embalado_da_gaiola integer,
  sobra_gerada integer,
  recebido integer,             -- embalado_da_gaiola + sobra_gerada (o que chegou)
  falta integer,
  falta_justificada integer not null default 0,
  obs_expedicao text,

  recusas integer not null default 0,
  teve_erro boolean not null default false,
  aberto_em timestamptz not null default now(),
  encerrado_em timestamptz,
  unique (gaiola, numero)
);

alter table public.gaiolas
  add constraint gaiolas_ciclo_atual_fkey foreign key (ciclo_atual) references public.gaiola_ciclos(id);

create table public.gaiola_eventos (
  id bigint generated always as identity primary key,
  ciclo_id uuid references public.gaiola_ciclos(id),
  gaiola text,
  setor text not null,
  dispositivo_id uuid references public.gaiola_dispositivos(id),
  usuario_id uuid references public.gaiola_usuarios(id),
  responsavel text,
  acao text not null check (acao in (
    'cadastro_gaiola','situacao_gaiola','abrir','liberar_jateamento','recusar','corrigir',
    'iniciar_esmaltacao','registrar_externa','receber','expedir','corrigir_quantidade',
    'justificar','encerrar','cancelar')),
  dados jsonb not null default '{}'::jsonb,
  alteracoes jsonb not null default '[]'::jsonb,
  motivo text,
  criado_em timestamptz not null default now()
);

create table public.gaiola_erros (
  id bigint generated always as identity primary key,
  ciclo_id uuid not null references public.gaiola_ciclos(id),
  campo text not null check (campo in ('cliente','codigo_peca','quantidade','quem_fez','pre_inspecao_por')),
  valor_errado text,
  valor_correto text,
  origem_setor text not null,
  origem_responsavel text,
  deixou_passar_setor text,
  deixou_passar_responsavel text,
  detectado_setor text not null,
  detectado_por text not null,
  detectado_em timestamptz not null default now(),
  motivo text,
  corrigido_setor text,
  corrigido_por text,
  corrigido_em timestamptz
);

create table public.gaiola_justificativas (
  id bigint generated always as identity primary key,
  ciclo_id uuid not null references public.gaiola_ciclos(id),
  motivo_id bigint not null references public.gaiola_motivos(id),
  motivo_nome text not null,
  quantidade integer not null check (quantidade > 0),
  obs text,
  responsavel text not null,
  usuario_id uuid references public.gaiola_usuarios(id),
  dispositivo_id uuid references public.gaiola_dispositivos(id),
  criado_em timestamptz not null default now()
);

create table public.gaiola_estoque_mov (
  id bigint generated always as identity primary key,
  cliente text not null,
  codigo_peca text not null,
  quantidade integer not null check (quantidade <> 0),
  tipo text not null check (tipo in ('sobra','uso','ajuste')),
  motivo text,
  ciclo_id uuid references public.gaiola_ciclos(id),
  responsavel text not null,
  usuario_id uuid references public.gaiola_usuarios(id),
  criado_em timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- FOLHA DO DIA (PCP) E PROGRAMAÇÃO
-- ---------------------------------------------------------------------
create table public.gaiola_folhas (
  data date primary key,
  fechada_por text not null,
  fechada_usuario uuid references public.gaiola_usuarios(id),
  fechada_em timestamptz not null default now(),
  total_gaiolas integer not null,
  total_pecas integer not null,
  snapshot jsonb not null,     -- como a folha estava no fechamento (documento oficial)
  obs text
);

create table public.gaiola_folha_alteracoes (
  id bigint generated always as identity primary key,
  data date not null references public.gaiola_folhas(data),
  ciclo_id uuid not null references public.gaiola_ciclos(id),
  campo text not null,
  de text,
  para text,
  justificativa text not null,
  usuario text,
  criado_em timestamptz not null default now()
);

create table public.gaiola_programacao (
  id bigint generated always as identity primary key,
  data date not null,
  versao integer not null,
  ordem integer not null,
  cliente text not null,
  codigo_peca text not null,
  quantidade integer not null check (quantidade > 0),
  obs text,
  ativo boolean not null default true,     -- false = versão substituída (fica guardada)
  criado_por text not null,
  criado_usuario uuid references public.gaiola_usuarios(id),
  criado_em timestamptz not null default now()
);

create index on public.gaiola_ciclos(status);
create index on public.gaiola_ciclos(data_apontamento);
create index on public.gaiola_ciclos(aberto_em);
create index on public.gaiola_ciclos(encerrado_em);
create index on public.gaiola_ciclos(codigo_peca);
create index on public.gaiola_ciclos(cliente);
create index on public.gaiola_eventos(ciclo_id, criado_em);
create index on public.gaiola_eventos(gaiola, criado_em);
create index on public.gaiola_erros(ciclo_id);
create index on public.gaiola_erros(detectado_em);
create index on public.gaiola_justificativas(ciclo_id);
create index on public.gaiola_estoque_mov(cliente, codigo_peca, criado_em);
create index on public.gaiola_programacao(data, ativo);
create index on public.gaiola_folha_alteracoes(data);

-- ---------------------------------------------------------------------
-- FUNÇÕES DE ACESSO
-- ---------------------------------------------------------------------
create function public._gaiola_hash(p_token text)
returns text language sql immutable
set search_path = public, extensions, pg_catalog
as $$ select encode(sha256(convert_to(coalesce(p_token,''), 'UTF8')), 'hex') $$;

create function public._gaiola_txt(p text, p_campo text, p_max int default 60)
returns text language plpgsql immutable
as $$
begin
  p := btrim(coalesce(p, ''));
  if p = '' then raise exception 'Preencha o campo "%".', p_campo; end if;
  if length(p) > p_max then raise exception 'O campo "%" passou de % caracteres.', p_campo, p_max; end if;
  return p;
end $$;

-- Usado pelas políticas de leitura (RLS).
create function public._gaiola_usuario_ativo()
returns boolean language sql stable security definer
set search_path = public, extensions, pg_catalog
as $$ select exists (select 1 from gaiola_usuarios where id = auth.uid() and ativo) $$;

create function public._gaiola_usuario()
returns public.gaiola_usuarios language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios;
begin
  if auth.uid() is null then raise exception 'Faça login com seu usuário e PIN.'; end if;
  select * into u from gaiola_usuarios where id = auth.uid();
  if not found then raise exception 'Usuário sem cadastro no sistema de gaiolas.'; end if;
  if not u.ativo then raise exception 'Usuário bloqueado. Procure o administrador.'; end if;
  update gaiola_usuarios set ultimo_acesso = now() where id = u.id;
  return u;
end $$;

-- Exige um dos perfis (admin sempre passa).
create function public._gaiola_exige_perfil(p_perfis text[])
returns public.gaiola_usuarios language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios;
begin
  u := _gaiola_usuario();
  if not (u.perfis && (p_perfis || array['admin'])) then
    raise exception 'Seu usuário não tem permissão para isso.';
  end if;
  return u;
end $$;

-- Quem está agindo: celular + usuário. O perfil do usuário precisa permitir o setor do celular.
create type public.gaiola_ator_t as (
  dispositivo_id uuid, setor text, apelido text, usuario_id uuid, nome text
);

create function public._gaiola_ator(p_token text, p_setor text default null)
returns public.gaiola_ator_t language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare d gaiola_dispositivos; u gaiola_usuarios; a gaiola_ator_t;
begin
  u := _gaiola_usuario();
  select * into d from gaiola_dispositivos where token_hash = _gaiola_hash(p_token);
  if not found then raise exception 'Este celular não está pareado. Peça o QR de ativação ao administrador.'; end if;
  if not d.ativo then raise exception 'Este celular está BLOQUEADO. Procure o administrador.'; end if;
  if not (d.setor = any(u.perfis) or 'admin' = any(u.perfis)) then
    raise exception 'Seu usuário não tem acesso ao setor deste celular (%).', d.setor;
  end if;
  if p_setor is not null and d.setor <> p_setor then
    raise exception 'Esta ação é do celular da %, e este é da %.', p_setor, d.setor;
  end if;
  update gaiola_dispositivos set ultimo_uso = now(), ultimo_usuario = u.id where id = d.id;
  a := (d.id, d.setor, d.apelido, u.id, u.nome);
  return a;
end $$;

create function public._gaiola_setor_da_vez(p_status text, p_origem text default 'interna')
returns text language sql immutable as $$
  select case p_status
    when 'aguardando_jateamento'  then 'producao'
    when 'correcao_producao'      then 'producao'
    when 'disponivel_esmaltacao'  then 'esmaltacao'
    when 'pendente_justificativa' then 'esmaltacao'
    when 'em_esmaltacao'          then 'expedicao'
    when 'aguardando_embalagem'   then 'expedicao'
    when 'correcao_quantidade'    then case when p_origem = 'externa' then 'esmaltacao' else 'producao' end
    else null end
$$;

create function public._gaiola_saldo(p_cliente text, p_peca text)
returns integer language sql stable security definer
set search_path = public, extensions, pg_catalog
as $$ select coalesce(sum(quantidade), 0)::int from gaiola_estoque_mov
       where cliente = p_cliente and codigo_peca = p_peca $$;

-- Justificativa da alteração (lida pelo gatilho da folha fechada).
create function public._gaiola_justificativa(p text)
returns void language sql
as $$ select set_config('gaiola.justificativa', coalesce(p, ''), true) $$;

create function public._gaiola_ciclo_json(c public.gaiola_ciclos)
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
    'excesso', greatest(coalesce(c.recebido,0) - c.quantidade, 0),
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

create function public._gaiola_busca_ciclo(p_gaiola text, p_ciclo uuid, p_trava boolean)
returns public.gaiola_ciclos language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare c gaiola_ciclos; g gaiolas;
begin
  if p_ciclo is not null then
    if p_trava then select * into c from gaiola_ciclos where id = p_ciclo for update;
    else select * into c from gaiola_ciclos where id = p_ciclo; end if;
    if not found then raise exception 'Lote não encontrado.'; end if;
    return c;
  end if;
  select * into g from gaiolas where codigo = upper(btrim(coalesce(p_gaiola,'')));
  if not found or not g.ativo then raise exception 'Gaiola % não encontrada ou desativada.', p_gaiola; end if;
  if g.ciclo_atual is null then raise exception 'A gaiola % está vazia (tag disponível).', g.codigo; end if;
  if p_trava then select * into c from gaiola_ciclos where id = g.ciclo_atual for update;
  else select * into c from gaiola_ciclos where id = g.ciclo_atual; end if;
  return c;
end $$;

create function public._gaiola_evento(c public.gaiola_ciclos, a public.gaiola_ator_t, p_acao text,
                                      p_dados jsonb default '{}', p_alt jsonb default '[]', p_motivo text default null)
returns void language sql security definer
set search_path = public, extensions, pg_catalog
as $$
  insert into gaiola_eventos(ciclo_id, gaiola, setor, dispositivo_id, usuario_id, responsavel, acao, dados, alteracoes, motivo)
  values (c.id, c.gaiola, a.setor, a.dispositivo_id, a.usuario_id, a.nome, p_acao,
          coalesce(p_dados,'{}'), coalesce(p_alt,'[]'), p_motivo)
$$;

-- ---------------------------------------------------------------------
-- GATILHO: folha fechada → alteração só com justificativa (e fica registrada)
-- ---------------------------------------------------------------------
create function public._gaiola_trg_folha()
returns trigger language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare v_just text; v_usuario text; r record;
begin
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

create trigger gaiola_ciclos_folha before update on public.gaiola_ciclos
  for each row execute function public._gaiola_trg_folha();

-- ---------------------------------------------------------------------
-- RLS: leitura só para usuário ativo; escrita só via RPC
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['gaiola_usuarios','gaiola_dispositivos','gaiola_ativacoes',
                           'gaiola_clientes','gaiola_pecas','gaiola_embalagens','gaiola_motivos','gaiola_parametros',
                           'gaiolas','gaiola_ciclos','gaiola_eventos','gaiola_erros','gaiola_justificativas',
                           'gaiola_estoque_mov','gaiola_folhas','gaiola_folha_alteracoes','gaiola_programacao']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    if t not in ('gaiola_dispositivos','gaiola_ativacoes') then
      execute format('create policy "leitura usuarios ativos" on public.%I for select to authenticated
                      using (public._gaiola_usuario_ativo())', t);
    end if;
  end loop;
end $$;

create view public.gaiola_dispositivos_publico with (security_invoker = false) as
  select d.id, d.setor, d.apelido, d.ativo, d.bloqueado_em, d.bloqueado_motivo, d.criado_em, d.ultimo_uso,
         u.nome as ultimo_usuario_nome
    from public.gaiola_dispositivos d left join public.gaiola_usuarios u on u.id = d.ultimo_usuario
   where public._gaiola_usuario_ativo();

create view public.gaiola_estoque_saldo with (security_invoker = true) as
with m as (
  select cliente, codigo_peca, quantidade, criado_em,
         sum(quantidade) over (partition by cliente, codigo_peca order by criado_em, id) as saldo_apos
    from public.gaiola_estoque_mov
),
zerou as (
  select cliente, codigo_peca, max(criado_em) as ultimo_zero
    from m where saldo_apos <= 0 group by cliente, codigo_peca
)
select m.cliente, m.codigo_peca,
       sum(m.quantidade)::int as saldo,
       min(m.criado_em) filter (where m.quantidade > 0
                                 and (z.ultimo_zero is null or m.criado_em > z.ultimo_zero)) as parado_desde,
       max(m.criado_em) as ultima_mov
  from m left join zerou z using (cliente, codigo_peca)
 group by m.cliente, m.codigo_peca
having sum(m.quantidade) > 0;

create view public.gaiola_ciclos_resumo with (security_invoker = true) as
select c.*,
  _gaiola_setor_da_vez(c.status, c.origem) as setor_da_vez,
  round(extract(epoch from (c.esmaltacao_em - coalesce(c.jateamento_liberado_em, c.producao_em))) / 60.0, 1) as min_ate_esmaltacao,
  round(extract(epoch from (c.expedicao_em - c.esmaltacao_em)) / 60.0, 1) as min_esmaltacao_expedicao,
  round(extract(epoch from (coalesce(c.encerrado_em, now()) - c.aberto_em)) / 60.0, 1) as min_total,
  (coalesce(c.falta,0) - c.falta_justificada) as falta_pendente
from public.gaiola_ciclos c;

create view public.gaiola_programacao_status with (security_invoker = true) as
select p.id, p.data, p.versao, p.ordem, p.cliente, p.codigo_peca, p.quantidade as programado, p.obs,
       p.criado_por, p.criado_em,
       coalesce((select sum(c.quantidade) from public.gaiola_ciclos c
                  where c.cliente = p.cliente and c.codigo_peca = p.codigo_peca and c.status <> 'cancelada'
                    and (c.esmaltacao_em at time zone 'America/Sao_Paulo')::date = p.data), 0)::int as realizado
  from public.gaiola_programacao p
 where p.ativo;

revoke all on public.gaiola_dispositivos_publico, public.gaiola_estoque_saldo,
              public.gaiola_ciclos_resumo, public.gaiola_programacao_status from anon;
grant select on public.gaiola_dispositivos_publico, public.gaiola_estoque_saldo,
                public.gaiola_ciclos_resumo, public.gaiola_programacao_status to authenticated;

-- ---------------------------------------------------------------------
-- PRIMEIRO ADMIN (rodar só no SQL Editor, depois de criar o usuário em Authentication)
-- ---------------------------------------------------------------------
create function public.gaiola_promover_admin(p_email text, p_nome text)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare v_id uuid; v_usuario text;
begin
  select id into v_id from auth.users where lower(email) = lower(btrim(p_email));
  if v_id is null then raise exception 'Usuário % não existe em Authentication.', p_email; end if;
  v_usuario := lower(split_part(btrim(p_email), '@', 1));
  insert into gaiola_usuarios(id, usuario, nome, perfis)
  values (v_id, v_usuario, _gaiola_txt(p_nome, 'Nome'), array['admin'])
  on conflict (id) do update set perfis = array['admin'], ativo = true, nome = excluded.nome;
end $$;

-- ---------------------------------------------------------------------
-- QUEM SOU EU / PAREAMENTO
-- ---------------------------------------------------------------------
create function public.gaiola_eu()
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios;
begin
  u := _gaiola_usuario();
  return json_build_object('id', u.id, 'usuario', u.usuario, 'nome', u.nome, 'perfis', u.perfis);
end $$;

-- Celular + usuário: o que este aparelho pode fazer.
create function public.gaiola_meu_setor(p_token text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t;
begin
  a := _gaiola_ator(p_token);
  return json_build_object('dispositivo_id', a.dispositivo_id, 'setor', a.setor, 'apelido', a.apelido,
                           'usuario_id', a.usuario_id, 'nome', a.nome);
end $$;

-- O celular lê o QR de ativação UMA vez e recebe o token do aparelho.
create function public.gaiola_ativar_dispositivo(p_codigo text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare at gaiola_ativacoes; v_token text; v_id uuid;
begin
  select * into at from gaiola_ativacoes where codigo = upper(btrim(coalesce(p_codigo,''))) for update;
  if not found then raise exception 'Código de ativação inválido.'; end if;
  if at.usado_em is not null then raise exception 'Este código de ativação já foi usado.'; end if;
  if at.expira_em < now() then raise exception 'Este código de ativação expirou. Gere outro no admin.'; end if;
  v_token := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into gaiola_dispositivos(token_hash, setor, apelido, criado_por)
  values (_gaiola_hash(v_token), at.setor, at.apelido, at.criado_por)
  returning id into v_id;
  update gaiola_ativacoes set usado_em = now(), dispositivo_id = v_id where codigo = at.codigo;
  return json_build_object('token', v_token, 'setor', at.setor, 'apelido', at.apelido);
end $$;

-- ---------------------------------------------------------------------
-- ADMIN
-- ---------------------------------------------------------------------
create function public.gaiola_gerar_ativacao(p_setor text, p_apelido text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; v_cod text; v_exp timestamptz := now() + interval '30 minutes';
begin
  u := _gaiola_exige_perfil(array['admin']);
  if p_setor not in ('producao','esmaltacao','expedicao') then raise exception 'Setor inválido.'; end if;
  v_cod := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
  insert into gaiola_ativacoes(codigo, setor, apelido, criado_por, expira_em)
  values (v_cod, p_setor, _gaiola_txt(p_apelido, 'Nome do celular'), u.id, v_exp);
  return json_build_object('codigo', v_cod, 'expira_em', v_exp);
end $$;

create function public.gaiola_bloquear_dispositivo(p_id uuid, p_bloquear boolean, p_motivo text default null)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  perform _gaiola_exige_perfil(array['admin']);
  update gaiola_dispositivos set ativo = not p_bloquear,
         bloqueado_em = case when p_bloquear then now() end,
         bloqueado_motivo = case when p_bloquear then nullif(btrim(p_motivo), '') end
   where id = p_id;
  if not found then raise exception 'Celular não encontrado.'; end if;
end $$;

create function public.gaiola_cadastrar(p_codigo text default null, p_descricao text default null)
returns text language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; v_cod text;
begin
  u := _gaiola_exige_perfil(array['admin']);
  if p_codigo is null or btrim(p_codigo) = '' then
    select 'ART-' || lpad((coalesce(max(substr(codigo,5)::int), 0) + 1)::text, 4, '0') into v_cod from gaiolas;
  else
    v_cod := upper(btrim(p_codigo));
  end if;
  insert into gaiolas(codigo, descricao) values (v_cod, nullif(btrim(p_descricao), ''));
  insert into gaiola_eventos(gaiola, setor, usuario_id, acao, responsavel) values (v_cod, 'admin', u.id, 'cadastro_gaiola', u.nome);
  return v_cod;
end $$;

create function public.gaiola_vincular_tag(p_gaiola text, p_tag_uid text)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  perform _gaiola_exige_perfil(array['admin']);
  update gaiolas set tag_uid = nullif(btrim(p_tag_uid), '') where codigo = upper(btrim(p_gaiola));
  if not found then raise exception 'Gaiola % não existe.', p_gaiola; end if;
end $$;

-- Situação da tag: ativa / perdida / danificada.
create function public.gaiola_marcar_situacao(p_gaiola text, p_situacao text, p_motivo text default null)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; g gaiolas;
begin
  u := _gaiola_exige_perfil(array['admin']);
  if p_situacao not in ('ativa','perdida','danificada') then raise exception 'Situação inválida.'; end if;
  select * into g from gaiolas where codigo = upper(btrim(p_gaiola)) for update;
  if not found then raise exception 'Gaiola % não existe.', p_gaiola; end if;
  if p_situacao <> 'ativa' and nullif(btrim(p_motivo), '') is null then raise exception 'Informe o motivo.'; end if;
  update gaiolas set situacao = p_situacao, situacao_motivo = nullif(btrim(p_motivo), ''),
         ativo = (p_situacao = 'ativa') where codigo = g.codigo;
  insert into gaiola_eventos(ciclo_id, gaiola, setor, usuario_id, acao, responsavel, dados, motivo)
  values (g.ciclo_atual, g.codigo, 'admin', u.id, 'situacao_gaiola', u.nome,
          jsonb_build_object('situacao', p_situacao), nullif(btrim(p_motivo), ''));
end $$;

create function public.gaiola_salvar_cliente(p_nome text, p_ativo boolean default true)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  perform _gaiola_exige_perfil(array['admin']);
  insert into gaiola_clientes(nome, ativo) values (_gaiola_txt(p_nome, 'Cliente', 120), coalesce(p_ativo, true))
  on conflict (nome) do update set ativo = excluded.ativo;
end $$;

create function public.gaiola_salvar_peca(p_codigo text, p_descricao text, p_cliente text default null,
                                          p_ativo boolean default true)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  perform _gaiola_exige_perfil(array['admin']);
  insert into gaiola_pecas(codigo, descricao, cliente, ativo)
  values (upper(_gaiola_txt(p_codigo, 'Código da peça')), nullif(btrim(p_descricao), ''),
          nullif(btrim(p_cliente), ''), coalesce(p_ativo, true))
  on conflict (codigo) do update set descricao = excluded.descricao, cliente = excluded.cliente, ativo = excluded.ativo;
end $$;

create function public.gaiola_salvar_embalagem(p_codigo text, p_descricao text, p_capacidade integer,
                                               p_cliente text default null, p_codigo_peca text default null,
                                               p_ativo boolean default true)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  perform _gaiola_exige_perfil(array['admin']);
  if p_capacidade is null or p_capacidade <= 0 then raise exception 'Capacidade precisa ser maior que zero.'; end if;
  insert into gaiola_embalagens(codigo, descricao, capacidade, cliente, codigo_peca, ativo)
  values (upper(_gaiola_txt(p_codigo, 'Código da embalagem', 40)), nullif(btrim(p_descricao), ''), p_capacidade,
          nullif(btrim(p_cliente), ''), nullif(upper(btrim(p_codigo_peca)), ''), coalesce(p_ativo, true))
  on conflict (codigo) do update set descricao = excluded.descricao, capacidade = excluded.capacidade,
     cliente = excluded.cliente, codigo_peca = excluded.codigo_peca, ativo = excluded.ativo;
end $$;

create function public.gaiola_salvar_motivo(p_nome text, p_erro_producao boolean default false,
                                            p_exige_texto boolean default false, p_ativo boolean default true,
                                            p_ordem integer default 100)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  perform _gaiola_exige_perfil(array['admin']);
  insert into gaiola_motivos(nome, erro_producao, exige_texto, ativo, ordem)
  values (_gaiola_txt(p_nome, 'Motivo', 80), coalesce(p_erro_producao,false), coalesce(p_exige_texto,false),
          coalesce(p_ativo,true), coalesce(p_ordem,100))
  on conflict (nome) do update set erro_producao = excluded.erro_producao, exige_texto = excluded.exige_texto,
     ativo = excluded.ativo, ordem = excluded.ordem;
end $$;

create function public.gaiola_salvar_parametro(p_chave text, p_valor jsonb)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios;
begin
  u := _gaiola_exige_perfil(array['admin']);
  update gaiola_parametros set valor = p_valor, atualizado_por = u.nome, atualizado_em = now() where chave = p_chave;
  if not found then raise exception 'Parâmetro % não existe.', p_chave; end if;
end $$;

create function public.gaiola_ajustar_estoque(p_cliente text, p_codigo_peca text, p_quantidade integer, p_motivo text)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; v_cli text; v_pec text;
begin
  u := _gaiola_exige_perfil(array['admin']);
  v_cli := _gaiola_txt(p_cliente, 'Cliente', 120);
  v_pec := upper(_gaiola_txt(p_codigo_peca, 'Código da peça'));
  if coalesce(p_quantidade,0) = 0 then raise exception 'Informe uma quantidade diferente de zero.'; end if;
  perform pg_advisory_xact_lock(hashtext('gaiola_estoque:' || v_cli || '|' || v_pec));
  if _gaiola_saldo(v_cli, v_pec) + p_quantidade < 0 then raise exception 'O estoque ficaria negativo.'; end if;
  insert into gaiola_estoque_mov(cliente, codigo_peca, quantidade, tipo, motivo, responsavel, usuario_id)
  values (v_cli, v_pec, p_quantidade, 'ajuste', _gaiola_txt(p_motivo, 'Motivo', 200), u.nome, u.id);
end $$;

create function public.gaiola_cancelar_ciclo(p_ciclo uuid, p_motivo text)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; c gaiola_ciclos; v_mot text;
begin
  u := _gaiola_exige_perfil(array['admin']);
  select * into c from gaiola_ciclos where id = p_ciclo for update;
  if not found then raise exception 'Lote não encontrado.'; end if;
  if c.status in ('encerrada','cancelada') then raise exception 'Esse lote já está encerrado.'; end if;
  if c.expedicao_em is not null then
    raise exception 'A Expedição já registrou esse lote; o estoque de sobras já foi movimentado.';
  end if;
  v_mot := _gaiola_txt(p_motivo, 'Motivo', 200);
  perform _gaiola_justificativa('Cancelado pelo admin: ' || v_mot);
  update gaiola_ciclos set status = 'cancelada', encerrado_em = now() where id = c.id;
  insert into gaiola_eventos(ciclo_id, gaiola, setor, usuario_id, acao, responsavel, motivo)
  values (c.id, c.gaiola, 'admin', u.id, 'cancelar', u.nome, v_mot);
  update gaiolas set ciclo_atual = null where ciclo_atual = c.id;
end $$;

-- ---------------------------------------------------------------------
-- LEITURA PELO CELULAR
-- ---------------------------------------------------------------------
create function public.gaiola_ler(p_token text, p_gaiola text default null, p_ciclo uuid default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; g gaiolas; c gaiola_ciclos; v_vez text;
begin
  a := _gaiola_ator(p_token);
  if p_ciclo is null then
    select * into g from gaiolas where codigo = upper(btrim(coalesce(p_gaiola,'')));
    if not found then raise exception 'Gaiola % não encontrada.', p_gaiola; end if;
    if not g.ativo then raise exception 'Gaiola % está marcada como %.', g.codigo, upper(g.situacao); end if;
    if g.ciclo_atual is null then
      return json_build_object('gaiola', g.codigo, 'status', 'vazia', 'setor_da_vez', 'producao',
                               'meu_setor', a.setor, 'pode_agir', a.setor = 'producao', 'ciclo', null);
    end if;
  end if;
  c := _gaiola_busca_ciclo(p_gaiola, p_ciclo, false);
  v_vez := _gaiola_setor_da_vez(c.status, c.origem);
  if v_vez is distinct from a.setor then
    return json_build_object('gaiola', c.gaiola, 'codigo', c.codigo, 'status', c.status,
                             'setor_da_vez', v_vez, 'meu_setor', a.setor, 'pode_agir', false);
  end if;
  return json_build_object('gaiola', c.gaiola, 'codigo', c.codigo, 'status', c.status,
                           'setor_da_vez', v_vez, 'meu_setor', a.setor, 'pode_agir', true,
                           'ciclo', _gaiola_ciclo_json(c));
end $$;

-- Visualização PÚBLICA (qualquer celular que ler a tag), só leitura.
create function public.gaiola_ver(p_gaiola text default null, p_ciclo uuid default null)
returns json language plpgsql stable security definer
set search_path = public, extensions, pg_catalog
as $$
declare g gaiolas; c gaiola_ciclos;
begin
  if p_ciclo is null then
    select * into g from gaiolas where codigo = upper(btrim(coalesce(p_gaiola,'')));
    if not found then raise exception 'Gaiola % não encontrada.', p_gaiola; end if;
    if g.ciclo_atual is null then
      return json_build_object('gaiola', g.codigo, 'status', 'vazia', 'situacao', g.situacao,
                               'setor_da_vez', 'producao', 'ciclo', null);
    end if;
  end if;
  c := _gaiola_busca_ciclo(p_gaiola, p_ciclo, false);
  return json_build_object('gaiola', c.gaiola, 'codigo', c.codigo, 'status', c.status,
                           'setor_da_vez', _gaiola_setor_da_vez(c.status, c.origem), 'ciclo', _gaiola_ciclo_json(c));
end $$;

create function public.gaiola_pendencias(p_token text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; v json;
begin
  a := _gaiola_ator(p_token);
  select coalesce(json_agg(json_build_object(
           'id', c.id, 'codigo', c.codigo, 'gaiola', c.gaiola, 'origem', c.origem, 'status', c.status,
           'cliente', c.cliente, 'codigo_peca', c.codigo_peca, 'quantidade', c.quantidade,
           'falta_pendente', coalesce(c.falta,0) - c.falta_justificada,
           'excesso', greatest(coalesce(c.recebido,0) - c.quantidade, 0),
           'desde', greatest(c.producao_em, c.jateamento_liberado_em, c.esmaltacao_em, c.recebido_em,
                             c.expedicao_em, c.aberto_em))
           order by case when c.status in ('correcao_producao','correcao_quantidade','pendente_justificativa')
                         then 0 else 1 end, c.aberto_em), '[]'::json)
    into v
    from gaiola_ciclos c
   where _gaiola_setor_da_vez(c.status, c.origem) = a.setor;
  return json_build_object('setor', a.setor, 'itens', v,
    'programacao', case when a.setor = 'esmaltacao' then
      (select coalesce(json_agg(row_to_json(p) order by p.ordem), '[]'::json)
         from gaiola_programacao_status p
        where p.data = (now() at time zone 'America/Sao_Paulo')::date) end);
end $$;

-- ---------------------------------------------------------------------
-- ETAPA 1 — PRODUÇÃO
-- ---------------------------------------------------------------------
create function public.gaiola_producao_abrir(
  p_token text, p_gaiola text, p_cliente text, p_codigo_peca text, p_quantidade integer,
  p_quem_fez text, p_pre_inspecao_por text, p_destino text)
returns uuid language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; g gaiolas; v_id uuid; c gaiola_ciclos;
        v_cli text; v_pec text; v_qf text; v_pre text;
begin
  a := _gaiola_ator(p_token, 'producao');
  select * into g from gaiolas where codigo = upper(btrim(coalesce(p_gaiola,''))) for update;
  if not found then raise exception 'Gaiola não encontrada.'; end if;
  if not g.ativo then raise exception 'Gaiola % está marcada como %.', g.codigo, upper(g.situacao); end if;
  if g.ciclo_atual is not null then
    select * into c from gaiola_ciclos where id = g.ciclo_atual;
    raise exception 'Tag em uso: a gaiola % ainda está aberta (lote %, etapa: %).', g.codigo, c.codigo, c.status;
  end if;
  v_cli := _gaiola_txt(p_cliente, 'Cliente', 120);
  v_pec := upper(_gaiola_txt(p_codigo_peca, 'Cód. / Peça'));
  v_qf  := _gaiola_txt(p_quem_fez, 'Quem fez a gaiola');
  v_pre := _gaiola_txt(p_pre_inspecao_por, 'Pré-inspeção aprovado por');
  if p_quantidade is null or p_quantidade <= 0 then raise exception 'Quantidade precisa ser maior que zero.'; end if;
  if p_destino not in ('esmaltar','jatear') then raise exception 'Escolha o destino: Esmaltar ou Jatear.'; end if;

  insert into gaiola_ciclos(codigo, origem, gaiola, numero, data_apontamento, status, destino,
                            cliente, codigo_peca, quantidade, quem_fez, pre_inspecao_por,
                            cliente_original, codigo_peca_original, quantidade_original,
                            producao_por, producao_usuario, producao_em)
  values (g.codigo || '/' || (g.total_ciclos + 1), 'interna', g.codigo, g.total_ciclos + 1,
          (now() at time zone 'America/Sao_Paulo')::date,
          case p_destino when 'jatear' then 'aguardando_jateamento' else 'disponivel_esmaltacao' end, p_destino,
          v_cli, v_pec, p_quantidade, v_qf, v_pre, v_cli, v_pec, p_quantidade, a.nome, a.usuario_id, now())
  returning * into c;
  v_id := c.id;
  update gaiolas set ciclo_atual = v_id, total_ciclos = total_ciclos + 1 where codigo = g.codigo;
  perform _gaiola_evento(c, a, 'abrir',
          jsonb_build_object('cliente', v_cli, 'codigo_peca', v_pec, 'quantidade', p_quantidade,
                             'quem_fez', v_qf, 'pre_inspecao_por', v_pre, 'destino', p_destino));
  return v_id;
end $$;

create function public.gaiola_producao_liberar_jateamento(p_token text, p_gaiola text)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos;
begin
  a := _gaiola_ator(p_token, 'producao');
  c := _gaiola_busca_ciclo(p_gaiola, null, true);
  if c.status <> 'aguardando_jateamento' then raise exception 'Essa gaiola não está aguardando jateamento.'; end if;
  update gaiola_ciclos set status = 'disponivel_esmaltacao',
         jateamento_liberado_por = a.nome, jateamento_liberado_em = now()
   where id = c.id;
  perform _gaiola_evento(c, a, 'liberar_jateamento');
end $$;

-- Correção após recusa da Esmaltação. Se a folha do dia já estiver fechada,
-- a justificativa é obrigatória (o motivo da recusa entra junto).
create function public.gaiola_producao_corrigir(
  p_token text, p_gaiola text, p_cliente text, p_codigo_peca text, p_quantidade integer,
  p_quem_fez text, p_pre_inspecao_por text, p_justificativa text default null)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; v_rec text;
        v_cli text; v_pec text; v_qf text; v_pre text; v_alt jsonb := '[]'::jsonb; v_just text;
begin
  a := _gaiola_ator(p_token, 'producao');
  c := _gaiola_busca_ciclo(p_gaiola, null, true);
  if c.status <> 'correcao_producao' then raise exception 'Essa gaiola não está aguardando correção.'; end if;
  v_cli := _gaiola_txt(p_cliente, 'Cliente', 120);
  v_pec := upper(_gaiola_txt(p_codigo_peca, 'Cód. / Peça'));
  v_qf  := _gaiola_txt(p_quem_fez, 'Quem fez a gaiola');
  v_pre := _gaiola_txt(p_pre_inspecao_por, 'Pré-inspeção aprovado por');
  if p_quantidade is null or p_quantidade <= 0 then raise exception 'Quantidade precisa ser maior que zero.'; end if;

  if v_cli <> c.cliente then v_alt := v_alt || jsonb_build_object('campo','cliente','de',c.cliente,'para',v_cli); end if;
  if v_pec <> c.codigo_peca then v_alt := v_alt || jsonb_build_object('campo','codigo_peca','de',c.codigo_peca,'para',v_pec); end if;
  if p_quantidade <> c.quantidade then v_alt := v_alt || jsonb_build_object('campo','quantidade','de',c.quantidade,'para',p_quantidade); end if;
  if v_qf <> c.quem_fez then v_alt := v_alt || jsonb_build_object('campo','quem_fez','de',c.quem_fez,'para',v_qf); end if;
  if v_pre <> c.pre_inspecao_por then v_alt := v_alt || jsonb_build_object('campo','pre_inspecao_por','de',c.pre_inspecao_por,'para',v_pre); end if;

  select motivo into v_rec from gaiola_eventos where ciclo_id = c.id and acao = 'recusar' order by criado_em desc limit 1;
  v_just := nullif(btrim(coalesce(p_justificativa,'')), '');
  if v_just is null and exists (select 1 from gaiola_folhas where data = c.data_apontamento) and jsonb_array_length(v_alt) > 0 then
    raise exception 'A folha do dia % já foi fechada: escreva a justificativa da correção.',
      to_char(c.data_apontamento, 'DD/MM/YYYY');
  end if;
  perform _gaiola_justificativa(concat_ws(' | ', v_just, 'Recusa da Esmaltação: ' || v_rec));

  update gaiola_erros e set
    valor_correto = case e.campo when 'cliente' then v_cli when 'codigo_peca' then v_pec
                      when 'quantidade' then p_quantidade::text when 'quem_fez' then v_qf else v_pre end,
    corrigido_setor = 'producao', corrigido_por = a.nome, corrigido_em = now()
  where e.ciclo_id = c.id and e.corrigido_em is null;

  update gaiola_ciclos set cliente = v_cli, codigo_peca = v_pec, quantidade = p_quantidade,
         quem_fez = v_qf, pre_inspecao_por = v_pre, status = 'disponivel_esmaltacao',
         producao_por = a.nome, producao_usuario = a.usuario_id, producao_em = now()
   where id = c.id;
  perform _gaiola_evento(c, a, 'corrigir', '{}', v_alt, v_just);
end $$;

-- ---------------------------------------------------------------------
-- ETAPA 2 — ESMALTAÇÃO
-- ---------------------------------------------------------------------
create function public.gaiola_esmaltacao_iniciar(p_token text, p_gaiola text default null, p_ciclo uuid default null)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos;
begin
  a := _gaiola_ator(p_token, 'esmaltacao');
  c := _gaiola_busca_ciclo(p_gaiola, p_ciclo, true);
  if c.status = 'aguardando_jateamento' then
    raise exception 'Bloqueada: essa gaiola ainda está aguardando JATEAMENTO. A Produção precisa liberar.';
  end if;
  if c.status = 'correcao_producao' then raise exception 'Bloqueada: essa gaiola voltou para a Produção corrigir.'; end if;
  if c.status <> 'disponivel_esmaltacao' then raise exception 'Essa gaiola não está disponível para esmaltar.'; end if;
  update gaiola_ciclos set status = 'em_esmaltacao', esmaltacao_por = a.nome, esmaltacao_usuario = a.usuario_id,
         esmaltacao_em = now() where id = c.id;
  perform _gaiola_evento(c, a, 'iniciar_esmaltacao');
end $$;

create function public.gaiola_esmaltacao_recusar(p_token text, p_gaiola text, p_campos text[], p_motivo text)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; v_mot text; v_campo text;
begin
  a := _gaiola_ator(p_token, 'esmaltacao');
  c := _gaiola_busca_ciclo(p_gaiola, null, true);
  if c.status <> 'disponivel_esmaltacao' then raise exception 'Essa gaiola não está disponível para esmaltar.'; end if;
  v_mot := _gaiola_txt(p_motivo, 'Motivo da recusa', 300);
  if p_campos is null or cardinality(p_campos) = 0 then raise exception 'Marque pelo menos um campo errado.'; end if;
  foreach v_campo in array p_campos loop
    if v_campo not in ('cliente','codigo_peca','quantidade','quem_fez','pre_inspecao_por') then
      raise exception 'Campo inválido: %', v_campo;
    end if;
    insert into gaiola_erros(ciclo_id, campo, valor_errado, origem_setor, origem_responsavel,
                             detectado_setor, detectado_por, motivo)
    values (c.id, v_campo,
            case v_campo when 'cliente' then c.cliente when 'codigo_peca' then c.codigo_peca
                         when 'quantidade' then c.quantidade::text when 'quem_fez' then c.quem_fez
                         else c.pre_inspecao_por end,
            'producao', c.producao_por, 'esmaltacao', a.nome, v_mot);
  end loop;
  update gaiola_ciclos set status = 'correcao_producao', recusas = recusas + 1, teve_erro = true where id = c.id;
  perform _gaiola_evento(c, a, 'recusar', jsonb_build_object('campos', to_jsonb(p_campos)), '[]', v_mot);
end $$;

create function public.gaiola_esmaltacao_registrar_externa(
  p_token text, p_cliente text, p_codigo_peca text, p_quantidade integer,
  p_foto_etiqueta text, p_ia_leitura jsonb default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; v_cli text; v_pec text; v_cod text;
begin
  a := _gaiola_ator(p_token, 'esmaltacao');
  v_cli := _gaiola_txt(p_cliente, 'Cliente', 120);
  v_pec := upper(_gaiola_txt(p_codigo_peca, 'Cód. / Peça'));
  if p_quantidade is null or p_quantidade <= 0 then raise exception 'Quantidade precisa ser maior que zero.'; end if;
  v_cod := 'EXT-' || lpad(nextval('gaiola_externa_seq')::text, 6, '0');
  insert into gaiola_ciclos(codigo, origem, data_apontamento, status, cliente, codigo_peca, quantidade,
                            cliente_original, codigo_peca_original, quantidade_original,
                            esmaltacao_por, esmaltacao_usuario, esmaltacao_em, foto_etiqueta, ia_leitura)
  values (v_cod, 'externa', (now() at time zone 'America/Sao_Paulo')::date, 'em_esmaltacao',
          v_cli, v_pec, p_quantidade, v_cli, v_pec, p_quantidade,
          a.nome, a.usuario_id, now(), nullif(btrim(p_foto_etiqueta), ''), p_ia_leitura)
  returning * into c;
  perform _gaiola_evento(c, a, 'registrar_externa',
          jsonb_build_object('cliente', v_cli, 'codigo_peca', v_pec, 'quantidade', p_quantidade,
                             'ia_leitura', p_ia_leitura));
  return json_build_object('id', c.id, 'codigo', c.codigo);
end $$;

-- FALTA: só a Esmaltação justifica (pode ser em partes).
create function public.gaiola_esmaltacao_justificar(p_token text, p_ciclo uuid, p_itens jsonb)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; m gaiola_motivos; it jsonb;
        v_qtd int; v_total int := 0; v_obs text; v_pend int;
begin
  a := _gaiola_ator(p_token, 'esmaltacao');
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
    v_total := v_total + v_qtd;
    insert into gaiola_justificativas(ciclo_id, motivo_id, motivo_nome, quantidade, obs, responsavel, usuario_id, dispositivo_id)
    values (c.id, m.id, m.nome, v_qtd, v_obs, a.nome, a.usuario_id, a.dispositivo_id);
    if m.erro_producao then
      insert into gaiola_erros(ciclo_id, campo, valor_errado, valor_correto, origem_setor, origem_responsavel,
                               deixou_passar_setor, deixou_passar_responsavel, detectado_setor, detectado_por, motivo)
      values (c.id, 'quantidade', c.quantidade::text, (c.quantidade - v_qtd)::text, 'producao', c.producao_por,
              'esmaltacao', c.esmaltacao_por, 'esmaltacao', a.nome, m.nome || coalesce(': ' || v_obs, ''));
    end if;
  end loop;
  if v_total > v_pend then raise exception 'A soma (%) passou da falta pendente (%).', v_total, v_pend; end if;

  update gaiola_ciclos set falta_justificada = falta_justificada + v_total,
         status = case when falta_justificada + v_total = falta then 'encerrada' else status end,
         encerrado_em = case when falta_justificada + v_total = falta then now() else encerrado_em end,
         teve_erro = teve_erro or exists (select 1 from gaiola_erros e where e.ciclo_id = c.id)
   where id = c.id
  returning * into c;
  perform _gaiola_evento(c, a, 'justificar', jsonb_build_object('itens', p_itens, 'total', v_total));
  if c.status = 'encerrada' then perform _gaiola_evento(c, a, 'encerrar'); end if;
  return json_build_object('justificado', v_total, 'pendente', c.falta - c.falta_justificada, 'status', c.status);
end $$;

-- ---------------------------------------------------------------------
-- CORREÇÃO DE QUANTIDADE (chegou MAIS do que o previsto)
-- Quem apontou corrige: Produção (interna) ou Esmaltação (externa).
-- A nova quantidade não pode ser menor do que chegou na Expedição.
-- ---------------------------------------------------------------------
create function public.gaiola_corrigir_quantidade(p_token text, p_ciclo uuid, p_quantidade integer, p_justificativa text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; v_vez text; v_just text; v_falta int; v_ant int;
begin
  a := _gaiola_ator(p_token);
  c := _gaiola_busca_ciclo(null, p_ciclo, true);
  if c.status <> 'correcao_quantidade' then raise exception 'Esse lote não está aguardando correção de quantidade.'; end if;
  v_vez := _gaiola_setor_da_vez(c.status, c.origem);
  if a.setor <> v_vez then raise exception 'Quem corrige este lote é o celular da %.', v_vez; end if;
  v_just := _gaiola_txt(p_justificativa, 'Justificativa', 300);
  if p_quantidade is null or p_quantidade < c.recebido then
    raise exception 'A quantidade não pode ser menor do que chegou na Expedição (% peças).', c.recebido;
  end if;
  v_falta := p_quantidade - c.recebido;
  v_ant := c.quantidade;
  perform _gaiola_justificativa('Correção de quantidade (' || a.setor || '): ' || v_just);

  update gaiola_erros set valor_correto = p_quantidade::text, corrigido_setor = a.setor,
         corrigido_por = a.nome, corrigido_em = now(), motivo = concat_ws(' | ', motivo, v_just)
   where ciclo_id = c.id and campo = 'quantidade' and corrigido_em is null;

  update gaiola_ciclos set quantidade = p_quantidade, falta = v_falta,
         status = case when v_falta > 0 then 'pendente_justificativa' else 'encerrada' end,
         encerrado_em = case when v_falta > 0 then null else now() end
   where id = c.id
  returning * into c;
  perform _gaiola_evento(c, a, 'corrigir_quantidade',
          jsonb_build_object('quantidade', p_quantidade, 'falta', v_falta),
          jsonb_build_array(jsonb_build_object('campo','quantidade','de',v_ant,'para',p_quantidade)),
          v_just);
  if c.status = 'encerrada' then perform _gaiola_evento(c, a, 'encerrar'); end if;
  return json_build_object('status', c.status, 'falta', v_falta);
end $$;

-- ---------------------------------------------------------------------
-- ETAPA 3 — EXPEDIÇÃO
-- ---------------------------------------------------------------------
-- (opcional) a gaiola desceu e chegou na expedição: "aguardando embalagem".
create function public.gaiola_expedicao_receber(p_token text, p_ciclo uuid)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos;
begin
  a := _gaiola_ator(p_token, 'expedicao');
  c := _gaiola_busca_ciclo(null, p_ciclo, true);
  if c.status <> 'em_esmaltacao' then raise exception 'Esse lote não está em esmaltação.'; end if;
  update gaiola_ciclos set status = 'aguardando_embalagem', recebido_por = a.nome, recebido_em = now() where id = c.id;
  perform _gaiola_evento(c, a, 'receber');
end $$;

create function public.gaiola_expedicao_registrar(
  p_token text, p_ciclo uuid, p_cliente text, p_codigo_peca text,
  p_embalagem_id bigint, p_embalagens_qtd integer,
  p_sobra_usada integer, p_sobra_gerada integer, p_obs text default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; c gaiola_ciclos; e gaiola_embalagens;
        v_cli text; v_pec text; v_alt jsonb := '[]'::jsonb; x jsonb; v_status text;
        v_cap int := 0; v_total int; v_emb_gaiola int; v_recebido int; v_falta int; v_excesso int;
        v_obs text; v_saldo int; v_origem_setor text; v_origem_resp text;
begin
  a := _gaiola_ator(p_token, 'expedicao');
  c := _gaiola_busca_ciclo(null, p_ciclo, true);
  if c.status not in ('em_esmaltacao','aguardando_embalagem') then
    raise exception 'Esse lote não está liberado para a Expedição.';
  end if;
  v_cli := _gaiola_txt(p_cliente, 'Cliente', 120);
  v_pec := upper(_gaiola_txt(p_codigo_peca, 'Cód. / Peça'));
  v_obs := nullif(btrim(coalesce(p_obs,'')), '');
  if coalesce(p_embalagens_qtd,-1) < 0 or coalesce(p_sobra_usada,-1) < 0 or coalesce(p_sobra_gerada,-1) < 0 then
    raise exception 'Embalagens, sobra usada e sobra gerada não podem ser negativas.';
  end if;
  if p_embalagens_qtd > 0 then
    select * into e from gaiola_embalagens where id = p_embalagem_id and ativo;
    if not found then raise exception 'Escolha a embalagem.'; end if;
    v_cap := e.capacidade;
  end if;
  v_total := p_embalagens_qtd * v_cap;
  if p_sobra_usada > v_total then raise exception 'A sobra usada não pode ser maior que o total embalado.'; end if;

  perform pg_advisory_xact_lock(hashtext('gaiola_estoque:' || v_cli || '|' || v_pec));
  v_saldo := _gaiola_saldo(v_cli, v_pec);
  if p_sobra_usada > v_saldo then
    raise exception 'Só há % peça(s) de % / % no estoque de sobras.', v_saldo, v_cli, v_pec;
  end if;

  v_emb_gaiola := v_total - p_sobra_usada;
  v_recebido := v_emb_gaiola + p_sobra_gerada;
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

  if p_sobra_usada > 0 then
    insert into gaiola_estoque_mov(cliente, codigo_peca, quantidade, tipo, motivo, ciclo_id, responsavel, usuario_id)
    values (v_cli, v_pec, -p_sobra_usada, 'uso', 'Usada para completar embalagem do lote ' || c.codigo, c.id, a.nome, a.usuario_id);
  end if;
  if p_sobra_gerada > 0 then
    insert into gaiola_estoque_mov(cliente, codigo_peca, quantidade, tipo, motivo, ciclo_id, responsavel, usuario_id)
    values (v_cli, v_pec, p_sobra_gerada, 'sobra', 'Não coube na embalagem – aguardando novo lote', c.id, a.nome, a.usuario_id);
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
    embalagem_id = case when p_embalagens_qtd > 0 then p_embalagem_id end,
    embalagem_capacidade = nullif(v_cap, 0), embalagens_qtd = p_embalagens_qtd,
    total_embalado = v_total, sobra_usada = p_sobra_usada, embalado_da_gaiola = v_emb_gaiola,
    sobra_gerada = p_sobra_gerada, recebido = v_recebido, falta = v_falta, obs_expedicao = v_obs,
    status = v_status,
    encerrado_em = case when v_status = 'encerrada' then now() end,
    teve_erro = teve_erro or jsonb_array_length(v_alt) > 0 or v_excesso > 0
  where id = c.id
  returning * into c;

  perform _gaiola_evento(c, a, 'expedir',
          jsonb_build_object('embalagens_qtd', p_embalagens_qtd, 'capacidade', v_cap, 'total_embalado', v_total,
                             'sobra_usada', p_sobra_usada, 'embalado_da_gaiola', v_emb_gaiola,
                             'sobra_gerada', p_sobra_gerada, 'recebido', v_recebido,
                             'falta', v_falta, 'excesso', v_excesso),
          v_alt, v_obs);
  if c.status = 'encerrada' then perform _gaiola_evento(c, a, 'encerrar'); end if;

  -- a tag fica DISPONÍVEL: a gaiola física já foi esvaziada
  update gaiolas set ciclo_atual = null where ciclo_atual = c.id;

  return json_build_object('status', c.status, 'total_embalado', v_total, 'embalado_da_gaiola', v_emb_gaiola,
                           'sobra_gerada', p_sobra_gerada, 'recebido', v_recebido,
                           'falta', v_falta, 'excesso', v_excesso,
                           'corrige', case when v_excesso > 0 then v_origem_setor end);
end $$;

-- ---------------------------------------------------------------------
-- PCP: fechamento da folha e programação da esmaltação
-- ---------------------------------------------------------------------
create function public.gaiola_fechar_folha(p_data date, p_obs text default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; v_snap jsonb; v_g int; v_p int;
begin
  u := _gaiola_exige_perfil(array['pcp']);
  if p_data is null or p_data > (now() at time zone 'America/Sao_Paulo')::date then
    raise exception 'Data inválida para fechamento.';
  end if;
  if exists (select 1 from gaiola_folhas where data = p_data) then
    raise exception 'A folha de % já foi fechada.', to_char(p_data, 'DD/MM/YYYY');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'lote', codigo, 'origem', origem, 'hora', to_char(aberto_em at time zone 'America/Sao_Paulo', 'HH24:MI'),
           'cliente', cliente, 'codigo_peca', codigo_peca, 'quantidade', quantidade,
           'quem_fez', quem_fez, 'pre_inspecao_por', pre_inspecao_por, 'destino', destino,
           'apontado_por', coalesce(producao_por, esmaltacao_por)) order by aberto_em), '[]'::jsonb),
         count(*), coalesce(sum(quantidade), 0)
    into v_snap, v_g, v_p
    from gaiola_ciclos where data_apontamento = p_data and status <> 'cancelada';
  insert into gaiola_folhas(data, fechada_por, fechada_usuario, total_gaiolas, total_pecas, snapshot, obs)
  values (p_data, u.nome, u.id, v_g, v_p, v_snap, nullif(btrim(p_obs), ''));
  return json_build_object('data', p_data, 'total_gaiolas', v_g, 'total_pecas', v_p);
end $$;

-- Salva a programação do dia (nova versão; a anterior fica guardada).
-- p_itens: [{"cliente": "...", "codigo_peca": "...", "quantidade": 1000, "obs": "..."}]  (na ordem)
create function public.gaiola_pcp_salvar_programacao(p_data date, p_itens jsonb)
returns integer language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; v_versao int; it jsonb; i int := 0;
begin
  u := _gaiola_exige_perfil(array['pcp']);
  if p_data is null then raise exception 'Informe a data.'; end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' then raise exception 'Lista inválida.'; end if;
  perform pg_advisory_xact_lock(hashtext('gaiola_prog:' || p_data));
  select coalesce(max(versao), 0) + 1 into v_versao from gaiola_programacao where data = p_data;
  update gaiola_programacao set ativo = false where data = p_data and ativo;
  for it in select * from jsonb_array_elements(p_itens) loop
    i := i + 1;
    if coalesce((it->>'quantidade')::int, 0) <= 0 then raise exception 'Item %: quantidade precisa ser maior que zero.', i; end if;
    insert into gaiola_programacao(data, versao, ordem, cliente, codigo_peca, quantidade, obs, criado_por, criado_usuario)
    values (p_data, v_versao, i, _gaiola_txt(it->>'cliente', 'Cliente', 120),
            upper(_gaiola_txt(it->>'codigo_peca', 'Cód. / Peça')), (it->>'quantidade')::int,
            nullif(btrim(coalesce(it->>'obs','')), ''), u.nome, u.id);
  end loop;
  return v_versao;
end $$;

-- ---------------------------------------------------------------------
-- PERMISSÕES DAS FUNÇÕES
--   anon: só gaiola_ver e gaiola_ativar_dispositivo
--   authenticated: as públicas (cada uma confere perfil/celular por dentro)
--   gaiola_promover_admin: só SQL Editor
-- ---------------------------------------------------------------------
do $$
declare r record;
begin
  for r in select p.oid::regprocedure as f, p.proname
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and (p.proname like 'gaiola\_%' or p.proname like '\_gaiola\_%')
  loop
    execute 'revoke all on function ' || r.f || ' from public, anon, authenticated';
    if r.proname like 'gaiola\_%' and r.proname <> 'gaiola_promover_admin' then
      execute 'grant execute on function ' || r.f || ' to authenticated';
    end if;
    if r.proname in ('gaiola_ver','gaiola_ativar_dispositivo') then
      execute 'grant execute on function ' || r.f || ' to anon';
    end if;
    if r.proname in ('_gaiola_usuario_ativo','_gaiola_setor_da_vez') then
      execute 'grant execute on function ' || r.f || ' to authenticated';
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- STORAGE: fotos da etiqueta azul (bucket PRIVADO: só usuários logados enviam e veem)
-- ---------------------------------------------------------------------
do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'storage') then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('etiquetas', 'etiquetas', false, 5242880, array['image/jpeg','image/png','image/webp'])
    on conflict (id) do update set public = false, file_size_limit = 5242880,
      allowed_mime_types = array['image/jpeg','image/png','image/webp'];
    execute 'drop policy if exists "etiquetas enviar" on storage.objects';
    execute 'create policy "etiquetas enviar" on storage.objects for insert to authenticated
             with check (bucket_id = ''etiquetas'' and public._gaiola_usuario_ativo())';
    execute 'drop policy if exists "etiquetas ler" on storage.objects';
    execute 'create policy "etiquetas ler" on storage.objects for select to authenticated
             using (bucket_id = ''etiquetas'')';
  end if;
end $$;

-- ---------------------------------------------------------------------
-- REALTIME
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['gaiolas','gaiola_ciclos','gaiola_eventos','gaiola_erros','gaiola_justificativas',
                             'gaiola_estoque_mov','gaiola_folhas','gaiola_programacao']
    loop
      begin execute format('alter publication supabase_realtime add table public.%I', t);
      exception when duplicate_object then null; end;
    end loop;
  end if;
end $$;

-- =====================================================================
-- PRIMEIRO ADMIN:
--   1. Authentication > Users > Add user > Create new user
--      e-mail: SEUUSUARIO@gaiolas.local   senha: PIN de 6 dígitos   [x] Auto Confirm
--   2. SQL Editor:  select public.gaiola_promover_admin('SEUUSUARIO@gaiolas.local', 'Seu Nome');
-- =====================================================================

-- ---------------------------------------------------------------------
-- AJUSTES DE SEGURANÇA (recomendações do Supabase)
-- ---------------------------------------------------------------------
alter function public._gaiola_setor_da_vez(text, text) set search_path = public, pg_catalog;
alter function public._gaiola_justificativa(text) set search_path = public, pg_catalog;
alter function public._gaiola_txt(text, text, integer) set search_path = public, pg_catalog;

-- celulares: leitura por coluna (o hash do token nunca sai do banco)
revoke all on public.gaiola_dispositivos from anon, authenticated;
grant select (id, setor, apelido, ativo, bloqueado_em, bloqueado_motivo, criado_em, ultimo_uso, ultimo_usuario)
  on public.gaiola_dispositivos to authenticated;
drop policy if exists "leitura usuarios ativos" on public.gaiola_dispositivos;
create policy "leitura usuarios ativos" on public.gaiola_dispositivos for select to authenticated
  using (public._gaiola_usuario_ativo());

drop view if exists public.gaiola_dispositivos_publico;
create view public.gaiola_dispositivos_publico with (security_invoker = true) as
  select d.id, d.setor, d.apelido, d.ativo, d.bloqueado_em, d.bloqueado_motivo, d.criado_em, d.ultimo_uso,
         u.nome as ultimo_usuario_nome
    from public.gaiola_dispositivos d left join public.gaiola_usuarios u on u.id = d.ultimo_usuario;
revoke all on public.gaiola_dispositivos_publico from anon;
grant select on public.gaiola_dispositivos_publico to authenticated;
