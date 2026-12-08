# Gestão Gaiolas NFC — Tremps

App web (HTML + JS puro, PWA) que acompanha cada gaiola da Produção até a Expedição.
Banco: Supabase **gaiolas-nfc** (`sql/gaiolas_nfc.sql`). Hospedagem: **GitHub Pages** (branch `main`, raiz), publicado automaticamente a cada push. Domínio no arquivo `CNAME`; o DNS fica na Zona da HostGator (registro CNAME `gaiolas` → `cw852mmkzr-rgb.github.io`), como os sites da Tremps e da Cromo.

> Repositório **público**: nunca coloque chaves secretas (service_role, Gemini) em nenhum arquivo.
> No site só vai a chave pública (`sb_publishable_…`).

## Endereço
`https://gaiolas.robotics100.com.br` (constante `SITE_URL` em `shared.js`).
Esse endereço fica gravado nas tags NFC, que **nunca são regravadas**: não mude depois de gravar as tags.

| Página | Para quem | O que faz |
|---|---|---|
| `/` (`index.html`) | Celulares dos setores | Login, pareamento (`/?ativar=…`), leitura da gaiola (`/?g=TAG-NFC-1`; o formato antigo `?g=ART-0001` das tags já gravadas continua valendo) |
| `/admin.html` | Admin | Usuários, celulares, tags, cadastros, alertas, estoque de sobras e cancelamento de lotes |
| `/gerencia.html` | Gerência e PCP | Painel geral: relógio, números do dia, funil. Numa TV fixa use `/gerencia.html?tv=1` (não sai por inatividade) |
| `/telao.html` | TV da Expedição (usuário Gerência) | Alterna "ao vivo" e "histórico do dia" a cada `telao_troca_segundos`. Nunca sai sozinho; para trocar de usuário, toque duas vezes no relógio |
| `/folha.html` | PCP e Gerência veem; **só o Admin fecha** | Folha do dia ao vivo, fechar, alterações depois do fechamento, PDF |
| `/pcp.html` | (fora do menu por enquanto) | Peça bruta no pátio, programação da esmaltação (versões), programado × realizado. Para voltar: `pronta: true` em `G.PAGINAS` (`shared.js`) |
| `/historico.html?g=TAG-NFC-1` ou `?ciclo=…` | PCP e Gerência | Tudo de uma gaiola ou lote: original × final, números, tempos, foto da etiqueta azul, erros, justificativas, estoque e linha do tempo com o celular de cada ação |
| `/perdas.html` | PCP e Gerência | Perda real por motivo/peça/cliente ("Recuperadas" não entram), erros de etiqueta (quem errou, deixou passar, achou e corrigiu), peças a mais (só registro, por peça) e pendências agora |
| `/relatorios.html` | PCP e Gerência | Período com comparação ao anterior, produção e tendência, ranking de peças, perdas e retrabalho, lead time, programado × realizado, sobras paradas, busca de peça, PDF e Excel |

## Primeiro acesso
O primeiro admin já existe (usuário `eduardo`). Se precisar criar outro do zero:
1. Supabase → Authentication → Add user: e-mail `USUARIO@gaiolas.local`, senha = PIN de 6 números, marque *Auto Confirm*.
2. SQL Editor: `select public.gaiola_promover_admin('USUARIO@gaiolas.local', 'Nome');`

Entre em `/admin.html` com o **usuário** (sem o `@gaiolas.local`) e o **PIN**.

## Criar usuário
Admin → **Usuários** → **+ Novo usuário**: login, nome, PIN (o botão *Gerar* sugere um) e perfis.
- **Cargo** (opcional, ex.: *Líder gabaritagem*): aparece embaixo do nome no topo, no lugar da lista de perfis. Só exibição; quem manda no acesso são os perfis. Fica em `gaiola_usuario_cargo` (`sql/cargo_usuario.sql`).
- Operador: o perfil do setor (`Produção`, `Esmaltação`, `Expedição`, `Retrabalho`), pode ter mais de um.
- `PCP` e `Gerência`: entram de qualquer aparelho, sem pareamento.
- `Admin`: faz tudo.

O PIN aparece uma vez, para entregar à pessoa. Para trocar o PIN ou bloquear: **Editar**.
Usuário bloqueado não entra mais. Nada é apagado.
**Excluir** (só Admin): quem nunca registrou nada é apagado de vez; quem já registrou é bloqueado (login recusado) e some da lista, com o nome mantido no histórico. Não exclui a si mesmo nem o último admin (`gaiola_excluir_usuario`, `sql/excluir_usuario.sql`).

