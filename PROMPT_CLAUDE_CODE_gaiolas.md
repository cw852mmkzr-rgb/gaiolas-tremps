# Prompt unificado — App de Rastreio de Gaiolas NFC (Tremps)

Cole tudo abaixo no Claude Code, num repositório NOVO (ex.: `gaiolas-tremps`). Coloque `gaiolas_nfc.sql` em `sql/` e a pasta `supabase/functions/gaiola-usuarios/` no repositório.

---

## 1. Contexto

- A **Tremps Artefatos de Arame** fabrica trempes de fogão. As peças são produzidas e colocadas em **gaiolas** (também chamadas de "ARTOC"). Depois seguem para jateamento e/ou esmaltação e, por fim, para a expedição (embalagem).
- Hoje cada gaiola tem uma **etiqueta de papel preenchida à mão**, e o PCP trabalha com uma **folha de papel** somada à mão no fim do dia. Isso gera erro, perda de informação e desconfiança nos números.
- O maior problema são as **peças que somem na esmaltação**, que fica sob outra administração.
- Este app é **separado** do app de produção (o sistema das células robóticas) e tem um **Supabase próprio** (`gaiolas-nfc`). Ele é a **base para expandir depois para outros setores**, por isso **a confiabilidade dos dados é a prioridade número 1**: todo número vem de registro rastreável (quem, quando, qual celular), e nada é apagado, só corrigido com novo registro e histórico.

Se algo neste prompt estiver ambíguo, **pergunte antes de programar**.

## 2. Stack

- **HTML + CSS + JS puro**, sem framework e sem build. Um `.html` por página, com `shared.js` e `shared.css` para o que é comum (cliente Supabase, sessão, datas, cores dos setores, cabeçalho). Deve ser **instalável como PWA** (`manifest.json` + service worker que só faz cache dos arquivos estáticos e **nunca** das chamadas ao Supabase).
- Via CDN: **supabase-js v2** (`https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2`), **Chart.js**, **SheetJS**, e libs de **QR code** (gerar e ler).
- Hospedagem: **Netlify**, com deploy automático no push da `main`.
- Supabase (projeto `gaiolas-nfc`):
  - `SUPABASE_URL = "https://pbxdedltrnnsfihissuq.supabase.co"`
  - `SUPABASE_KEY = "sb_publishable_GsGJt86tb_ieElxwsI53RA_dcoFLaZV"` (chave pública)
- Constante `SITE_URL` em `shared.js` (domínio fixo do Netlify). Ela monta o link da tag (`${SITE_URL}/?g=ART-0001`) e o link de ativação dos celulares (`${SITE_URL}/?ativar=CODIGO`).
- Português do Brasil, fuso `America/Sao_Paulo`.

## 3. Acesso: usuário + PIN **e** celular pareado

**Login (Supabase Auth):** o usuário digita **usuário** e **PIN de 6 números**, e o site faz `signInWithPassword({ email: usuario + '@gaiolas.local', password: pin })`. A sessão fica no aparelho. Mostre o nome logado no topo, com um botão **"Trocar usuário"** (logout), e faça logout automático depois de X horas sem uso (para a troca de turno).

**Perfis** (`gaiola_usuarios.perfis`, pode ter mais de um): `producao`, `esmaltacao`, `expedicao`, `pcp`, `gerencia`, `admin`.

**Celular pareado:** no admin, gera-se um **QR de ativação** (setor + nome do celular, uso único, vale 30 min). O celular lê o QR uma vez, abrindo `/?ativar=CODIGO`, chama `gaiola_ativar_dispositivo` e guarda o **token** no `localStorage` (`gaiola_token`).

**Regra:** uma ação de etapa só é aceita se **o celular estiver pareado no setor** E **o usuário logado tiver o perfil desse setor** (admin passa sempre). O banco confere isso em toda RPC, não só a tela. Exemplo: o celular da Esmaltação só mostra a etapa 2, mesmo que outra pessoa faça login nele. O **nome de quem fez** vem do login, então não se digita mais "responsável".

