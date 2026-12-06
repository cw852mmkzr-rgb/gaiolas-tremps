-- =====================================================================
-- EXCLUIR GAIOLA (TAG) — só o Admin (pedido de 05/12/2026)
-- - Com lote em andamento: não deixa (cancele ou encerre o lote antes).
-- - Nunca usada (sem lotes): apaga de vez.
-- - Com lotes antigos: sai da lista e não pode mais ser usada; os lotes
--   continuam no histórico. O código (ART-…) não é reaproveitado.
-- Fica registrado em gaiola_eventos (acao 'situacao_gaiola', dados.excluida).
-- =====================================================================
create table if not exists public.gaiola_gaiolas_excluidas (
  codigo text primary key references public.gaiolas(codigo),
  excluido_em timestamptz not null default now(),
  excluido_por uuid references public.gaiola_usuarios(id),
  motivo text
);
alter table public.gaiola_gaiolas_excluidas enable row level security;
drop policy if exists "leitura usuarios ativos" on public.gaiola_gaiolas_excluidas;
create policy "leitura usuarios ativos" on public.gaiola_gaiolas_excluidas for select to authenticated
  using (public._gaiola_usuario_ativo());

create or replace function public.gaiola_excluir_gaiola(p_codigo text, p_motivo text default null)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; g gaiolas; v_lote text; v_motivo text := nullif(btrim(p_motivo), '');
begin
  u := _gaiola_exige_perfil(array['admin']);
  select * into g from gaiolas where codigo = upper(btrim(coalesce(p_codigo, ''))) for update;
  if not found then raise exception 'Gaiola % não existe.', p_codigo; end if;
  if g.ciclo_atual is not null then
    select codigo into v_lote from gaiola_ciclos where id = g.ciclo_atual;
    raise exception 'A gaiola % está com o lote % em andamento. Cancele ou encerre o lote antes de excluir.', g.codigo, coalesce(v_lote, '?');
  end if;

  insert into gaiola_eventos(ciclo_id, gaiola, setor, usuario_id, acao, responsavel, dados, motivo)
  values (null, g.codigo, 'admin', u.id, 'situacao_gaiola', u.nome,
          jsonb_build_object('excluida', true, 'tinha_tag', g.tag_uid is not null), v_motivo);

  if not exists (select 1 from gaiola_ciclos where gaiola = g.codigo) then
    delete from gaiola_gaiolas_excluidas where codigo = g.codigo;
    delete from gaiolas where codigo = g.codigo;
    return json_build_object('apagada', true, 'codigo', g.codigo);
  end if;

  update gaiolas set ativo = false, situacao_motivo = coalesce(v_motivo, 'Excluída pelo admin') where codigo = g.codigo;
  insert into gaiola_gaiolas_excluidas(codigo, excluido_por, motivo) values (g.codigo, u.id, v_motivo)
  on conflict (codigo) do update set excluido_em = now(), excluido_por = excluded.excluido_por, motivo = excluded.motivo;
  return json_build_object('apagada', false, 'codigo', g.codigo);
end $$;
revoke all on function public.gaiola_excluir_gaiola(text, text) from public, anon;
grant execute on function public.gaiola_excluir_gaiola(text, text) to authenticated;