## Parear um celular
O celular pareado **não pede usuário nem PIN**: ao ler a tag ou o QR, já abre a etapa do setor.
Por dentro, cada celular pareado ganha uma conta interna (`cel-…`, perfil = setor, nome = nome do celular), que não aparece em Usuários. Quem fica registrado nas etapas é o **nome do celular** (ex.: *Esmaltação 01*). Bloquear o celular bloqueia a conta na hora.
A Edge Function `gaiola-celular` (verify_jwt = false) troca o token do pareamento por uma sessão dessa conta. SQL em `sql/celular_sem_login.sql`.
Usuário e PIN ficam só para PCP, Gerência e Admin (PC ou celular sem pareamento).

1. Admin → **Celulares** → escolha o setor (Produção, Esmaltação, Expedição ou Retrabalho), dê um nome (ex.: *Esmaltação 01*, *Retrabalho 01*) → **Gerar QR de ativação**. Computador (Expedição, Retrabalho): no site, "Parear este aparelho" embaixo do login e digitar o código.
2. No celular do setor, aponte a câmera para o QR e abra o link **no Chrome** (o NFC só funciona no Chrome do Android).
3. O celular mostra *"Celular pareado: Esmaltação 01"*. O QR vale 30 min e só pode ser usado uma vez.

Também dá para parear de dentro do app: entrar → **Ler QR de ativação**. No **iPhone** use sempre esse botão: primeiro instale o app (Safari › Compartilhar › Adicionar à Tela de Início), abra pelo ícone e pareie lá dentro. O app instalado não enxerga o pareamento feito no Safari, e sem instalar o alarme não toca com o iPhone bloqueado (precisa iOS 16.4+). O iPhone não lê NFC: use o QR da etiqueta.

Esse celular só faz as etapas do setor dele.
Celular perdido: **Bloquear** (para na hora).
**Celular Admin** (08/12/2026, `sql/celular_admin.sql`): em Admin → Celulares, escolha **Admin (todas as etapas)**. Esse celular faz **todas as etapas bipando a tag** — abre direto a etapa em que o lote está (Produção, Esmaltação, Expedição ou Retrabalho) — e tem abas com a lista/folha de cada setor e o botão **Telas do PC** (Painel, Folha, Histórico, Admin…). Diferente dos outros, **não entra sozinho**: pede usuário e PIN de um **administrador** (fica salvo 4 h); outro usuário é recusado (no banco: `_gaiola_ator` exige perfil admin quando o aparelho é `admin`, e `_gaiola_conta_celular` nunca cria conta interna para ele). Cada etapa fica registrada no setor da etapa, com o nome de quem entrou e o aparelho (ex.: *Admin 01*). Não tem alarme. `gaiola_pendencias(p_token, p_setor)` recebe o setor da aba.

**Ajuste do admin** (08/12/2026, `sql/ajuste_admin.sql`): no celular Admin, todo lote mostra o quadro **"Admin · corrigir este lote"**: **Modificar dados** (cliente, peça, quantidade, quem fez, pré-inspeção, LIBERAR/JATEAR — `gaiola_admin_ajustar_dados`), **Voltar etapa** (desfaz a última: conferência da Expedição, recebimento, início da Esmaltação, recusa, liberação do jateamento ou o próprio apontamento, que apaga o lote e libera a tag — `gaiola_admin_voltar_etapa`) e, depois da Expedição, **Quantidade real** (`gaiola_admin_ajustar_recebido`, refaz falta/sobra e o abatimento do Retrabalho do dia). Lote já concluído (tag reaproveitada): **Procurar lote já concluído** no início do Admin. Nada disso vira erro, evento na linha do tempo nem alteração da folha (o gatilho da folha pula quando `gaiola.ajuste_admin` = 1); o único rastro é `gaiola_ajustes_admin` (antes, depois e o que foi apagado), que só admin lê em **Admin → Ajustes do admin**. Limites: lote expedido no modo antigo (com sobras) e lote com recusa já corrigida não voltam de etapa; apagar apontamento não vale se a folha do dia já foi fechada.

Pareou por engano? No próprio aparelho, embaixo da tela do setor: **Desparear este aparelho** (pede usuário e PIN do admin). Aparelho já bloqueado/excluído mostra **Entrar com usuário e PIN**, que esquece o pareamento daquele navegador.
**Excluir** (só Admin): o aparelho para na hora, perde os alarmes e sai da lista. Se nunca registrou nada, é apagado de vez; se já registrou, o nome continua no histórico das gaiolas (`gaiola_excluir_dispositivo`, `sql/excluir_dispositivo.sql`). Para voltar a usar, pareie de novo.

