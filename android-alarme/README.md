# Alarme Gaiolas (Android)

App que **só toca alarme**, igual despertador, quando o setor recebe um alarme do Gestão Gaiolas NFC
(recusa da Esmaltação → Produção; falta na Expedição → Esmaltação).

- Tela cheia vermelha **por cima do bloqueio**, som de **alarme** (toca no silencioso, volume no máximo
  enquanto toca) e vibração, **até alguém tocar em RECEBIDO**. O RECEBIDO para o alarme em todos os aparelhos do setor.
- Pareia com o **código** de Admin › Celulares (como o computador da Expedição). Sem login e sem Firebase.
- Fica vigiando em primeiro plano (ícone fixo "Alarme ativo"), perguntando ao banco a cada 20 s
  (`gaiola_app_alarmes`). VI = `gaiola_app_alarme_visto`. SQL em `sql/app_alarme.sql`.
- Kotlin puro (sem bibliotecas), minSdk 26 (Android 8), targetSdk 34.

## Baixar
https://github.com/cw852mmkzr-rgb/gaiolas-tremps/releases/latest/download/alarme-gaiolas.apk
(também em Admin › Celulares › "App de alarme para Android", com QR).

## Como o APK é montado
O GitHub Actions (`.github/workflows/apk-alarme.yml`) monta e publica a cada mudança em `android-alarme/`.
A assinatura usa a chave guardada **fora do repositório** em `C:\Users\leona\.alarme-gaiolas\`
(`alarme.p12` + `senha.txt`) e copiada para os secrets do GitHub. **Não perca essa pasta**: sem a mesma
chave, as próximas versões não instalam por cima (teria que desinstalar e parear de novo).

Configurar os secrets (uma vez, no PowerShell, dentro da pasta do projeto):

```
[Convert]::ToBase64String([IO.File]::ReadAllBytes("$env:USERPROFILE\.alarme-gaiolas\alarme.p12")) | gh secret set ALARME_KEYSTORE_B64
Get-Content "$env:USERPROFILE\.alarme-gaiolas\senha.txt" -Raw | gh secret set ALARME_KEYSTORE_PASS
gh workflow run apk-alarme.yml
```

Sem os secrets o build roda só para conferir e não publica.
