package br.com.tremps.alarmegaiolas

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.media.ToneGenerator
import android.os.Build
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

    @Synchronized
    fun tocar(ctx: Context) {
        if (player != null || tom != null) return
        val am = ctx.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        try {
            volumeAntes = am.getStreamVolume(AudioManager.STREAM_ALARM)
            am.setStreamVolume(AudioManager.STREAM_ALARM, am.getStreamMaxVolume(AudioManager.STREAM_ALARM), 0)
        } catch (_: Exception) { }

        val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        try {
            player = MediaPlayer().apply {
                setAudioAttributes(atributos)
                setDataSource(ctx, uri)
                isLooping = true
                prepare()
                start()
            }
        } catch (_: Exception) {
            player = null
            // Celular sem som de alarme configurado: bipe de emergência no canal de alarme
            try {
                tom = ToneGenerator(AudioManager.STREAM_ALARM, 100).apply {
                    startTone(ToneGenerator.TONE_CDMA_EMERGENCY_RINGBACK)
                }
            } catch (_: Exception) { }
        }
        vibrador(ctx)?.vibrate(
            VibrationEffect.createWaveform(longArrayOf(0, 900, 400, 900, 400, 1500, 700), 0),
            atributos
        )
    }

    @Synchronized
    fun parar(ctx: Context) {
        player?.let { try { it.stop() } catch (_: Exception) { }; it.release() }
        player = null
        tom?.let { try { it.stopTone() } catch (_: Exception) { }; it.release() }
        tom = null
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
