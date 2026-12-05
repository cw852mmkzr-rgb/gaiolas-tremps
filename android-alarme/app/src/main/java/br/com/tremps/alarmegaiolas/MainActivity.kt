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
        raiz.addView(card)

        // Checklist: o que precisa estar liberado para tocar com a tela bloqueada
        val lista = cartao()
        lista.addView(texto("Para tocar com a tela bloqueada", 17f, ESCURO, true).apply { setPadding(0, 0, 0, dp(8)) })
        item(lista, notificacoesOk(), "Notificações", "Permitir") { pedirNotificacoes() }
        item(lista, telaCheiaOk(), "Alarme em tela cheia", "Liberar") { abrirTelaCheia() }
        item(lista, bateriaOk(), "Bateria sem restrição", "Liberar") { pedirBateria() }
        lista.addView(texto("Deixe o celular no carregador durante o turno. Em Xiaomi/Redmi, também: Configurações › Apps › Alarme Gaiolas › Início automático = ligado.", 13f, CINZA).apply { setPadding(0, dp(8), 0, 0) })
        raiz.addView(lista)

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
