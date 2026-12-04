-- =====================================================================
-- CELULAR PAREADO SEM LOGIN (pedido de 04/12/2026)
-- O celular pareado do setor não pede usuário/PIN: ao ler o QR ou a tag,
-- já abre a etapa. Para isso cada celular pareado ganha uma "conta interna"
-- (usuário cel-xxxxxxxxxxxx, perfil = setor do celular, nome = apelido).
-- A Edge Function `gaiola-celular` troca o token do pareamento por uma
-- sessão dessa conta. Tudo o mais (RLS, _gaiola_ator, Realtime) segue igual.
-- Quem fica registrado nas etapas: o nome do celular (ex.: "Esmaltação 01").
-- Só ADICIONA funções e um gatilho; não altera tabelas.
-- =====================================================================

-- Usuário interno de um celular: cel- + 12 primeiros hex do id do aparelho.
create or replace function public._gaiola_usuario_celular(p_disp uuid)
returns text language sql immutable
as $$ select 'cel-' || left(replace(p_disp::text, '-', ''), 12) $$;

-- Chamada só pela Edge Function (service_role): acha o celular pelo token.
create or replace function public._gaiola_conta_celular(p_token text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare d gaiola_dispositivos; v_usuario text; v_uid uuid;
begin
  select * into d from gaiola_dispositivos where token_hash = _gaiola_hash(p_token);
  if not found then return null; end if;
  v_usuario := _gaiola_usuario_celular(d.id);
  select id into v_uid from gaiola_usuarios where usuario = v_usuario;
  return json_build_object('id', d.id, 'setor', d.setor, 'apelido', d.apelido, 'ativo', d.ativo,
                           'usuario', v_usuario, 'usuario_id', v_uid);
end $$;

-- Chamada só pela Edge Function: cria/atualiza a conta interna do celular.
create or replace function public._gaiola_conta_celular_vincular(p_disp uuid, p_auth uuid)
returns void language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare d gaiola_dispositivos;
begin
  select * into d from gaiola_dispositivos where id = p_disp;
  if not found then raise exception 'Celular não encontrado.'; end if;
  insert into gaiola_usuarios(id, usuario, nome, perfis, ativo)
  values (p_auth, _gaiola_usuario_celular(d.id), d.apelido, array[d.setor], d.ativo)
  on conflict (id) do update set nome = excluded.nome, perfis = excluded.perfis, ativo = excluded.ativo;
end $$;

revoke all on function public._gaiola_conta_celular(text) from public, anon, authenticated;
revoke all on function public._gaiola_conta_celular_vincular(uuid, uuid) from public, anon, authenticated;
grant execute on function public._gaiola_conta_celular(text) to service_role;
grant execute on function public._gaiola_conta_celular_vincular(uuid, uuid) to service_role;

-- Bloquear/desbloquear ou renomear o celular vale também para a conta interna
-- (bloqueado = para de ler e de registrar na hora).
create or replace function public._gaiola_trg_celular_conta()
returns trigger language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  update gaiola_usuarios set ativo = new.ativo, nome = new.apelido
   where usuario = _gaiola_usuario_celular(new.id);
  return new;
end $$;

drop trigger if exists gaiola_dispositivos_conta on public.gaiola_dispositivos;
create trigger gaiola_dispositivos_conta after update of ativo, apelido on public.gaiola_dispositivos
for each row execute function public._gaiola_trg_celular_conta();