- **Gerência/diretoria e PCP:** login pessoal, **sem** pareamento (podem usar PC ou celular).
- **Leitura dos dados:** só com usuário ativo logado (RLS). **Sem login**, qualquer celular que ler a tag vê apenas a **visualização** daquela gaiola (`gaiola_ver`).
- O admin **bloqueia um celular na hora** (perda/roubo), vê o último acesso e quem usou cada celular, e **bloqueia usuários**.
- Toda ação grava **usuário + celular**.

**Usuários** são criados e alterados pela Edge Function `gaiola-usuarios` (já publicada):
```js
supabase.functions.invoke('gaiola-usuarios', { body: { acao: 'criar', usuario, nome, pin, perfis } })
supabase.functions.invoke('gaiola-usuarios', { body: { acao: 'alterar', id, nome, perfis, ativo, pin } })  // todos opcionais menos id
```

## 4. Tags NFC (ciclo de vida)

- **NTAG215**, cartão redondo de PVC de 25 mm, numa plaquinha anti-metal do lado de fora da gaiola. Na tag vai **só o link com o código** (`/?g=ART-0001`), e o **UID** fica vinculado no banco. A tag **nunca é regravada**.
- **Status da tag:** **DISPONÍVEL** (gaiola sem lote), **EM USO** (com lote aberto), **PERDIDA** ou **DANIFICADA**. Também guarda **quantas vezes já foi usada** (`total_ciclos`).
- A tag **fica disponível assim que a Expedição registra** a gaiola (a gaiola física já foi esvaziada). O lote continua no sistema até encerrar, e o histórico fica guardado para sempre.
- Na Produção, ler uma tag **em uso** **bloqueia** e mostra onde a gaiola está (o banco já recusa e devolve a mensagem).
- Leitura: **Web NFC** (`NDEFReader`, Chrome Android). Alternativas: digitar o código ou ler o QR da etiqueta de reserva.

## 5. Fluxo (status do lote)

Cada apontamento cria um **lote** (`gaiola_ciclos`, código `ART-0001/3`). Os externos recebem `EXT-000001`.

```
PRODUÇÃO abre ──┬─ ESMALTAR → disponivel_esmaltacao
                └─ JATEAR   → aguardando_jateamento ──(Produção libera)──→ disponivel_esmaltacao
disponivel_esmaltacao ──(Esmaltação RECUSA)──→ correcao_producao ──(Produção corrige)──→ disponivel_esmaltacao
disponivel_esmaltacao ──(Esmaltação INICIA)──→ em_esmaltacao
ETIQUETA AZUL (Esmaltação, sem tag) ─────────→ em_esmaltacao
em_esmaltacao ──(Expedição RECEBE, opcional)──→ aguardando_embalagem
em_esmaltacao / aguardando_embalagem ──(Expedição REGISTRA)──┬─ sem diferença → encerrada
                                                            ├─ FALTA  → pendente_justificativa ──(Esmaltação justifica 100%)──→ encerrada
                                                            └─ A MAIS → correcao_quantidade ──(quem apontou corrige)──┬→ encerrada
                                                                                                                      └→ pendente_justificativa
(admin pode cancelar antes da Expedição → cancelada)
```

**Setor da vez:** `aguardando_jateamento` e `correcao_producao` → Produção. `disponivel_esmaltacao` e `pendente_justificativa` → Esmaltação. `em_esmaltacao` e `aguardando_embalagem` → Expedição. `correcao_quantidade` → **Produção** (interna) ou **Esmaltação** (externa).

### Etapa 1 — Produção
Formulário com **Cliente** e **Cód./Peça** (listas dos cadastros com busca, aceitando digitação livre), **Quantidade** (prevista), **Quem fez a gaiola**, **Pré-inspeção aprovado por** e **Destino ESMALTAR / JATEAR** (dois botões grandes). O "apontado por" e a data/hora são automáticos.
- **JATEAR:** bloqueada para a Esmaltação até a Produção ler a tag de novo e tocar em **"Liberar para esmaltar"**.
- **Correção (recusa):** a gaiola volta com alerta (vibração e som), os campos recusados em vermelho e o motivo. Se a **folha do dia já estiver fechada**, pede **justificativa**.
- **Correção de quantidade (chegou a mais):** veja a Etapa 3.

