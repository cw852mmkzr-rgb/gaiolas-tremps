package br.com.tremps.alarmegaiolas

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.media.ToneGenerator
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager

/**
 * Som de DESPERTADOR: canal de alarme (toca mesmo no silencioso), volume no máximo
 * enquanto toca (volta ao que era depois) e vibração contínua.
 */
object Som {
    private var player: MediaPlayer? = null
    private var tom: ToneGenerator? = null
    private var volumeAntes = -1
    private val atributos: AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ALARM)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
        .build()

    private fun raw(ctx: Context, id: Int): Uri = Uri.parse("android.resource://${ctx.packageName}/$id")

    /** Som escolhido no app: Sirene (padrão), Bipe ou um som do celular. */
    fun uriEscolhido(ctx: Context): Uri {
        val s = Prefs(ctx).som
        return when {
            s == "bipe" -> raw(ctx, R.raw.bipe)
            s.startsWith("uri:") -> Uri.parse(s.removePrefix("uri:"))
            else -> raw(ctx, R.raw.sirene)
        }
    }

    private fun novoPlayer(ctx: Context, uri: Uri): MediaPlayer = MediaPlayer().apply {
        setAudioAttributes(atributos)
        setDataSource(ctx, uri)
        isLooping = true
        prepare()
        start()
    }

    private val ui = Handler(Looper.getMainLooper())
    private var previaTocando = false

    /** "Ouvir": toca 4 s do som escolhido (sem vibrar). Não toca se um alarme de verdade estiver tocando. */
    @Synchronized
    fun previa(ctx: Context) {
        if (player != null || tom != null) return
        previaTocando = true
        tocar(ctx, vibrar = false)
        ui.postDelayed({ if (previaTocando) { previaTocando = false; parar(ctx) } }, 4000)
    }

    @Synchronized
    fun tocar(ctx: Context, vibrar: Boolean = true) {
        if (player != null || tom != null) {
            if (!previaTocando) return
            previaTocando = false        // alarme de verdade chegou durante o "Ouvir": troca para ele
            pararSom()
        }
        val am = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        try {
            if (volumeAntes < 0) volumeAntes = am.getStreamVolume(AudioManager.STREAM_ALARM)
            am.setStreamVolume(AudioManager.STREAM_ALARM, am.getStreamMaxVolume(AudioManager.STREAM_ALARM), 0)
        } catch (_: Exception) { }

        // Escolhido -> se falhar (som do celular apagado), Sirene do app -> bipe de emergência
        player = try { novoPlayer(ctx, uriEscolhido(ctx)) } catch (_: Exception) {
            try { novoPlayer(ctx, raw(ctx, R.raw.sirene)) } catch (_: Exception) { null }
        }
        if (player == null) {
            try {
                tom = ToneGenerator(AudioManager.STREAM_ALARM, 100).apply {
                    startTone(ToneGenerator.TONE_CDMA_EMERGENCY_RINGBACK)
                }
            } catch (_: Exception) { }
        }
        if (vibrar) vibrador(ctx)?.vibrate(
            VibrationEffect.createWaveform(longArrayOf(0, 900, 400, 900, 400, 1500, 700), 0),
            atributos
        )
    }

    private fun pararSom() {
        player?.let { try { it.stop() } catch (_: Exception) { }; it.release() }
        player = null
        tom?.let { try { it.stopTone() } catch (_: Exception) { }; it.release() }
        tom = null
    }

    @Synchronized
    fun parar(ctx: Context) {
        previaTocando = false
        pararSom()
        vibrador(ctx)?.cancel()
        if (volumeAntes >= 0) {
            try {
                (ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager)
                    .setStreamVolume(AudioManager.STREAM_ALARM, volumeAntes, 0)
            } catch (_: Exception) { }
            volumeAntes = -1
        }
    }

    @Suppress("DEPRECATION")
    private fun vibrador(ctx: Context): Vibrator? =
        if (Build.VERSION.SDK_INT >= 31) (ctx.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
        else ctx.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
}