## Gravar uma tag (NTAG215)
1. Admin → **Tags** → **+ Cadastrar gaiolas** (piloto: 20 → Tag NFC 1 a Tag NFC 20; no banco `TAG-NFC-1`…). Desde 07/12/2026 o código é TAG-NFC-N (antes ART-0001); `sql/tag_nfc_codigo.sql` renomeou as gaiolas e os lotes.
2. No **celular Android (Chrome)**, entre no admin → **Tags** → **Gravar tags em sequência**.
3. Encoste a tag e segure parada: o app grava o link `…/?g=TAG-NFC-1` e vincula o UID da tag à gaiola. Toque em **Próxima**.

A tag não é regravada: se ela já tiver o link de outra gaiola, o app recusa.
Tag perdida ou danificada: **Situação**.
**Excluir** (só Admin): gaiola com lote em andamento não pode; nunca usada é apagada; com lotes antigos sai da lista e não pode mais ser usada (lotes ficam no histórico; o código não é reaproveitado). `gaiola_excluir_gaiola`, `sql/excluir_gaiola.sql`. **Etiqueta** imprime o QR de reserva (60 × 40 mm), para quando a tag falhar.

## No celular do setor
A tela inicial mostra as **pendências do setor**, atualizadas sozinhas. Recusas a corrigir aparecem primeiro, em vermelho, com vibração e som.
**Ler gaiola** abre a etapa da vez. Se a gaiola estiver em outro setor, o celular só mostra os dados.
- **Produção:** apontar (escolher ESMALTAR ou JATEAR e tocar em Confirmar), liberar depois do jateamento e corrigir uma recusa.
- **Esmaltação:** iniciar e recusar **só com a gaiola lida na mão** (tag NFC ou QR da etiqueta, pelo app ou abrindo direto pela tag/câmera do celular; tocar na lista ou digitar o número não libera), recusar marcando os campos errados e registrar etiqueta azul (foto + dados → lote `EXT-…`). A fila do PCP aparece no topo. Não justifica mais falta (desde 05/12/2026 é o Retrabalho).
- **Expedição (computador):** não lê nada. Clica na gaiola da lista: aparece a **Quantidade prevista** e, ao lado, a **Quantidade real** para digitar (07/12/2026). Não precisa dizer se faltou ou sobrou: menos que o previsto vira falta: o banco abate primeiro o retrabalho apontado hoje naquele código e a tela mostra "Faltaram 500 peças. 400 já estavam no retrabalho. Ainda faltam 100 — o Retrabalho vai justificar" (ou "todas já apontadas no retrabalho. Lote encerrado"); sem alarme; mais vira "a mais": a quantidade do lote é corrigida sozinha para o que chegou (o apontado fica em `quantidade_original`, a diferença em `gaiola_ciclos.excesso`), fica registrado erro de apontamento da Produção (ou da Esmaltação na etiqueta azul) e o lote encerra (`sql/expedicao_amais_corrige.sql`); igual encerra o lote. Etiqueta errada (cliente/código) e observação são opcionais. Banco: `gaiola_expedicao_confirmar` (`sql/retrabalho.sql`). Parear o computador: no login, "Parear este aparelho" e digitar o código que o Admin mostra.
- **Retrabalho (computador ou celular, sem NFC/QR) — desde 07/12/2026 (`sql/retrabalho_saldo.sql`):**
  - **Aba "Apontar defeitos" (a principal) = a própria folha FOC044 na tela** (08/12/2026): cabeçalho com o logo, os nomes dos defeitos e os números (16, 17 … 26, 27) e uma linha por código (os em esmaltação agora, os que iniciaram hoje, os já apontados e os adicionados em "+ Código"). Cada casa código × defeito (`gaiola_defeitos`) mostra o número salvo com um **+** ao lado: o + abre o painel "Quantas a mais?" (digitar, ou +1/+5/+10/+50) e **soma** (`gaiola_retrabalho_apontar`) — o número nunca se apaga, vai somando (08/12/2026). No painel, "Errou? Corrigir o total" abre a correção (−1/+1 ou digitar; `gaiola_retrabalho_ajustar`: baixar tira dos apontamentos mais novos, nunca abaixo do que já abateu falta de lote). Os botões "Corrigir números" e "Desfazer" saíram da tela (08/12/2026). Sem internet: "Sem conexão — nada foi registrado" e o toque não conta.
  - **Saldo do dia:** os apontamentos somam por código de peça e por dia (SP). Quando a Expedição fecha um lote com falta, o banco abate esse saldo (`_gaiola_retrabalho_abater`: lote fechado primeiro, apontamento mais antigo primeiro) e grava justificativa **automática** por defeito; apontamento que chega depois também abate. Na virada do dia o saldo "zera" (é por data; nada é apagado).
  - **Planilha do dia (FOC044):** ao vivo embaixo da tela — código × 14 defeitos, 26 Total de Rejeição, 27 Total Esmaltação (lotes que iniciaram a esmaltação hoje), % rejeição, já abatido e saldo. **Imprimir / PDF** no layout do papel (configuração `FOC044` no topo de `celular.js`).
  - **Aba "Faltas para justificar":** só o que sobrou depois do abatimento ("Faltaram 500 · 400 do retrabalho · faltam 100"). Justifica com os motivos manuais (`gaiola_motivos`; "Rebarba" e "Recuperadas" foram desativados em 07/12) via `gaiola_retrabalho_justificar`, que pode ser em partes.
  - **Admin › Cadastros › Defeitos (quadro do Retrabalho):** número do formulário, nome, ordem (↑ ↓), criar, renomear e desativar.
  - **Painel:** "Retrabalho hoje" e o defeito mais comum. **Histórico:** a falta dividida em "do retrabalho" (por defeito) e "justificada na mão". **Perdas:** Retrabalho (defeitos) × Perda sem retrabalho. **Relatórios:** seção Retrabalho (ranking de defeitos com o número, defeitos por peça, % de rejeição, % da falta coberta, saldo que sobrou por período; também no Excel).