### Etapa 2 — Esmaltação
- **Fila sugerida do PCP no topo** (programação do dia: peça, cliente, programado × realizado).
- **Disponíveis para esmaltar** (as que aguardam jateamento NÃO aparecem). O operador lê a tag e vê os dados bloqueados. Então: **"Iniciar esmaltação"** (aparece no telão da Expedição) ou **"Recusar"** (marca os campos errados e o motivo). Se a tag estiver bloqueada, mostra o motivo.
- **"Registrar etiqueta azul"** (peças de fora, sem tag): **foto** (`<input type="file" accept="image/*" capture="environment">`), reduzida para ~1600 px em JPEG e enviada ao **Storage** (bucket **privado** `etiquetas`, caminho `AAAA/MM/DD/uuid.jpg`). Depois chama a Edge Function `ler-etiqueta` (fase 7), que devolve `{cliente, codigo_peca, quantidade}`. O operador confere e confirma, e o sistema cria o lote `EXT-…` já em esmaltação. Para mostrar a foto, use `createSignedUrl`.
- **Faltas pendentes** (vermelho, no topo): adiciona linhas de **motivo + quantidade** com o contador "justificado X de Y". Pode enviar em partes, e o lote encerra quando chega a 100%.
- **Correção de quantidade de externas** (chegou a mais que a etiqueta azul dizia).

### Etapa 3 — Expedição
Lista dos lotes em esmaltação e aguardando embalagem. Quando a gaiola desce pelo carretel: **"Recebi"** (opcional, muda para *aguardando embalagem*). Depois, ao registrar:
1. Confere **Cliente** e **Cód./Peça** (Sim/Não; "Não" corrige ali mesmo, e o banco registra como erro de etiqueta).
2. Escolhe a **embalagem** (as do mesmo cliente + peça vêm primeiro) e informa o **nº de embalagens fechadas**. O app mostra **total = nº × capacidade**.
3. Se houver **estoque de sobras** desse item, mostra o aviso *"Há X peças em estoque da expedição para este item"* e o campo **Sobra usada**.
4. **Sobra que não coube** (vai para o estoque).
5. Resumo antes de enviar: **Embalado da gaiola = total − sobra usada**, **Chegou = embalado da gaiola + sobra**, e então:
   - **Chegou < Previsto** → **FALTA**, que vai para a **Esmaltação justificar**.
   - **Chegou > Previsto** → **A MAIS**, que **volta para quem apontou corrigir a quantidade**: a **Produção** se a gaiola é interna, a **Esmaltação** se é externa (etiqueta azul). Mostre *"Chegaram 50 peças a mais — volta para a PRODUÇÃO corrigir"*.
   - **Igual** → encerra.
6. **Correção de quantidade** (`gaiola_corrigir_quantidade`): quem apontou informa a quantidade real + **justificativa obrigatória**. Ela **não pode ser menor do que chegou**. Se ficar maior, a diferença vira falta para a Esmaltação justificar. O erro fica registrado com quem errou e quem corrigiu.

**Regras:** a Expedição **nunca justifica falta** e a Esmaltação **nunca justifica sobra**.

## 6. Folha digital do PCP

- **A folha do dia é gerada sozinha** a partir dos lotes do dia (`data_apontamento`, tags e etiquetas azuis; os cancelados ficam de fora). Para cada gaiola: horário, lote, cliente, peça, quantidade, quem fez, destino e apontado por. Também traz os **totais por peça e por cliente** e o **total geral de peça bruta do dia**.
- **Layout igual ao da folha de papel oficial**: cabeçalho, código do documento, revisão, campos e assinaturas. **A foto do modelo ainda vai chegar**, então deixe o layout em um bloco fácil de ajustar (constantes no topo: código do documento, revisão, títulos, rodapé com assinaturas).
- **Fechar a folha** (`gaiola_fechar_folha`, perfil `pcp`/`admin`): grava quem fechou, a hora e uma **foto oficial da folha** (`snapshot`). Depois de fechada, **qualquer alteração em lote daquele dia exige justificativa**: o banco recusa sem ela e registra tudo em `gaiola_folha_alteracoes`. A folha fechada mostra o **snapshot oficial** e, abaixo, as **alterações posteriores** (campo, de → para, justificativa, quem e quando).
- **Exportar PDF** (`@media print`) com o layout oficial.

