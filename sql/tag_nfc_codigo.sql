-- =====================================================================
-- CÓDIGO DA GAIOLA: ART-0001 -> TAG-NFC-1 (pedido de 07/12/2026: "em vez de
-- ART-000 muda pra Tag Nfc 1 em diante"). Na tela aparece "Tag NFC 1".
-- Aplicado no Supabase gaiolas-nfc. Não altera sql/gaiolas_nfc.sql.
--
-- * Renomeia as gaiolas que existem (ART-0100 -> TAG-NFC-100) e os lotes
--   delas (ART-0100/1 -> TAG-NFC-100/1), inclusive as excluídas e o histórico
--   de eventos. Textos antigos (alarmes, folhas fechadas) ficam como estavam.
-- * As tags NFC e os QR já gravados têm "?g=ART-0100" dentro: o site traduz
--   para TAG-NFC-100 na leitura (G.codigoGaiola), então continuam valendo.
--   No banco, _gaiola_cod_gaiola faz a mesma tradução.
-- =====================================================================

-- "12", "ART-0012", "art 12", "TAG-NFC-12", "Tag NFC 12", "NFC12" -> TAG-NFC-12
create or replace function public._gaiola_cod_gaiola(p text)
returns text language plpgsql immutable
set search_path = public, pg_catalog
as $$
declare v text := upper(btrim(coalesce(p, ''))); n bigint;
begin
  v := regexp_replace(v, '[[:space:]_]+', '-', 'g');
  if v ~ '^[0-9]+$' or v ~ '^ART-?[0-9]+$' or v ~ '^(TAG-?)?NFC-?[0-9]+$' then
    n := regexp_replace(v, '[^0-9]', '', 'g')::bigint;
  end if;
  if n is null or n < 1 or n > 999999 then
    raise exception 'Código de gaiola inválido. Use TAG-NFC-1, TAG-NFC-2… (ou só o número).';
  end if;
  return 'TAG-NFC-' || n;
end $$;

-- Próxima gaiola em sequência e código digitado já normalizado
create or replace function public.gaiola_cadastrar(p_codigo text default null, p_descricao text default null)
returns text language plpgsql security definer
set search_path = public, extensions, pg_catalog
as $$
declare u gaiola_usuarios; v_cod text;
begin
  u := _gaiola_exige_perfil(array['admin']);
  if p_codigo is null or btrim(p_codigo) = '' then
    select 'TAG-NFC-' || (coalesce(max(regexp_replace(codigo, '[^0-9]', '', 'g')::bigint), 0) + 1) into v_cod from gaiolas;
  else
    v_cod := _gaiola_cod_gaiola(p_codigo);
  end if;
  insert into gaiolas(codigo, descricao) values (v_cod, nullif(btrim(p_descricao), ''));
  insert into gaiola_eventos(gaiola, setor, usuario_id, acao, responsavel) values (v_cod, 'admin', u.id, 'cadastro_gaiola', u.nome);
  return v_cod;
end $$;

-- ---------------------------------------------------------------------
-- Renomear o que já existe (uma vez; rodar de novo não muda nada)
-- ---------------------------------------------------------------------
alter table public.gaiola_ciclos drop constraint if exists gaiola_ciclos_gaiola_fkey;
alter table public.gaiola_gaiolas_excluidas drop constraint if exists gaiola_gaiolas_excluidas_codigo_fkey;
alter table public.gaiolas drop constraint if exists gaiolas_codigo_check;

create temp table _troca_cod on commit drop as
  select codigo as velho, public._gaiola_cod_gaiola(codigo) as novo from public.gaiolas where codigo like 'ART-%';

update public.gaiolas g set codigo = t.novo from _troca_cod t where g.codigo = t.velho;
update public.gaiola_ciclos c set gaiola = t.novo, codigo = t.novo || substr(c.codigo, length(t.velho) + 1)
  from _troca_cod t where c.gaiola = t.velho;
update public.gaiola_gaiolas_excluidas e set codigo = t.novo from _troca_cod t where e.codigo = t.velho;
-- eventos: inclusive de gaiolas que já foram apagadas de vez (não estão mais em gaiolas)
update public.gaiola_eventos set gaiola = public._gaiola_cod_gaiola(gaiola) where gaiola like 'ART-%';

alter table public.gaiolas add constraint gaiolas_codigo_check check (codigo ~ '^TAG-NFC-[1-9][0-9]{0,5}$');
-- ON UPDATE CASCADE: se um dia renomear de novo, os lotes acompanham
alter table public.gaiola_ciclos add constraint gaiola_ciclos_gaiola_fkey
  foreign key (gaiola) references public.gaiolas(codigo) on update cascade;
alter table public.gaiola_gaiolas_excluidas add constraint gaiola_gaiolas_excluidas_codigo_fkey
  foreign key (codigo) references public.gaiolas(codigo) on update cascade;
