-- =====================================================================
-- ZERAR OS TESTES — rodar só com o OK do Eduardo (rodado em 05/12/2026).
-- Roda no SQL Editor do Supabase (projeto gaiolas-nfc). Tudo num bloco só:
-- se qualquer passo falhar, NADA é apagado.
--
-- Apaga todo o MOVIMENTO: lotes, eventos, erros, justificativas, estoque de
-- sobras, folhas, programação, alarmes, alertas e códigos de ativação.
-- Aparelhos: mantém os ATIVOS (pareamento, alarmes e app continuam);
-- apaga os bloqueados/excluídos e as contas internas deles (cel-…).
-- Mantém: usuários, cargos, motivos, parâmetros, cadastro das gaiolas,
-- clientes, peças e embalagens. As gaiolas voltam a ficar DISPONÍVEIS, com 0 usos.
-- =====================================================================
do $$
declare v_disp uuid[]; v_contas uuid[];
begin
  select coalesce(array_agg(id), '{}') into v_disp from public.gaiola_dispositivos where not ativo;
  select coalesce(array_agg(u.id), '{}') into v_contas
    from public.gaiola_usuarios u where u.usuario in (select public._gaiola_usuario_celular(d) from unnest(v_disp) d);

  update public.gaiolas set ciclo_atual = null, total_ciclos = 0;

  delete from public.gaiola_alarmes;
  delete from public.gaiola_alertas;
  delete from public.gaiola_erros;
  delete from public.gaiola_justificativas;
  delete from public.gaiola_estoque_mov;
  delete from public.gaiola_folha_alteracoes;
  delete from public.gaiola_folhas;
  delete from public.gaiola_programacao;
  delete from public.gaiola_eventos;
  delete from public.gaiola_ciclos;
  delete from public.gaiola_ativacoes;

  -- aparelhos bloqueados/excluídos e as contas internas deles
  delete from public.gaiola_push_inscricoes where dispositivo_id = any(v_disp) or usuario_id = any(v_contas);
  update public.gaiola_dispositivos set ultimo_usuario = null where ultimo_usuario = any(v_contas);
  delete from public.gaiola_dispositivos_excluidos where dispositivo_id = any(v_disp);
  delete from public.gaiola_dispositivos where id = any(v_disp);
  delete from auth.users where id = any(v_contas);   -- leva junto a linha de gaiola_usuarios

  execute 'alter sequence public.gaiola_externa_seq restart with 1';   -- lotes externos voltam a EXT-000001
end $$;

-- Opcional — só se os cadastros também forem de teste (rodar à parte):
-- delete from public.gaiola_embalagens; delete from public.gaiola_pecas; delete from public.gaiola_clientes;
-- Usuários de teste: não apague por aqui; use Admin › Usuários › Excluir.