**Programação de esmaltação (PCP):** a partir da folha fechada e do estoque de peça bruta (lotes no pátio), o PCP monta a **fila do dia seguinte** (peça, cliente, quantidade e ordem, com arrastar para reordenar). Salvar cria uma **nova versão**, e a anterior fica guardada. A Esmaltação vê a fila, e o PCP acompanha **programado × realizado** (`gaiola_programacao_status`).

## 7. Banco (JÁ EXISTE, não altere o schema)

`sql/gaiolas_nfc.sql` já foi aplicado. Leia o arquivo para os detalhes. Leitura com **usuário ativo logado** (RLS), escrita **só pelas RPCs**. Os erros vêm em português em `error.message`: mostre direto.

**Tabelas/views:**
- `gaiola_usuarios`, `gaiola_dispositivos_publico`
- `gaiolas` (tags: `situacao`, `ciclo_atual`, `total_ciclos`)
- `gaiola_ciclos` / view `gaiola_ciclos_resumo` (com `setor_da_vez`, tempos em minutos e `falta_pendente`)
- `gaiola_eventos`, `gaiola_erros`, `gaiola_justificativas`, `gaiola_estoque_mov` / view `gaiola_estoque_saldo`
- `gaiola_folhas`, `gaiola_folha_alteracoes`, `gaiola_programacao` / view `gaiola_programacao_status`
- cadastros: `gaiola_clientes`, `gaiola_pecas`, `gaiola_embalagens`, `gaiola_motivos`
- `gaiola_parametros` (limites dos alertas)

**RPCs — sem login:** `gaiola_ver(p_gaiola?, p_ciclo?)` e `gaiola_ativar_dispositivo(p_codigo)` → `{token, setor, apelido}`

**RPCs — usuário logado:**
- `gaiola_eu()` → `{id, usuario, nome, perfis}`
- `gaiola_meu_setor(p_token)` → `{dispositivo_id, setor, apelido, usuario_id, nome}`. Dá erro se o usuário não tiver acesso ao setor do celular.

**RPCs — celular pareado** (`p_token`):
- `gaiola_ler(p_token, p_gaiola?, p_ciclo?)` → `{gaiola, codigo, status, setor_da_vez, meu_setor, pode_agir, ciclo?}`. O `ciclo` traz `eventos`, `ultima_recusa`, `saldo_sobras_item`, `excesso`, `recebido` e `folha_fechada`.
- `gaiola_pendencias(p_token)` → `{setor, itens:[{id, codigo, gaiola, origem, status, cliente, codigo_peca, quantidade, falta_pendente, excesso, desde}], programacao?}`
- `gaiola_producao_abrir(p_token, p_gaiola, p_cliente, p_codigo_peca, p_quantidade, p_quem_fez, p_pre_inspecao_por, p_destino)`
- `gaiola_producao_liberar_jateamento(p_token, p_gaiola)`
- `gaiola_producao_corrigir(p_token, p_gaiola, p_cliente, p_codigo_peca, p_quantidade, p_quem_fez, p_pre_inspecao_por, p_justificativa?)`
- `gaiola_esmaltacao_iniciar(p_token, p_gaiola?, p_ciclo?)`
- `gaiola_esmaltacao_recusar(p_token, p_gaiola, p_campos text[], p_motivo)`
- `gaiola_esmaltacao_registrar_externa(p_token, p_cliente, p_codigo_peca, p_quantidade, p_foto_etiqueta, p_ia_leitura?)` → `{id, codigo}`
- `gaiola_esmaltacao_justificar(p_token, p_ciclo, p_itens=[{motivo_id, quantidade, obs?}])`
- `gaiola_expedicao_receber(p_token, p_ciclo)`
- `gaiola_expedicao_registrar(p_token, p_ciclo, p_cliente, p_codigo_peca, p_embalagem_id, p_embalagens_qtd, p_sobra_usada, p_sobra_gerada, p_obs?)` → `{status, total_embalado, embalado_da_gaiola, sobra_gerada, recebido, falta, excesso, corrige}`
- `gaiola_corrigir_quantidade(p_token, p_ciclo, p_quantidade, p_justificativa)`

**RPCs — PCP:** `gaiola_fechar_folha(p_data, p_obs?)`, `gaiola_pcp_salvar_programacao(p_data, p_itens=[{cliente, codigo_peca, quantidade, obs?}])` → versão

