package br.com.tremps.alarmegaiolas

import android.content.Context

/** O que o app guarda no aparelho: o pareamento e o estado da última verificação. */
class Prefs(ctx: Context) {
    private val sp = ctx.getSharedPreferences("alarme", Context.MODE_PRIVATE)

    var token: String?
        get() = sp.getString("token", null)
        set(v) = sp.edit().putString("token", v).apply()
    var setor: String?
        get() = sp.getString("setor", null)
        set(v) = sp.edit().putString("setor", v).apply()
    var apelido: String?
        get() = sp.getString("apelido", null)
        set(v) = sp.edit().putString("apelido", v).apply()
    var ultimaVerificacao: Long
        get() = sp.getLong("ultima", 0L)
        set(v) = sp.edit().putLong("ultima", v).apply()
    var ultimoErro: String?
        get() = sp.getString("erro", null)
        set(v) = sp.edit().putString("erro", v).apply()
    /** "sirene" (padrão), "bipe" ou "uri:<som do celular>" — fica guardado mesmo se desparear */
    var som: String
        get() = sp.getString("som", null) ?: "sirene"
        set(v) = sp.edit().putString("som", v).apply()
    var nomeSom: String?
        get() = sp.getString("nome_som", null)
        set(v) = sp.edit().putString("nome_som", v).apply()

    fun pareado(): Boolean = !token.isNullOrEmpty()
    fun limpar() {
        val s = som; val n = nomeSom
        sp.edit().clear().putString("som", s).putString("nome_som", n).apply()   // a escolha do som continua
    }

    companion object {
        fun nomeSetor(s: String?): String = when (s) {
            "producao" -> "Produção"
            "esmaltacao" -> "Esmaltação"
            "expedicao" -> "Expedição"
            else -> s ?: ""
        }
    }
}
