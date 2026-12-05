package br.com.tremps.alarmegaiolas

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Celular ligou de novo (ou o app foi atualizado): volta a vigiar sozinho. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (Prefs(context).pareado()) {
            try { AlarmeService.iniciar(context) } catch (_: Exception) { }
        }
    }
}
