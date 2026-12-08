-- =====================================================================
-- CELULAR ADMIN (pedido 08/12/2026): um tipo novo de pareamento que faz
-- TODAS as etapas bipando a tag (Produção, Esmaltação, Expedição, Retrabalho)
-- e abre as telas do PC.
--   * setor do aparelho = 'admin';
--   * NÃO entra sozinho (sem "conta interna" de celular): precisa de login de
--     um usuário com perfil admin (o login fica guardado 4 h, como nos outros);
--   * cada etapa fica registrada no setor da etapa (ex.: 'esmaltacao'), com o
--     nome de quem entrou e o aparelho (ex.: "Admin 01");
--   * sem alarme (o app de alarme não aceita o código de um aparelho Admin).
-- =====================================================================

alter table public.gaiola_dispositivos drop constraint if exists gaiola_dispositivos_setor_check;
alter table public.gaiola_dispositivos add constraint gaiola_dispositivos_setor_check
  check (setor = any (array['producao','esmaltacao','expedicao','retrabalho','admin']));
alter table public.gaiola_ativacoes drop constraint if exists gaiola_ativacoes_setor_check;
alter table public.gaiola_ativacoes add constraint gaiola_ativacoes_setor_check
  check (setor = any (array['producao','esmaltacao','expedicao','retrabalho','admin']));

-- Quem age. No aparelho Admin: só usuário admin, e a ação vale para o setor pedido.
create or replace function public._gaiola_ator(p_token text, p_setor text default null)
returns gaiola_ator_t language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare d gaiola_dispositivos; u gaiola_usuarios; a gaiola_ator_t;
begin
  u := _gaiola_usuario();
  select * into d from gaiola_dispositivos where token_hash = _gaiola_hash(p_token);
  if not found then raise exception 'Este celular não está pareado. Peça o QR de ativação ao administrador.'; end if;
  if not d.ativo then raise exception 'Este celular está BLOQUEADO. Procure o administrador.'; end if;
  if d.setor = 'admin' then
    if not ('admin' = any(u.perfis)) then
      raise exception 'O celular Admin só funciona com usuário administrador.';
    end if;
  elsif not (d.setor = any(u.perfis) or 'admin' = any(u.perfis)) then
    raise exception 'Seu usuário não tem acesso ao setor deste celular (%).', d.setor;
  end if;
  if p_setor is not null and d.setor <> p_setor and d.setor <> 'admin' then
    raise exception 'Esta ação é do celular da %, e este é da %.', p_setor, d.setor;
  end if;
  update gaiola_dispositivos set ultimo_uso = now(), ultimo_usuario = u.id where id = d.id;
  a := (d.id, coalesce(case when d.setor = 'admin' then p_setor end, d.setor), d.apelido, u.id, u.nome);
  return a;
end $$;

