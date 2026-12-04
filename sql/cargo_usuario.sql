-- =====================================================================
-- CARGO DO USUÁRIO (pedido de 04/12/2026)
-- Texto livre mostrado embaixo do nome no topo (ex.: "Líder gabaritagem").
-- Só exibição: as permissões continuam pelos perfis.
-- Tabela à parte para não alterar gaiola_usuarios (schema original fixo).
-- =====================================================================
create table if not exists public.gaiola_usuario_cargo (
  usuario_id uuid primary key references public.gaiola_usuarios(id) on delete cascade,
  cargo text not null check (length(btrim(cargo)) between 1 and 40),
  alterado_em timestamptz not null default now(),
  alterado_por uuid references public.gaiola_usuarios(id)
);
alter table public.gaiola_usuario_cargo enable row level security;
drop policy if exists "leitura usuarios ativos" on public.gaiola_usuario_cargo;
create policy "leitura usuarios ativos" on public.gaiola_usuario_cargo for select to authenticated
  using (public._gaiola_usuario_ativo());

-- Admin define (ou apaga, com texto vazio) o cargo de um usuário.
create or replace function public.gaiola_definir_cargo(p_usuario uuid, p_cargo text)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; v text := nullif(btrim(coalesce(p_cargo, '')), '');
begin
  u := _gaiola_exige_perfil(array['admin']);
  if not exists (select 1 from gaiola_usuarios where id = p_usuario) then raise exception 'Usuário não encontrado.'; end if;
  if v is null then
    delete from gaiola_usuario_cargo where usuario_id = p_usuario;
  else
    if length(v) > 40 then raise exception 'Cargo: até 40 letras.'; end if;
    insert into gaiola_usuario_cargo(usuario_id, cargo, alterado_por) values (p_usuario, v, u.id)
    on conflict (usuario_id) do update set cargo = excluded.cargo, alterado_em = now(), alterado_por = excluded.alterado_por;
  end if;
end $$;
revoke all on function public.gaiola_definir_cargo(uuid, text) from public, anon;
grant execute on function public.gaiola_definir_cargo(uuid, text) to authenticated;

-- gaiola_eu passa a devolver também o cargo (null quando não tem).
create or replace function public.gaiola_eu()
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios;
begin
  u := _gaiola_usuario();
  return json_build_object('id', u.id, 'usuario', u.usuario, 'nome', u.nome, 'perfis', u.perfis,
    'cargo', (select cargo from gaiola_usuario_cargo where usuario_id = u.id));
end $$;

-- MIKE já estava com "Líder gabaritagem" fixo no site; passa para o banco.
insert into public.gaiola_usuario_cargo(usuario_id, cargo)
select id, 'Líder gabaritagem' from public.gaiola_usuarios where usuario = 'mike'
on conflict (usuario_id) do nothing;
