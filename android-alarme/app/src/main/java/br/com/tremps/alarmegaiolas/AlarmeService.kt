package br.com.tremps.alarmegaiolas

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Fica rodando em primeiro plano (ícone fixo "Vigiando alarmes") e, a cada 20 s, pergunta ao
 * banco se há alarme para o setor deste aparelho. Se houver: som de despertador + tela cheia
 * por cima do bloqueio, até alguém tocar em "Recebido" (aqui ou em qualquer aparelho do setor).
 */
class AlarmeService : Service() {

    companion object {
        const val CANAL_VIGIA = "vigia"
        const val CANAL_ALARME = "alarme_v1"
        const val ID_VIGIA = 1
        const val ID_ALARME = 2
        const val ACAO_TESTE = "br.com.tremps.alarmegaiolas.TESTE"
        const val ID_TESTE = -1L
        private const val INTERVALO_MS = 20_000L
        private const val INTERVALO_TOCANDO_MS = 5_000L

        @Volatile var instancia: AlarmeService? = null
        @Volatile var tocandoId: Long? = null

        fun iniciar(ctx: Context, acao: String? = null) {
            val i = Intent(ctx, AlarmeService::class.java).setAction(acao)
            ctx.startForegroundService(i)
        }

        fun parar(ctx: Context) {
            ctx.stopService(Intent(ctx, AlarmeService::class.java))
        }
    }