-- Gerar o código de pareamento: aceita o tipo Admin.
create or replace function public.gaiola_gerar_ativacao(p_setor text, p_apelido text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; v_cod text; v_exp timestamptz := now() + interval '30 minutes';
begin
  u := _gaiola_exige_perfil(array['admin']);
  if p_setor not in ('producao','esmaltacao','expedicao','retrabalho','admin') then raise exception 'Setor inválido.'; end if;
  v_cod := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
  insert into gaiola_ativacoes(codigo, setor, apelido, criado_por, expira_em)
  values (v_cod, p_setor, _gaiola_txt(p_apelido, 'Nome do celular'), u.id, v_exp);
  return json_build_object('codigo', v_cod, 'expira_em', v_exp);
end $$;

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
  if coalesce(p_app, false) and at.setor = 'admin' then raise exception 'O celular Admin não tem alarme. Pareie pelo site.'; end if;
  v_token := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into gaiola_dispositivos(token_hash, setor, apelido, criado_por)
  values (_gaiola_hash(v_token), at.setor, at.apelido, at.criado_por)
  returning id into v_id;
  update gaiola_ativacoes set usado_em = now(), dispositivo_id = v_id where codigo = at.codigo;
  return json_build_object('token', v_token, 'setor', at.setor, 'apelido', at.apelido);
end $$;

-- O aparelho Admin nunca ganha "conta interna" (seria um admin sem senha).
create or replace function public._gaiola_conta_celular(p_token text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare d gaiola_dispositivos; v_usuario text; v_uid uuid;
begin
  select * into d from gaiola_dispositivos where token_hash = _gaiola_hash(p_token);
  if not found then return null; end if;
  if d.setor = 'admin' then raise exception 'O celular Admin entra só com usuário e PIN de administrador.'; end if;
  v_usuario := _gaiola_usuario_celular(d.id);
  select id into v_uid from gaiola_usuarios where usuario = v_usuario;
  return json_build_object('id', d.id, 'setor', d.setor, 'apelido', d.apelido, 'ativo', d.ativo,
                           'usuario', v_usuario, 'usuario_id', v_uid);
end $$;

create or replace function public._gaiola_conta_celular_vincular(p_disp uuid, p_auth uuid)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare d gaiola_dispositivos;
begin
  select * into d from gaiola_dispositivos where id = p_disp;
  if not found then raise exception 'Celular não encontrado.'; end if;
  if d.setor = 'admin' then raise exception 'O celular Admin entra só com usuário e PIN de administrador.'; end if;
  insert into gaiola_usuarios(id, usuario, nome, perfis, ativo)
  values (p_auth, _gaiola_usuario_celular(d.id), d.apelido, array[d.setor], d.ativo)
  on conflict (id) do update set nome = excluded.nome, perfis = excluded.perfis, ativo = excluded.ativo;
end $$;
revoke all on function public._gaiola_conta_celular(text) from public, anon, authenticated;
revoke all on function public._gaiola_conta_celular_vincular(uuid, uuid) from public, anon, authenticated;
grant execute on function public._gaiola_conta_celular(text) to service_role;
grant execute on function public._gaiola_conta_celular_vincular(uuid, uuid) to service_role;

-- Ler a tag: no aparelho Admin sempre dá para agir na etapa em que o lote está.
create or replace function public.gaiola_ler(p_token text, p_gaiola text default null, p_ciclo uuid default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; g gaiolas; c gaiola_ciclos; v_vez text; v_adm boolean;
begin
  a := _gaiola_ator(p_token);
  v_adm := a.setor = 'admin';
  if p_ciclo is null then
    select * into g from gaiolas where codigo = upper(btrim(coalesce(p_gaiola,'')));
    if not found then raise exception 'Gaiola % não encontrada.', p_gaiola; end if;
    if not g.ativo then raise exception 'Gaiola % está marcada como %.', g.codigo, upper(g.situacao); end if;
    if g.ciclo_atual is null then
      return json_build_object('gaiola', g.codigo, 'status', 'vazia', 'setor_da_vez', 'producao',
                               'meu_setor', a.setor, 'pode_agir', a.setor = 'producao' or v_adm, 'ciclo', null);
    end if;
  end if;
  c := _gaiola_busca_ciclo(p_gaiola, p_ciclo, false);
  v_vez := _gaiola_setor_da_vez(c.status, c.origem);
  if v_vez is distinct from a.setor and not (v_adm and v_vez is not null) then
    return json_build_object('gaiola', c.gaiola, 'codigo', c.codigo, 'status', c.status,
                             'setor_da_vez', v_vez, 'meu_setor', a.setor, 'pode_agir', false);
  end if;
  return json_build_object('gaiola', c.gaiola, 'codigo', c.codigo, 'status', c.status,
                           'setor_da_vez', v_vez, 'meu_setor', a.setor, 'pode_agir', true,
                           'ciclo', _gaiola_ciclo_json(c));
end $$;

-- Lista do início: o aparelho Admin escolhe de qual setor quer ver (p_setor).
drop function if exists public.gaiola_pendencias(text);
create or replace function public.gaiola_pendencias(p_token text, p_setor text default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare a gaiola_ator_t; v json; s text;
begin
  a := _gaiola_ator(p_token);
  s := a.setor;
  if s = 'admin' then
    s := coalesce(p_setor, 'producao');
    if s not in ('producao','esmaltacao','expedicao','retrabalho') then raise exception 'Setor inválido.'; end if;
  end if;
  select coalesce(json_agg(json_build_object(
           'id', c.id, 'codigo', c.codigo, 'gaiola', c.gaiola, 'origem', c.origem, 'status', c.status,
           'cliente', c.cliente, 'codigo_peca', c.codigo_peca, 'quantidade', c.quantidade,
           'recebido', c.recebido, 'falta', c.falta, 'falta_justificada', c.falta_justificada,
           'falta_pendente', coalesce(c.falta,0) - c.falta_justificada,
           'falta_auto', (select coalesce(sum(j.quantidade), 0) from gaiola_justificativas j where j.ciclo_id = c.id and j.automatica),
           'excesso', c.excesso, 'expedicao_em', c.expedicao_em,
           'desde', greatest(c.producao_em, c.jateamento_liberado_em, c.esmaltacao_em, c.recebido_em,
                             c.expedicao_em, c.aberto_em))
           order by case when s = 'retrabalho' then 1
                         when c.status in ('correcao_producao','pendente_justificativa') then 0 else 1 end,
                    case when s = 'retrabalho' then c.expedicao_em end,
                    c.aberto_em), '[]'::json)
    into v
    from gaiola_ciclos c
   where _gaiola_setor_da_vez(c.status, c.origem) = s;
  return json_build_object('setor', s, 'itens', v,
    'pendente_horas', _gaiola_param_num('justificativa_pendente_horas', 4),
    'programacao', case when s = 'esmaltacao' then
      (select coalesce(json_agg(row_to_json(p) order by p.ordem), '[]'::json)
         from gaiola_programacao_status p
        where p.data = (now() at time zone 'America/Sao_Paulo')::date) end);
end $$;
revoke all on function public.gaiola_pendencias(text, text) from public, anon;
grant execute on function public.gaiola_pendencias(text, text) to authenticated;
