-- Só o ADMIN fecha a folha do dia (pedido de 04/12/2026). Antes: PCP (e admin).
-- Mesma função de sql/gaiolas_nfc.sql; muda só a linha do perfil exigido.
CREATE OR REPLACE FUNCTION public.gaiola_fechar_folha(p_data date, p_obs text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_catalog'
AS $function$
declare u gaiola_usuarios; v_snap jsonb; v_g int; v_p int;
begin
  u := _gaiola_exige_perfil(array['admin']);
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
end $function$;