Sem internet aparece *"Sem conexão — nada foi registrado"*. A tela de sucesso só aparece com a resposta do banco.
Se a tag lida por NFC não for a cadastrada para aquela gaiola, nada pode ser registrado com ela.

## Folha do PCP e programação
- **Folha do dia:** no modelo de papel PROD003 "Controle de saída peças brutas" (07/12/2026): linhas fixas de código (lista `FOLHA.codigos` no topo de `folha.html`); cada gaiola apontada entra na linha do código dela ("1.600 + 1.600", casando pelo número: 14082 → ITB14082) com o TOTAL ao lado e o TOTAL GERAL embaixo; código que não está no papel entra numa linha a mais. Montada sozinha com os lotes do dia (cancelados e etiquetas azuis ficam de fora); o detalhe de cada gaiola fica embaixo, só na tela. O botão **Fechar a folha** (só o Admin vê; o banco também só aceita do Admin, `sql/folha_so_admin.sql`) grava a versão oficial. Depois disso, qualquer mudança num lote daquele dia exige justificativa e aparece embaixo da folha. **Imprimir / PDF** usa o layout oficial (A4 deitado).
  O layout fica no bloco `FOLHA` no topo de `folha.html` (código do documento, revisão, colunas e assinaturas): é só ajustar quando chegar a foto do modelo de papel.
- **Programação:** escolha o dia (padrão: amanhã), monte a fila (arraste ou use ↑ ↓, ou o "+ Programar" das peças no pátio) e salve. Cada salvamento é uma nova versão e as anteriores ficam guardadas. A Esmaltação vê a fila do dia no celular. "Realizado" conta as gaiolas que **iniciaram a esmaltação** naquele dia.

## Alarmes entre setores (celular toca mesmo bloqueado)
- **Recusa da Esmaltação → toca nos celulares da Produção.**
- Falta registrada pela Expedição **não toca alarme**: vai para a fila do Retrabalho (desde 05/12/2026). O Retrabalho não tem alarme, e o app de alarme não pareia com ele.
- O alarme repete a cada 2 min (até 1 h) até alguém do setor tocar em **"Recebido"**. Para sozinho se o problema for resolvido antes.
- "Recebido" só confirma que viu. **Para corrigir uma recusa, a Produção precisa bipar a gaiola** (tag NFC ou QR da etiqueta de reserva). Pela lista ou pelo alarme, o celular mostra o que está errado e pede a leitura. Digitar o número não libera.
- Com o app aberto aparece uma tela vermelha com som. Com o celular bloqueado chega uma notificação: tocar nela abre a gaiola e já conta como "Recebido".
- Fica registrado quem viu e quando. Quem mandou vê na tela inicial ("Avisos que este setor mandou hoje"), no lote e no Histórico.

