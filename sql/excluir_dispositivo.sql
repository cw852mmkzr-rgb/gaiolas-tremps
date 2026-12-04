-- =====================================================================
-- EXCLUIR CELULAR/COMPUTADOR PAREADO — só o Admin (pedido de 04/12/2026)
-- Sem histórico (nunca registrou nada): apaga de vez (aparelho, inscrições de
--   alarme e a conta interna cel-…).
-- Com histórico: bloqueia na hora, desliga os alarmes e esconde da lista;
--   o nome continua aparecendo no histórico das gaiolas (nada é apagado).
-- =====================================================================
create table if not exists public.gaiola_dispositivos_excluidos (
  dispositivo_id uuid primary key references public.gaiola_dispositivos(id),
  excluido_em timestamptz not null default now(),
  excluido_por uuid references public.gaiola_usuarios(id),
  motivo text
);
alter table public.gaiola_dispositivos_excluidos enable row level security;
drop policy if exists "leitura usuarios ativos" on public.gaiola_dispositivos_excluidos;
create policy "leitura usuarios ativos" on public.gaiola_dispositivos_excluidos for select to authenticated
  using (public._gaiola_usuario_ativo());

create or replace function public.gaiola_excluir_dispositivo(p_id uuid, p_motivo text default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; d gaiola_dispositivos; v_conta uuid; v_hist boolean;
begin
  u := _gaiola_exige_perfil(array['admin']);
  select * into d from gaiola_dispositivos where id = p_id for update;
  if not found then raise exception 'Aparelho não encontrado.'; end if;
  select id into v_conta from gaiola_usuarios where usuario = _gaiola_usuario_celular(d.id);

  v_hist := exists (select 1 from gaiola_eventos where dispositivo_id = d.id)
         or exists (select 1 from gaiola_justificativas where dispositivo_id = d.id)
         or exists (select 1 from gaiola_alarmes where visto_dispositivo = d.id);

  -- alarmes deste aparelho param na hora, nos dois casos
  delete from gaiola_push_inscricoes where dispositivo_id = d.id;

  if not v_hist then
    update gaiola_ativacoes set dispositivo_id = null where dispositivo_id = d.id;
    delete from gaiola_dispositivos_excluidos where dispositivo_id = d.id;
    delete from gaiola_dispositivos where id = d.id;
    if v_conta is not null then
      begin
        delete from auth.users where id = v_conta;   -- leva junto a linha de gaiola_usuarios
      exception when others then
        update gaiola_usuarios set ativo = false where id = v_conta;   -- se algo ainda aponta para a conta
      end;
    end if;
    return json_build_object('apagado', true, 'apelido', d.apelido);
  end if;

  update gaiola_dispositivos set ativo = false, bloqueado_em = coalesce(bloqueado_em, now()),
         bloqueado_motivo = coalesce(nullif(btrim(p_motivo), ''), 'Excluído pelo admin')
   where id = d.id;   -- o gatilho bloqueia a conta interna
  insert into gaiola_dispositivos_excluidos(dispositivo_id, excluido_por, motivo)
  values (d.id, u.id, nullif(btrim(p_motivo), ''))
  on conflict (dispositivo_id) do update set excluido_em = now(), excluido_por = excluded.excluido_por, motivo = excluded.motivo;
  return json_build_object('apagado', false, 'apelido', d.apelido);
end $$;
revoke all on function public.gaiola_excluir_dispositivo(uuid, text) from public, anon;
grant execute on function public.gaiola_excluir_dispositivo(uuid, text) to authenticated;
