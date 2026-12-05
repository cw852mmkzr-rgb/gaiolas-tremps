package br.com.tremps.alarmegaiolas

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Tela do app: parear com o código do Admin e conferir se está tudo pronto para tocar. */
class MainActivity : Activity() {

    private val ui = Handler(Looper.getMainLooper())
    private lateinit var raiz: LinearLayout
    private val VERDE = Color.parseColor("#00B862")
    private val ESCURO = Color.parseColor("#0A0D12")
    private val CINZA = Color.parseColor("#64748B")
    private val atualizar = object : Runnable {
        override fun run() { if (Prefs(this@MainActivity).pareado()) desenhar(); ui.postDelayed(this, 3000) }
    }

    private fun dp(v: Int) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        raiz = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(28), dp(20), dp(28))
        }
        setContentView(ScrollView(this).apply { setBackgroundColor(Color.parseColor("#F3F5F4")); addView(raiz) })
    }

    override fun onResume() {
        super.onResume()
        val p = Prefs(this)
        if (p.pareado()) AlarmeService.iniciar(this)
        desenhar()
        ui.removeCallbacks(atualizar)
        ui.postDelayed(atualizar, 3000)
    }

    override fun onPause() {
        ui.removeCallbacks(atualizar)
        super.onPause()
    }

    // ------------------------------------------------------------------ telas
    private fun desenhar() {
        raiz.removeAllViews()
        cabecalho()
        if (Prefs(this).pareado()) telaPareado() else telaParear()
    }

    private fun cabecalho() {
        raiz.addView(texto("Alarme Gaiolas", 26f, ESCURO, true))
        raiz.addView(texto("Tremps · toca como despertador quando o setor recebe um alarme", 14f, CINZA).apply { setPadding(0, dp(2), 0, dp(18)) })
    }

    private fun telaParear() {
        val card = cartao()
        card.addView(texto("Parear este celular", 18f, ESCURO, true))
        card.addView(texto("No computador: Admin › Celulares › escolha o setor (Produção ou Esmaltação), dê um nome (ex.: Alarme Produção 01) e clique em Gerar QR de ativação. Digite aqui o código que aparece.", 14f, CINZA).apply { setPadding(0, dp(6), 0, dp(12)) })
        val campo = EditText(this).apply {
            hint = "Código (ex.: 3F9A1C07B2)"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            typeface = Typeface.MONOSPACE
        }
        card.addView(campo)
        val erro = texto("", 14f, Color.parseColor("#DC2626")).apply { visibility = View.GONE }
        val botao = botao("Parear", VERDE, ESCURO)
        botao.setOnClickListener {
            val cod = campo.text.toString().uppercase(Locale.ROOT).replace(Regex("[^0-9A-Z]"), "")
            if (cod.length < 6) { erro.text = "Digite o código que aparece no Admin."; erro.visibility = View.VISIBLE; return@setOnClickListener }
            botao.isEnabled = false; botao.text = "Pareando…"; erro.visibility = View.GONE
            Thread {
                try {
                    val r = Api.parear(cod)
                    val p = Prefs(this)
                    p.token = r.getString("token")
                    p.setor = r.optString("setor")
                    p.apelido = r.optString("apelido")
                    p.ultimoErro = null
                    p.ultimaVerificacao = 0L
                    runOnUiThread {
                        AlarmeService.iniciar(this)
                        pedirNotificacoes()
                        desenhar()
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        erro.text = e.message ?: "Não consegui parear."; erro.visibility = View.VISIBLE
                        botao.isEnabled = true; botao.text = "Parear"
                    }
                }
            }.start()
        }
        card.addView(botao, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(56)).apply { topMargin = dp(12) })
        card.addView(erro)
        raiz.addView(card)
    }

    private fun telaPareado() {
        val p = Prefs(this)
        val card = cartao()
        card.addView(texto(p.apelido ?: "Aparelho", 20f, ESCURO, true))
        card.addView(texto("Toca quando: " + when (p.setor) {
            "producao" -> "a Esmaltação recusar uma gaiola"
            "esmaltacao" -> "a Expedição registrar uma falta"
            else -> "chegar alarme para " + Prefs.nomeSetor(p.setor)
        }, 14f, CINZA).apply { setPadding(0, dp(4), 0, dp(10)) })
        val erro = p.ultimoErro
        val estado = when {
            erro != null && Api.pareamentoPerdido(erro) -> "⛔ $erro"
            erro != null -> "⚠️ $erro (tentando de novo)"
            p.ultimaVerificacao == 0L -> "⏳ Conectando…"
            else -> "✅ Vigiando · conferido às " + SimpleDateFormat("HH:mm:ss", Locale("pt", "BR")).format(Date(p.ultimaVerificacao))
        }
        card.addView(texto(estado, 15f, ESCURO, true))
        val etapas = botao("Abrir o app de etapas (já pareado)", Color.parseColor("#1D4ED8"), Color.WHITE)
        etapas.setOnClickListener { abrirEtapas() }
        card.addView(etapas, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(52)).apply { topMargin = dp(12) })
        card.addView(texto("Abre o site das etapas (ler gaiola, apontar, corrigir) já pareado como este mesmo aparelho — sem outro código.", 12f, CINZA).apply { setPadding(0, dp(6), 0, 0) })
        raiz.addView(card)

        // Checklist: o que precisa estar liberado para tocar com a tela bloqueada
        val lista = cartao()
        lista.addView(texto("Para tocar com a tela bloqueada", 17f, ESCURO, true).apply { setPadding(0, 0, 0, dp(8)) })
        item(lista, notificacoesOk(), "Notificações", "Permitir") { pedirNotificacoes() }
        item(lista, telaCheiaOk(), "Alarme em tela cheia", "Liberar") { abrirTelaCheia() }
        item(lista, bateriaOk(), "Bateria sem restrição", "Liberar") { pedirBateria() }
        item(lista, sobreporOk(), "Sobrepor a outros apps", "Liberar") { pedirSobrepor() }
        if (ehXiaomi()) {
            lista.addView(texto("Xiaomi / Redmi / Poco: libere também \"Mostrar na tela de bloqueio\" e \"Abrir novas janelas em segundo plano\".", 13f, Color.parseColor("#B45309")).apply { setPadding(0, dp(8), 0, dp(4)) })
            val bx = botao("Abrir permissões da Xiaomi", Color.WHITE, ESCURO)
            bx.setOnClickListener { abrirPermissoesXiaomi() }
            lista.addView(bx, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(46)))
        }
        lista.addView(texto("Deixe o celular no carregador durante o turno. Em Xiaomi/Redmi, também: Configurações › Apps › Alarme Gaiolas › Início automático = ligado.", 13f, CINZA).apply { setPadding(0, dp(8), 0, 0) })
        raiz.addView(lista)

        cartaoSom()

        val teste = botao("Testar alarme (toca em 10 s)", VERDE, ESCURO)
        teste.setOnClickListener {
            AlarmeService.iniciar(this, AlarmeService.ACAO_TESTE)
            teste.text = "Bloqueie a tela agora…"
            ui.postDelayed({ teste.text = "Testar alarme (toca em 10 s)" }, 12_000)
        }
        raiz.addView(teste, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(60)).apply { topMargin = dp(8) })

        val desparear = botao("Desparear este celular", Color.WHITE, Color.parseColor("#DC2626"))
        desparear.setOnClickListener {
            AlertDialog.Builder(this)
                .setTitle("Desparear?")
                .setMessage("Este celular para de tocar os alarmes. Para voltar, será preciso um novo código do Admin. (Exclua também o aparelho em Admin › Celulares.)")
                .setNegativeButton("Cancelar", null)
                .setPositiveButton("Desparear") { _, _ ->
                    AlarmeService.parar(this)
                    Prefs(this).limpar()
                    desenhar()
                }
                .show()
        }
        raiz.addView(desparear, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(52)).apply { topMargin = dp(12) })
    }

    // ------------------------------------------------------------------ app de etapas (site)
    /** Abre o site no navegador levando o pareamento (depois do "#", não vai para a internet). */
    private fun abrirEtapas() {
        val p = Prefs(this)
        val tk = p.token ?: return
        val url = "https://gaiolas.robotics100.com.br/#vincular=" + tk +
            "&setor=" + Uri.encode(p.setor ?: "") + "&apelido=" + Uri.encode(p.apelido ?: "")
        val i = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            startActivity(Intent(i).setPackage("com.android.chrome"))   // Chrome: o NFC e a câmera funcionam
        } catch (_: Exception) {
            try { startActivity(i) } catch (_: Exception) { }
        }
    }

    // ------------------------------------------------------------------ som do alarme
    private val PEDIDO_SOM = 20

    private fun cartaoSom() {
        val p = Prefs(this)
        val card = cartao()
        card.addView(texto("Som do alarme", 17f, ESCURO, true).apply { setPadding(0, 0, 0, dp(6)) })
        val atual = p.som
        opcaoSom(card, atual == "sirene", "Sirene (padrão)", "Dois tons alternando, tipo bombeiro") { escolherSom("sirene", null) }
        opcaoSom(card, atual == "bipe", "Bipe de despertador", "Bipes rápidos e agudos") { escolherSom("bipe", null) }
        opcaoSom(card, atual.startsWith("uri:"),
            if (atual.startsWith("uri:")) "Som do celular: " + (p.nomeSom ?: "escolhido") else "Um som do celular…",
            "Escolher entre os toques do aparelho") { abrirSeletorSom() }
        val ouvir = botao("▶  Ouvir (4 s)", Color.WHITE, ESCURO)
        ouvir.setOnClickListener { Som.previa(this) }
        card.addView(ouvir, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(48)).apply { topMargin = dp(8) })
        raiz.addView(card)
    }

    private fun opcaoSom(pai: LinearLayout, marcado: Boolean, nome: String, sub: String, clique: () -> Unit) {
        val l = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(10), dp(12), dp(10))
            background = GradientDrawable().apply {
                cornerRadius = dp(10).toFloat()
                setColor(if (marcado) Color.parseColor("#DCFCE9") else Color.WHITE)
                setStroke(dp(if (marcado) 2 else 1), if (marcado) VERDE else Color.parseColor("#E2E8F0"))
            }
            isClickable = true
            setOnClickListener { clique() }
            layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(8) }
        }
        l.addView(texto((if (marcado) "✅  " else "○  ") + nome, 16f, ESCURO, marcado))
        l.addView(texto(sub, 13f, CINZA).apply { setPadding(dp(28), dp(2), 0, 0) })
        pai.addView(l)
    }

    private fun escolherSom(som: String, nome: String?) {
        val p = Prefs(this)
        p.som = som
        p.nomeSom = nome
        desenhar()
        Som.previa(this)   // já toca um pouquinho do escolhido
    }

    private fun abrirSeletorSom() {
        val p = Prefs(this)
        val i = Intent(RingtoneManager.ACTION_RINGTONE_PICKER)
            .putExtra(RingtoneManager.EXTRA_RINGTONE_TYPE, RingtoneManager.TYPE_ALL)
            .putExtra(RingtoneManager.EXTRA_RINGTONE_TITLE, "Som do alarme")
            .putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
            .putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, false)
        if (p.som.startsWith("uri:")) i.putExtra(RingtoneManager.EXTRA_RINGTONE_EXISTING_URI, Uri.parse(p.som.removePrefix("uri:")))
        try { startActivityForResult(i, PEDIDO_SOM) } catch (_: Exception) { }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PEDIDO_SOM || resultCode != RESULT_OK || data == null) return
        @Suppress("DEPRECATION")
        val uri = data.getParcelableExtra<Uri>(RingtoneManager.EXTRA_RINGTONE_PICKED_URI) ?: return
        val nome = try { RingtoneManager.getRingtone(this, uri)?.getTitle(this) } catch (_: Exception) { null }
        escolherSom("uri:$uri", nome)
    }

    // ------------------------------------------------------------------ permissões
    private fun nm() = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun notificacoesOk(): Boolean =
        nm().areNotificationsEnabled() &&
            (Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED)

    private fun telaCheiaOk(): Boolean = Build.VERSION.SDK_INT < 34 || nm().canUseFullScreenIntent()

    private fun bateriaOk(): Boolean = (getSystemService(Context.POWER_SERVICE) as PowerManager).isIgnoringBatteryOptimizations(packageName)

    private fun pedirNotificacoes() {
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 10)
        } else if (!nm().areNotificationsEnabled()) {
            startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
        }
    }

    private fun abrirTelaCheia() {
        if (Build.VERSION.SDK_INT >= 34) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, Uri.parse("package:$packageName")))
            } catch (_: Exception) {
                startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
            }
        }
    }

    private fun sobreporOk(): Boolean = Settings.canDrawOverlays(this)

    private fun pedirSobrepor() {
        try {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        } catch (_: Exception) {
            abrirDetalhesApp()
        }
    }

    private fun ehXiaomi(): Boolean =
        listOf("xiaomi", "redmi", "poco").any { Build.MANUFACTURER.lowercase(Locale.ROOT).contains(it) || Build.BRAND.lowercase(Locale.ROOT).contains(it) }

    private fun abrirPermissoesXiaomi() {
        val tentativas = listOf(
            Intent("miui.intent.action.APP_PERM_EDITOR")
                .setClassName("com.miui.securitycenter", "com.miui.permcenter.permissions.PermissionsEditorActivity")
                .putExtra("extra_pkgname", packageName),
            Intent("miui.intent.action.APP_PERM_EDITOR")
                .setClassName("com.miui.securitycenter", "com.miui.permcenter.permissions.AppPermissionsEditorActivity")
                .putExtra("extra_pkgname", packageName),
        )
        for (i in tentativas) {
            try { startActivity(i); return } catch (_: Exception) { }
        }
        abrirDetalhesApp()
    }

    private fun abrirDetalhesApp() {
        try { startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))) } catch (_: Exception) { }
    }

    @SuppressLint("BatteryLife")
    private fun pedirBateria() {
        try {
            startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
        } catch (_: Exception) {
            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        desenhar()
    }

    // ------------------------------------------------------------------ peças de tela
    private fun texto(t: String, sp: Float, cor: Int, negrito: Boolean = false) = TextView(this).apply {
        text = t
        setTextSize(TypedValue.COMPLEX_UNIT_SP, sp)
        setTextColor(cor)
        if (negrito) typeface = Typeface.DEFAULT_BOLD
    }

    private fun cartao() = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(16), dp(16), dp(16))
        background = GradientDrawable().apply { cornerRadius = dp(14).toFloat(); setColor(Color.WHITE); setStroke(dp(1), Color.parseColor("#E2E8F0")) }
        layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(12) }
    }

    private fun botao(t: String, fundo: Int, cor: Int) = Button(this).apply {
        text = t
        isAllCaps = false
        setTextColor(cor)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 17f)
        typeface = Typeface.DEFAULT_BOLD
        background = GradientDrawable().apply {
            cornerRadius = dp(12).toFloat(); setColor(fundo)
            if (fundo == Color.WHITE) setStroke(dp(1), Color.parseColor("#FCA5A5"))
        }
    }

    private fun item(pai: LinearLayout, ok: Boolean, nome: String, acao: String, clique: () -> Unit) {
        val linha = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(6), 0, dp(6))
        }
        linha.addView(texto((if (ok) "✅  " else "⚠️  ") + nome, 16f, ESCURO), LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        if (!ok) {
            val b = botao(acao, VERDE, ESCURO)
            b.setOnClickListener { clique() }
            linha.addView(b, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(44)))
        }
        pai.addView(linha)
    }
}