**Ativar em cada celular de setor (uma vez):** entrar no app (Chrome do Android) → tela inicial → **Ativar alarmes** → **Permitir**.
Se aparecer "Alarmes bloqueados", libere em: cadeado ao lado do endereço → Permissões → Notificações → Permitir.
**App de alarme para Android (despertador):** `android-alarme/` — toca em tela cheia por cima do bloqueio, no silencioso, até alguém tocar em RECEBIDO. Baixar e parear em Admin › Celulares › "App de alarme para Android". Detalhes em `android-alarme/README.md`.

**Testar:** com os alarmes ligados, toque em **Testar alarme** e bloqueie a tela. Em ~15 s chega uma notificação de teste só nesse celular (não cria alarme nem entra no histórico). Se não chegar: Chrome › Bateria › Sem restrições, "Não perturbe" desligado e volume de notificação ligado.

Por dentro:
- tabelas `gaiola_alarmes` e `gaiola_push_inscricoes`;
- gatilho em `gaiola_eventos`;
- job `gaiolas_alarmes` (a cada minuto);
- Edge Function `gaiolas-push` (Web Push).

As chaves de notificação (VAPID) foram geradas no servidor e ficam no Vault. O SQL está em `sql/alarmes_setores.sql`.

## Alertas e resumos automáticos (fase 6)
- A cada 15 min o banco confere os alertas (job `gaiolas_cron`, extensão `pg_cron`):
  - falta acima do limite num lote;
  - falta sem justificar;
  - lote parado na mesma etapa;
  - recusa da Esmaltação;
  - chegou peça a mais.
- Cada alerta é registrado **uma vez** em `gaiola_alertas`. Falta sem justificar e lote parado repetem 1 vez por dia enquanto continuarem.
- **Resumo do dia** (hora em Admin › Alertas) e **da semana** (segunda): números do banco (`_gaiola_resumo_dados`) + um parágrafo da IA (`ia-fabrica` da Tremps), montados pela Edge Function `gaiolas-resumo`. Só sai em dia com movimento.
- **Envio:** pelo MR.ROBOT (`whatsapp-bot` da Tremps). Começa **desligado**: tudo fica só registrado em Admin › Alertas até o canal ser ligado lá. Das 22:00 às 06:00 (ajustável) os alertas esperam.
- Admin › Alertas: canal, números, horários, alertas ligados, limites, **prévia** do resumo (não envia nada) e a lista dos últimos alertas.
- SQL em `sql/fase6_alertas.sql`; a Edge Function em `supabase/functions/gaiolas-resumo/`. O token interno do agendador fica no Vault do Supabase (nunca no repositório).

## Leitura automática da etiqueta azul (fase 7)
Na Esmaltação, depois da foto da etiqueta azul, o celular chama a Edge Function `ler-etiqueta`:
- ela lê a foto no bucket privado e manda para o **Gemini 2.5 Flash**;
- devolve cliente, peça e quantidade.

O app **só preenche campo vazio** e marca "leitura automática, confira". Quem confirma e registra é o operador.
O que a IA leu fica guardado no lote (`ia_leitura`). O Histórico mostra "Lido pela IA × Confirmado".
Peça só casa com o cadastro se for igual, ignorando traço, ponto e espaço (`401.1` = `401-1`). Nunca por pedaço de código.
Enquanto a função não estiver publicada, a tela segue normal: aparece "Leitura automática indisponível — preencha à mão".

**Deploy (feito à parte, uma vez)** — precisa da [Supabase CLI](https://supabase.com/docs/guides/cli) logada:
```
supabase secrets set GEMINI_API_KEY=<sua chave do Google AI Studio> --project-ref pbxdedltrnnsfihissuq
supabase functions deploy ler-etiqueta --project-ref pbxdedltrnnsfihissuq
```
A chave do Gemini vai só no secret do Supabase. Nunca coloque essa chave em arquivo deste repositório.

## Testar antes do piloto (celular pessoal + QR no lugar da tag)
O QR da etiqueta (Admin › Tags › marcar as gaiolas › **Imprimir etiquetas**) faz tudo o que a tag faz: lido pelo app (Ler gaiola › Ler QR) ou pela câmera do próprio celular.
Os testes gravam no banco de verdade. Antes do piloto, rode `sql/zerar_testes.sql` uma vez: ele apaga o movimento e mantém usuários, cadastros e gaiolas.

## Celular sem NFC / tag falhou
Em **Ler gaiola**: digite o número (ex.: `12` = Tag NFC 12) ou leia o QR da etiqueta de reserva.

## Estrutura
```
index.html  admin.html  shared.js  shared.css  manifest.json  sw.js  icones/
sql/gaiolas_nfc.sql                    schema (já aplicado; não alterar)
supabase/functions/gaiola-usuarios/    Edge Function de usuários (já publicada)
```
