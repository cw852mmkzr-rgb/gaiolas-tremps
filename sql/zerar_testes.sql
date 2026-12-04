-- =====================================================================
-- ZERAR OS TESTES — rodar UMA vez, antes do piloto de verdade.
-- Roda no SQL Editor do Supabase (projeto gaiolas-nfc), só com o OK do Eduardo.
--
-- Apaga todo o MOVIMENTO feito nos testes:
--   lotes, eventos, erros, justificativas, estoque de sobras, folhas,
--   programação, alarmes, alertas e os celulares pareados (pessoais).
-- Mantém: usuários, motivos, parâmetros, cadastro das gaiolas,
--   clientes, peças e embalagens.
-- As gaiolas voltam a ficar DISPONÍVEIS, com 0 usos.
--
-- Depois de rodar, saia do app nos celulares pessoais (o pareamento deixa de valer).
-- Conferido em 04/12/2026 (bloco com rollback): a ordem abaixo respeita as chaves estrangeiras.
-- =====================================================================
begin;

update public.gaiolas set ciclo_atual = null, total_ciclos = 0;

delete from public.gaiola_alarmes;
delete from public.gaiola_push_inscricoes;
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
delete from public.gaiola_dispositivos;
-- contas internas dos celulares (cel-…); apagar em auth.users leva junto a linha de gaiola_usuarios
delete from auth.users where id in (select id from public.gaiola_usuarios where usuario like 'cel-%');

alter sequence public.gaiola_externa_seq restart with 1;   -- lotes externos voltam a EXT-000001

-- Opcional — descomente só se os cadastros também forem de teste:
-- delete from public.gaiola_embalagens;
-- delete from public.gaiola_pecas;
-- delete from public.gaiola_clientes;
-- delete from public.gaiolas;            -- apaga as gaiolas cadastradas (ART-…)

commit;

-- Usuários de teste: não apague. Bloqueie em Admin › Usuários › Editar.