    @Volatile private var ativo = false
    private var thread: Thread? = null
    private var trava: PowerManager.WakeLock? = null
    private var travaTela: PowerManager.WakeLock? = null
    private val vistosAqui = mutableSetOf<Long>()   // "Recebido" tocado aqui, esperando o banco confirmar
    private val principal = Handler(Looper.getMainLooper())

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instancia = this
        criarCanais()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val p = Prefs(this)
        primeiroPlano(p)
        if (!p.pareado()) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (trava == null) {
            trava = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "AlarmeGaiolas:vigia")
                .apply { setReferenceCounted(false); acquire() }
        }
        if (intent?.action == ACAO_TESTE) {
            // dá 10 s para bloquear a tela antes de tocar
            principal.postDelayed({
                disparar(ID_TESTE, "Teste de alarme",
                    "Se está tocando assim com a tela bloqueada, o alarme está funcionando. Toque em RECEBIDO para parar.", "TESTE")
            }, 10_000)
        }
        if (thread == null) {
            ativo = true
            thread = Thread({ laco() }, "vigia-alarmes").apply { isDaemon = true; start() }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        ativo = false
        thread?.interrupt()
        thread = null
        pararAlarme()
        try { trava?.release() } catch (_: Exception) { }
        trava = null
        if (instancia === this) instancia = null
        super.onDestroy()
    }

    // ------------------------------------------------------------------ laço de verificação
    private fun laco() {
        while (ativo) {
            val p = Prefs(this)
            val token = p.token ?: break
            try {
                val r = Api.alarmes(token)
                p.ultimaVerificacao = System.currentTimeMillis()
                p.ultimoErro = null
                r.optString("apelido").takeIf { it.isNotEmpty() }?.let { p.apelido = it }
                val lista = r.getJSONArray("alarmes")
                val ids = HashSet<Long>()
                var ultimo: org.json.JSONObject? = null
                for (i in 0 until lista.length()) {
                    val a = lista.getJSONObject(i)
                    val id = a.getLong("id")
                    ids.add(id)
                    if (id !in vistosAqui) ultimo = a
                }
                synchronized(vistosAqui) { vistosAqui.retainAll(ids) }
                val tocando = tocandoId
                if (ultimo == null) {
                    // ninguém mais esperando (viram em outro aparelho, ou foi resolvido): para
                    if (tocando != null && tocando != ID_TESTE) principal.post { pararAlarme() }
                } else if (tocando == null) {
                    val a: org.json.JSONObject = ultimo
                    principal.post {
                        disparar(a.getLong("id"), a.optString("titulo", "Alarme"),
                            a.optString("mensagem", ""), a.optString("gaiola", ""))
                    }
                }
            } catch (e: Api.ErroApi) {
                p.ultimoErro = e.message
                if (Api.pareamentoPerdido(e.message)) {
                    // aparelho excluído/bloqueado no Admin: para de vigiar
                    p.ultimoErro = e.message
                    principal.post { atualizarVigia(Prefs(this)) }
                    ativo = false
                    break
                }
            } catch (_: Exception) {
                p.ultimoErro = "Erro ao ler os alarmes."
            }
            principal.post { atualizarVigia(Prefs(this)) }
            try {
                Thread.sleep(if (tocandoId != null) INTERVALO_TOCANDO_MS else INTERVALO_MS)
            } catch (_: InterruptedException) {
                break
            }
        }
    }

    // ------------------------------------------------------------------ alarme
    fun disparar(id: Long, titulo: String, mensagem: String, gaiola: String) {
        if (tocandoId != null) return
        tocandoId = id
        Som.tocar(this)
        acenderTela()
        val abrir = Intent(this, AlarmeActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            .putExtra("id", id)
            .putExtra("titulo", titulo)
            .putExtra("mensagem", mensagem)
            .putExtra("gaiola", gaiola)
        val pi = PendingIntent.getActivity(this, 7, abrir,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, CANAL_ALARME)
            .setSmallIcon(R.drawable.ic_stat)
            .setContentTitle(titulo)
            .setContentText(mensagem)
            .setStyle(Notification.BigTextStyle().bigText(mensagem))
            .setCategory(Notification.CATEGORY_ALARM)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setAutoCancel(false)
            .setContentIntent(pi)
            .setFullScreenIntent(pi, true)
            .build()
        nm().notify(ID_ALARME, n)
        // Abre a tela vermelha direto. Com "Sobrepor a outros apps" liberado o Android deixa abrir
        // mesmo em segundo plano; sem ela, vale a tela cheia da notificação (ou o aviso no topo).
        try { startActivity(abrir) } catch (_: Exception) { }
        principal.postDelayed({
            if (tocandoId == id && !AlarmeActivity.aberta()) try { startActivity(abrir) } catch (_: Exception) { }
        }, 1500)
    }

    /** Acende a tela à força (alguns celulares não acendem só com a notificação). */
    @Suppress("DEPRECATION")
    private fun acenderTela() {
        try {
            travaTela?.let { if (it.isHeld) it.release() }
            travaTela = (getSystemService(Context.POWER_SERVICE) as PowerManager).newWakeLock(
                PowerManager.FULL_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP or PowerManager.ON_AFTER_RELEASE,
                "AlarmeGaiolas:tela"
            ).apply { setReferenceCounted(false); acquire(10 * 60 * 1000L) }
        } catch (_: Exception) { }
    }

    fun pararAlarme() {
        Som.parar(this)
        try { travaTela?.let { if (it.isHeld) it.release() } } catch (_: Exception) { }
        travaTela = null
        nm().cancel(ID_ALARME)
        tocandoId = null
        AlarmeActivity.fechar()
    }

    /** "Recebido" confirmado pelo banco (ou teste): para aqui na hora, sem esperar a próxima verificação. */
    fun vistoAqui(id: Long) {
        if (id != ID_TESTE) synchronized(vistosAqui) { vistosAqui.add(id) }
        pararAlarme()
    }

    // ------------------------------------------------------------------ notificações
    private fun nm() = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun criarCanais() {
        val vigia = NotificationChannel(CANAL_VIGIA, "Vigiando alarmes", NotificationManager.IMPORTANCE_LOW).apply {
            description = "Aviso fixo enquanto o app está vigiando os alarmes do setor"
            setShowBadge(false)
        }
        val alarme = NotificationChannel(CANAL_ALARME, "Alarmes do setor", NotificationManager.IMPORTANCE_HIGH).apply {
            description = "Recusa da Esmaltação / falta na Expedição"
            setSound(null, null)          // o som é o de despertador, tocado pelo app
            enableVibration(false)        // a vibração também
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setBypassDnd(true)
        }
        nm().createNotificationChannel(vigia)
        nm().createNotificationChannel(alarme)
    }

    private fun textoVigia(p: Prefs): String {
        val erro = p.ultimoErro
        if (erro != null) return erro
        val t = p.ultimaVerificacao
        return if (t == 0L) "Conectando…"
        else "Tudo certo · conferido às " + SimpleDateFormat("HH:mm:ss", Locale("pt", "BR")).format(Date(t))
    }

    private fun notificacaoVigia(p: Prefs): Notification {
        val abrir = PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, CANAL_VIGIA)
            .setSmallIcon(R.drawable.ic_stat)
            .setContentTitle("Alarme ativo — " + (p.apelido ?: Prefs.nomeSetor(p.setor)))
            .setContentText(textoVigia(p))
            .setOngoing(true)
            .setContentIntent(abrir)
            .build()
    }

    private fun primeiroPlano(p: Prefs) {
        val n = notificacaoVigia(p)
        if (Build.VERSION.SDK_INT >= 34) startForeground(ID_VIGIA, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(ID_VIGIA, n)
    }

    private fun atualizarVigia(p: Prefs) {
        try { nm().notify(ID_VIGIA, notificacaoVigia(p)) } catch (_: Exception) { }
    }
}