**RPCs — admin:**
- `gaiola_gerar_ativacao(p_setor, p_apelido)` → `{codigo, expira_em}`
- `gaiola_bloquear_dispositivo(p_id, p_bloquear, p_motivo?)`
- `gaiola_cadastrar(p_codigo?, p_descricao?)`, `gaiola_vincular_tag(p_gaiola, p_tag_uid)`, `gaiola_marcar_situacao(p_gaiola, 'ativa'|'perdida'|'danificada', p_motivo?)`
- `gaiola_salvar_cliente`, `gaiola_salvar_peca`, `gaiola_salvar_embalagem`, `gaiola_salvar_motivo`, `gaiola_salvar_parametro(p_chave, p_valor jsonb)`
- `gaiola_ajustar_estoque(p_cliente, p_codigo_peca, p_quantidade ±, p_motivo)`, `gaiola_cancelar_ciclo(p_ciclo, p_motivo)`

**Realtime** ligado em `gaiolas`, `gaiola_ciclos`, `gaiola_eventos`, `gaiola_erros`, `gaiola_justificativas`, `gaiola_estoque_mov`, `gaiola_folhas` e `gaiola_programacao` (só funciona logado).

## 8. Páginas

**`index.html` — celular (tag `/?g=…` e ativação `/?ativar=…`).** Mobile-first, botões grandes (luva), faixa com a cor do setor (Produção azul, Esmaltação âmbar, Expedição verde).
- `?ativar=` → pareia e mostra *"Celular pareado: Esmaltação 01"*.
- Sem login → tela de login (usuário + PIN, teclado numérico). Se vier `?g=`, mostra antes a **visualização** (sem login) com o botão "Entrar para agir".
- Celular não pareado ou usuário sem acesso ao setor → mensagem clara (vem do banco).
- `pode_agir=true` → a tela da etapa (seção 5). `pode_agir=false` → visualização + aviso *"Este celular é da PRODUÇÃO — a gaiola está na ESMALTAÇÃO"*.
- **Visualização:** progresso das etapas, status, há quanto tempo, dados e linha do tempo. **Nenhum botão de ação.**
- Sem `?g=` → pendências do setor (Realtime), com correções, faltas e "a mais" no topo em vermelho, mais o botão **"Ler gaiola"** (Web NFC / digitar / QR). Na Esmaltação, também a **fila do PCP** e o botão **"Registrar etiqueta azul"**.
- Tela de sucesso depois de cada ação. Sem internet: *"Sem conexão — nada foi registrado"*. Nunca mostre sucesso sem a resposta do banco.

**`gerencia.html` — painel geral (gerência/diretoria, celular e TV).** No estilo do painel dos robôs: **fundo preto, letra branca, números grandes, relógio em destaque**. Só leitura, Realtime.
- **Cards:** produzido hoje (peça bruta apontada), estoque de bruto no pátio (por peça/cliente), aguardando jateamento, a esmaltar, esmaltando agora, aguardando embalagem, embalado hoje, sobras no estoque, perdas do dia e pendências (faltas, correções, "a mais").
- **Funil:** Bruto → Jateamento → Esmaltação → Embalagem → Expedido. Tocar numa etapa abre a **lista de lotes** (cliente, peça, quantidade, há quanto tempo).

**`telao.html` — monitor da Expedição** (TV, sem interação, tema escuro). Alterna a cada `telao_troca_segundos`:
- **Página 1 – Ao vivo:** lotes em esmaltação e aguardando embalagem (peça, cliente, previsto, há quanto tempo, selo EXTERNA). Lote novo entra com destaque. Na lateral, **sobras** e **faltas/"a mais" pendentes em vermelho**.
- **Página 2 – Histórico do dia:** **Lote | Cliente | Peça | Previsto | Embalado | Sobra | Falta | A mais | Status**.
- O telão faz login com um usuário de perfil `gerencia` (sessão guardada).

**`folha.html` — folha do PCP** (seção 6): escolher a data, ver a folha, **fechar**, ver as alterações pós-fechamento e exportar PDF.

**`pcp.html` — programação da esmaltação** (seção 6) + estoque de bruto no pátio.

