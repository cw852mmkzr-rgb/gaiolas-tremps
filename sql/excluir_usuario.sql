-- =====================================================================
-- EXCLUIR USUÁRIO — só o Admin (pedido de 04/12/2026)
-- Tenta apagar de vez (conta de login + cadastro + cargo). Se o usuário já
-- registrou algo (lote, evento, folha, justificativa, alarme visto...), o
-- banco não deixa apagar: aí ele é BLOQUEADO e some da lista de Usuários;
-- o nome continua no histórico. Não dá para excluir a si mesmo, o último
-- admin ativo, nem as contas internas dos celulares (cel-…).
-- =====================================================================
create table if not exists public.gaiola_usuarios_excluidos (
  usuario_id uuid primary key references public.gaiola_usuarios(id),
  excluido_em timestamptz not null default now(),
  excluido_por uuid references public.gaiola_usuarios(id),
  motivo text
);
alter table public.gaiola_usuarios_excluidos enable row level security;
drop policy if exists "leitura usuarios ativos" on public.gaiola_usuarios_excluidos;
create policy "leitura usuarios ativos" on public.gaiola_usuarios_excluidos for select to authenticated
  using (public._gaiola_usuario_ativo());

create or replace function public.gaiola_excluir_usuario(p_id uuid, p_motivo text default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare eu gaiola_usuarios; alvo gaiola_usuarios;
begin
  eu := _gaiola_exige_perfil(array['admin']);
  select * into alvo from gaiola_usuarios where id = p_id for update;
  if not found then raise exception 'Usuário não encontrado.'; end if;
  if alvo.id = eu.id then raise exception 'Você não pode excluir o seu próprio usuário.'; end if;
  if alvo.usuario like 'cel-%' then raise exception 'Conta de celular: exclua o aparelho em Admin › Celulares.'; end if;
  if 'admin' = any(alvo.perfis) and alvo.ativo and not exists (
       select 1 from gaiola_usuarios u where u.id <> alvo.id and u.ativo and 'admin' = any(u.perfis)
         and u.usuario not like 'cel-%'
         and not exists (select 1 from gaiola_usuarios_excluidos x where x.usuario_id = u.id)) then
    raise exception 'Este é o único administrador ativo. Crie outro admin antes de excluir.';
  end if;

  -- Tenta apagar de vez: referências "leves" saem antes; se sobrar histórico, o banco recusa.
  begin
    update gaiola_dispositivos set ultimo_usuario = null where ultimo_usuario = alvo.id;
    update gaiola_usuario_cargo set alterado_por = null where alterado_por = alvo.id;
    delete from gaiola_push_inscricoes where usuario_id = alvo.id;
    delete from gaiola_usuarios_excluidos where usuario_id = alvo.id;
    delete from auth.users where id = alvo.id;           -- cascata: gaiola_usuarios e cargo
    if exists (select 1 from gaiola_usuarios where id = alvo.id) then
      delete from gaiola_usuarios where id = alvo.id;    -- (caso a cascata não exista)
    end if;
    return json_build_object('apagado', true, 'nome', alvo.nome);
  exception when foreign_key_violation then
    null;   -- tem histórico: segue para bloquear e esconder (o bloco acima é desfeito)
  end;

  update gaiola_usuarios set ativo = false where id = alvo.id;
  update auth.users set banned_until = 'infinity' where id = alvo.id;   -- login recusado na hora
  insert into gaiola_usuarios_excluidos(usuario_id, excluido_por, motivo)
  values (alvo.id, eu.id, nullif(btrim(p_motivo), ''))
  on conflict (usuario_id) do update set excluido_em = now(), excluido_por = excluded.excluido_por, motivo = excluded.motivo;
  return json_build_object('apagado', false, 'nome', alvo.nome);
end $$;
revoke all on function public.gaiola_excluir_usuario(uuid, text) from public, anon;
grant execute on function public.gaiola_excluir_usuario(uuid, text) to authenticated;
