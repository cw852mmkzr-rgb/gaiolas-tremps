-- =====================================================================
-- APP ANDROID "ALARME GAIOLAS" (pedido de 04/12/2026)
-- O APK só toca alarme (igual despertador). Ele pareia com o código do
-- Admin › Celulares (gaiola_ativar_dispositivo) e depois usa só o token
-- do pareamento — sem login, sem Firebase. A cada ~20 s pergunta se há
-- alarme para o setor dele e, ao tocar em "Vi", registra quem viu.
-- Mesmas regras do site: pendente = não visto e não encerrado.
-- =====================================================================

-- Aparelho pelo token (bloqueado/excluído não passa)
create or replace function public._gaiola_disp_app(p_token text)
returns public.gaiola_dispositivos language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare d gaiola_dispositivos;
begin
  select * into d from gaiola_dispositivos where token_hash = _gaiola_hash(p_token);
  if not found then raise exception 'Este aparelho não está pareado. Peça o código ao administrador.'; end if;
  if not d.ativo then raise exception 'Este aparelho está BLOQUEADO. Procure o administrador.'; end if;
  update gaiola_dispositivos set ultimo_uso = now() where id = d.id;
  return d;
end $$;
revoke all on function public._gaiola_disp_app(text) from public, anon, authenticated;

-- Alarmes pendentes do setor do aparelho
create or replace function public.gaiola_app_alarmes(p_token text)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare d gaiola_dispositivos; v json;
begin
  d := _gaiola_disp_app(p_token);
  select coalesce(json_agg(json_build_object(
           'id', al.id, 'tipo', al.tipo, 'titulo', al.titulo, 'mensagem', al.mensagem,
           'criado_em', al.criado_em, 'criado_por', al.criado_por, 'toques', al.toques,
           'gaiola', c.gaiola, 'lote', c.codigo) order by al.criado_em), '[]'::json)
    into v
    from gaiola_alarmes al join gaiola_ciclos c on c.id = al.ciclo_id
   where al.setor_destino = d.setor and al.visto_em is null and al.encerrado_em is null;
  return json_build_object('setor', d.setor, 'apelido', d.apelido, 'alarmes', v);
end $$;

-- "Vi" pelo app: para o alarme no setor inteiro e registra o aparelho
create or replace function public.gaiola_app_alarme_visto(p_token text, p_id bigint)
returns json language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare d gaiola_dispositivos; al gaiola_alarmes; v_conta uuid;
begin
  d := _gaiola_disp_app(p_token);
  select * into al from gaiola_alarmes where id = p_id for update;
  if not found then raise exception 'Alarme não encontrado.'; end if;
  if al.setor_destino <> d.setor then raise exception 'Este alarme é de outro setor.'; end if;
  select id into v_conta from gaiola_usuarios where usuario = _gaiola_usuario_celular(d.id);
  if al.visto_em is null then
    update gaiola_alarmes set visto_em = now(), visto_por = d.apelido, visto_usuario = v_conta, visto_dispositivo = d.id
     where id = al.id returning * into al;
  end if;
  return json_build_object('id', al.id, 'visto_em', al.visto_em, 'visto_por', al.visto_por);
end $$;

revoke all on function public.gaiola_app_alarmes(text) from public;
revoke all on function public.gaiola_app_alarme_visto(text, bigint) from public;
grant execute on function public.gaiola_app_alarmes(text) to anon, authenticated;
grant execute on function public.gaiola_app_alarme_visto(text, bigint) to anon, authenticated;