**`historico.html?g=…|?ciclo=…`** — linha do tempo completa de cada lote, original × final, foto da etiqueta azul e erros.

**`perdas.html`** — perda real por motivo/peça/cliente, erros de etiqueta (quem errou, quem deixou passar, quem achou e quem corrigiu), correções de "a mais" e pendências.

**`relatorios.html`**
- Período: hoje/semana/mês/ano/personalizado, com comparação ao período anterior.
- Produção por dia/semana/mês, por peça e por cliente, com **tendência**.
- **Ranking de peças** (mais e menos produzidas).
- **Perdas e retrabalho** (quantidade e %, por peça, cliente e motivo, com destaque para as peças que mais dão retrabalho).
- **Lead time** do apontamento até a embalagem, destacando as **peças que demoram demais**.
- **Sobras paradas** (dias).
- **Programado × realizado**.
- Buscador de peça.
- PDF e Excel.
- **Sempre separar Sobra de embalagem de Perda real.**

**`admin.html`** (perfil admin)
- **Usuários:** criar, editar, perfis, novo PIN e bloquear (via `gaiola-usuarios`).
- **Celulares:** gerar o **QR de ativação** (mostra o QR grande com contagem regressiva de 30 min), lista com último acesso e último usuário, e **bloquear na hora**.
- **Tags:** cadastrar gaiola, **gravar tag** (Web NFC `write` + `serialNumber` → `vincular_tag`), lista com status (disponível / em uso / perdida / danificada) e nº de usos, marcar perdida/danificada, e etiqueta de reserva com QR.
- **Cadastros:** clientes, peças, embalagens (capacidade) e motivos.
- **Alertas:** editar `gaiola_parametros` (limites X, destinatários e horários).
- **Estoque de sobras:** saldo e ajuste com motivo.
- **Lotes:** cancelar (antes da Expedição).

Menu comum em gerencia, folha, pcp, historico, perdas, relatorios e admin, **mostrando só o que o perfil do usuário pode ver**. `index` e `telao` não têm menu.

## 9. Visual
Profissional e limpo. Cores: **Produção azul, Jateamento cinza, Esmaltação âmbar, Expedição verde**, **vermelho** para falta/recusa/erro/"a mais". Status em português ("Aguardando jateamento", "No pátio", "Em correção", "Em esmaltação", "Aguardando embalagem", "Correção de quantidade", "Falta pendente", "Encerrada", "Cancelada"). Antes de cada commit, conferir: scroll subindo sozinho, tela piscando com o Realtime (atualize só o que mudou), modal bugado e layout quebrado no celular e na TV.

## 10. Fases (commit e push a cada uma; mostre o mapa perfil × celular × tela antes da fase 1)
1. **Acessos e tags:** `shared.*`, login, ativação por QR, `admin.html` (usuários, celulares, tags e cadastros). **Piloto com o kit de 20 tags.**
2. **Celular – etapas:** Produção (abrir, jatear/liberar, corrigir, corrigir quantidade), Esmaltação (iniciar, recusar, etiqueta azul sem IA, justificar, fila do PCP), Expedição (receber, registrar com sobras/falta/"a mais") e a visualização.
3. **Folha do PCP** (`folha.html`) + **programação** (`pcp.html`).
4. **Painel da gerência** (`gerencia.html`) + **telão** (`telao.html`).
5. `historico.html`, `perdas.html` e `relatorios.html`.
6. **Alertas e resumos automáticos** (WhatsApp pela integração do app de produção e/ou e-mail; resumo do dia escrito pela IA do app de produção). Só **planeje e me pergunte como integrar** antes de fazer.
7. **IA da etiqueta azul:** Edge Function `supabase/functions/ler-etiqueta/index.ts`. Ela baixa a foto do Storage e manda para o **Gemini 2.5 Flash** (secret `GEMINI_API_KEY`), pedindo JSON `{cliente, codigo_peca, quantidade}`. Deixe o código pronto; o deploy é feito à parte.

**Futuro (não implementar, só não atrapalhar):** faturamento × meta, e expansão para outros setores com o mesmo modelo de lotes, etapas, celulares e perfis.

Crie um `README.md` curto com: primeiro acesso, como criar usuário, como parear um celular, como gravar uma tag e as URLs das páginas.
