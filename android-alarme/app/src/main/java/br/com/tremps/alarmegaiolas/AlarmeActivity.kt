package br.com.tremps.alarmegaiolas

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.TypedValue
import android.view.Gravity
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/** Tela cheia vermelha por cima do bloqueio, com o botão RECEBIDO. */
class AlarmeActivity : Activity() {

    companion object {
        @Volatile private var atual: AlarmeActivity? = null
        fun aberta(): Boolean = atual != null
        fun fechar() {
            atual?.let { a -> a.runOnUiThread { a.finish() } }
        }
    }

    private val ui = Handler(Looper.getMainLooper())
    private lateinit var tela: LinearLayout
    private lateinit var tTitulo: TextView
    private lateinit var tMsg: TextView
    private lateinit var tStatus: TextView
    private lateinit var bVi: Button
    private var piscaClaro = false
    private val pisca = object : Runnable {
        override fun run() {
            piscaClaro = !piscaClaro
            tela.setBackgroundColor(if (piscaClaro) Color.parseColor("#DC2626") else Color.parseColor("#991B1B"))
            ui.postDelayed(this, 600)
        }
    }

    private fun dp(v: Int) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        atual = this
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        tela = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(24), dp(24), dp(24), dp(24))
            setBackgroundColor(Color.parseColor("#B91C1C"))
        }
        val sino = TextView(this).apply {
            text = "!"
            setTextColor(Color.parseColor("#B91C1C"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 56f)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(Color.WHITE) }
        }
        tela.addView(sino, LinearLayout.LayoutParams(dp(110), dp(110)).apply { bottomMargin = dp(18) })
        tTitulo = TextView(this).apply {
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 30f)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
        }
        tela.addView(tTitulo)
        tMsg = TextView(this).apply {
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 19f)
            gravity = Gravity.CENTER
            setPadding(0, dp(12), 0, dp(28))
        }
        tela.addView(tMsg)
        bVi = Button(this).apply {
            text = "RECEBIDO"
            setTextColor(Color.parseColor("#7F1D1D"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 30f)
            typeface = Typeface.DEFAULT_BOLD
            background = GradientDrawable().apply { cornerRadius = dp(18).toFloat(); setColor(Color.WHITE) }
            setOnClickListener { tocouVi() }
        }
        tela.addView(bVi, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(120)))
        tStatus = TextView(this).apply {
            setTextColor(Color.parseColor("#FECACA"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            gravity = Gravity.CENTER
            setPadding(0, dp(14), 0, 0)
            text = "Toque em RECEBIDO para parar o alarme em todos os celulares do setor."
        }
        tela.addView(tStatus)
        setContentView(tela)
        mostrar(intent)
        ui.post(pisca)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        mostrar(intent)
    }

    private fun mostrar(i: Intent) {
        val gaiola = i.getStringExtra("gaiola").orEmpty()
        tTitulo.text = (i.getStringExtra("titulo") ?: "Alarme") + if (gaiola.isNotEmpty() && gaiola != "TESTE") "\n$gaiola" else ""
        tMsg.text = i.getStringExtra("mensagem").orEmpty()
        bVi.isEnabled = true
        bVi.text = "RECEBIDO"
    }

    private fun tocouVi() {
        val id = intent.getLongExtra("id", 0L)
        if (id == AlarmeService.ID_TESTE) {
            AlarmeService.instancia?.vistoAqui(id) ?: Som.parar(this)
            finish()
            return
        }
        val token = Prefs(this).token
        if (token == null) { Som.parar(this); finish(); return }
        bVi.isEnabled = false
        bVi.text = "Registrando…"
        Thread {
            try {
                Api.visto(token, id)
                runOnUiThread {
                    AlarmeService.instancia?.vistoAqui(id) ?: Som.parar(this)
                    finish()
                }
            } catch (e: Exception) {
                runOnUiThread {
                    tStatus.text = (e.message ?: "Erro") + " — toque em RECEBIDO de novo."
                    bVi.isEnabled = true
                    bVi.text = "RECEBIDO"
                }
            }
        }.start()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        // voltar não fecha o alarme: só o RECEBIDO
    }

    override fun onDestroy() {
        ui.removeCallbacks(pisca)
        if (atual === this) atual = null
        super.onDestroy()
    }
}
