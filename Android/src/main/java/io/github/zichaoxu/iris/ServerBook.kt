package io.github.zichaoxu.iris

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class Server(val address: String, val user: String) {
    val id get() = "$address\u0000$user"
}

/** History is committed only after a successful connection. No credentials enter saved view state. */
class ServerBook(context: Context) {
    private val data = context.getSharedPreferences("servers", Context.MODE_PRIVATE)
    private val transient = mutableMapOf<Server, String>()
    private val alias = "Iris.WebDAV"
    private val key: SecretKey by lazy {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        store.getKey(alias, null) as? SecretKey ?: KeyGenerator.getInstance("AES", "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
        }
    }
    private val records = linkedMapOf<Server, String>()
    val history get() = records.keys.toList().asReversed()
    init {
        val entries = JSONArray(data.getString("history", "[]"))
        for (i in 0 until entries.length()) {
            val row = entries.getJSONObject(i)
            records[Server(row.getString("url"), row.getString("user"))] = row.optString("sealed")
        }
    }
    fun remembered(server: Server) = !records[server].isNullOrBlank()
    fun secret(server: Server): String? {
        transient[server]?.let { return it }
        val sealed = records[server]?.takeIf { it.isNotEmpty() } ?: return null
        return runCatching {
            val parts = sealed.split('.').map { Base64.decode(it, Base64.NO_WRAP) }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, parts[0]))
            cipher.updateAAD(server.id.toByteArray())
            cipher.doFinal(parts[1]).decodeToString()
        }.getOrNull()
    }
    fun save(server: Server, password: String, remember: Boolean) {
        val sealed = if (!remember || password.isEmpty()) "" else {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            cipher.updateAAD(server.id.toByteArray())
            listOf(cipher.iv, cipher.doFinal(password.toByteArray())).joinToString(".") {
                Base64.encodeToString(it, Base64.NO_WRAP)
            }
        }
        update(server, sealed)
        if (remember) transient.remove(server) else transient[server] = password
    }
    fun forget(server: Server) {
        update(server, null)
        transient.remove(server)
    }
    private fun update(server: Server, sealed: String?) {
        val next = LinkedHashMap(records)
        next.remove(server)
        if (sealed != null) next[server] = sealed
        val array = JSONArray()
        next.forEach { (s, value) ->
            array.put(JSONObject().put("url", s.address).put("user", s.user).put("sealed", value))
        }
        check(data.edit().putString("history", array.toString()).commit())
        records.clear()
        records.putAll(next)
    }
}
