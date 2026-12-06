package br.com.tremps.alarmegaiolas

import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Conversa com o banco (Supabase) do Gestão Gaiolas NFC.
 * Usa só a chave PÚBLICA (a mesma do site) + o token do pareamento do aparelho.
 */
object Api {
    private const val BASE = "https://pbxdedltrnnsfihissuq.supabase.co"
    private const val CHAVE_PUBLICA = "sb_publishable_GsGJt86tb_ieElxwsI53RA_dcoFLaZV"

    class ErroApi(msg: String, val semRede: Boolean = false) : Exception(msg)

    private fun rpc(nome: String, corpo: JSONObject): String {
        val con = URL("$BASE/rest/v1/rpc/$nome").openConnection() as HttpURLConnection
        try {
            con.requestMethod = "POST"
            con.connectTimeout = 10_000
            con.readTimeout = 15_000
            con.doOutput = true
            con.setRequestProperty("apikey", CHAVE_PUBLICA)
            con.setRequestProperty("Content-Type", "application/json")
            con.outputStream.use { it.write(corpo.toString().toByteArray(Charsets.UTF_8)) }
            val codigo = con.responseCode
            val fluxo = if (codigo in 200..299) con.inputStream else con.errorStream
            val texto = fluxo?.bufferedReader(Charsets.UTF_8)?.use { it.readText() } ?: ""
            if (codigo !in 200..299) {
                val msg = try { JSONObject(texto).optString("message", "Erro $codigo") } catch (e: Exception) { "Erro $codigo" }
                throw ErroApi(msg)
            }
            return texto
        } catch (e: ErroApi) {
            throw e
        } catch (e: Exception) {
            throw ErroApi("Sem conexão com o servidor.", true)
        } finally {
            con.disconnect()
        }
    }

    /** Código do Admin › Celulares → { token, setor, apelido } */
    fun parear(codigo: String): JSONObject =
        // p_app = true: o banco recusa o Retrabalho ("O Retrabalho não tem alarme.") antes de gastar o código
        JSONObject(rpc("gaiola_ativar_dispositivo", JSONObject().put("p_codigo", codigo).put("p_app", true)))

    /** { setor, apelido, alarmes: [ {id, tipo, titulo, mensagem, gaiola, lote, toques, ...} ] } */
    fun alarmes(token: String): JSONObject =
        JSONObject(rpc("gaiola_app_alarmes", JSONObject().put("p_token", token)))

    /** "Recebido": para o alarme no setor inteiro e registra este aparelho */
    fun visto(token: String, id: Long) {
        rpc("gaiola_app_alarme_visto", JSONObject().put("p_token", token).put("p_id", id))
    }

    /** O aparelho deixou de valer (excluído, bloqueado ou pareamento apagado) */
    fun pareamentoPerdido(msg: String?): Boolean =
        msg != null && (msg.contains("não está pareado", true) || msg.contains("BLOQUEADO"))
}
