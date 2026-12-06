-- =====================================================================
-- MENSAGEM DO ALARME MAIS CURTA (pedido de 05/12/2026)
-- Antes: "Lote ART-0003/4 (401-1 · ATLAS). Errado: quantidade, peça. Motivo: … (Pedro)."
-- Agora (2 linhas):  "401-1 · ATLAS"  /  "Erro: <motivo da recusa | falta>"
-- Lote e quem registrou continuam no histórico; a gaiola já vai no título.
-- Vale para o app de alarme, a notificação e a tela vermelha do site.
-- =====================================================================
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
            c.codigo_peca || ' · ' || c.cliente || E'\n' ||
            'Erro: ' || coalesce(nullif(btrim(new.motivo), ''), v_campos, 'dados errados'))
    on conflict (evento_id) do nothing
    returning id into v_id;

  elsif new.acao in ('expedir', 'corrigir_quantidade') then
    v_falta := coalesce((new.dados ->> 'falta')::int, 0);
    if v_falta > 0 and c.status = 'pendente_justificativa' then
      insert into gaiola_alarmes (tipo, evento_id, ciclo_id, setor_destino, origem_setor, criado_por, titulo, mensagem)
      values ('falta', new.id, c.id, 'esmaltacao', new.setor, new.responsavel,
              'Falta para justificar — ' || c.codigo,
              c.codigo_peca || ' · ' || c.cliente || E'\n' ||
              case when new.acao = 'expedir'
                then 'Erro: faltaram ' || _gaiola_fmt(v_falta) || ' de ' || _gaiola_fmt(c.quantidade) || ' peças'
                else 'Erro: faltam ' || _gaiola_fmt(v_falta) || ' peças (quantidade corrigida)' end)
      on conflict (evento_id) do nothing
      returning id into v_id;
    end if;
  end if;

  if v_id is not null then perform _gaiola_alarme_disparar(v_id); end if;
  return new;
end $$;
