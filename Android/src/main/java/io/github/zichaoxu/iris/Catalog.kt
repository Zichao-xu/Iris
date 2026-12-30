package io.github.zichaoxu.iris

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import org.tukaani.xz.XZInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.TimeUnit

// Seikou's SubtitleStore and IrisCore/DiscSubtitles.swift use the same 5 MiB limit.
private const val MAX_CAPTION = 5 * 1024 * 1024
val Entry.subtitle get() = !directory && name.substringAfterLast('.').lowercase() in setOf("ass","ssa","srt")
private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
private fun String.digest(name: String) = MessageDigest.getInstance(name).digest(toByteArray()).hex()
data class Identity(val key: String, val title: String? = null, val clips: List<Entry> = emptyList()) {
    companion object {
        // Seikou indexes subtitles by little-endian sizes and display titles by the Python list representation.
        fun read(source: Source, item: Entry): Identity {
            val fallback = Identity(listOf(source.identity, item.id, item.size.toString()).joinToString("\u0000").digest("SHA-256"))
            if (!item.directory) return fallback
            return runCatching {
                val clips = source.list(source.child(source.child(item, "BDMV"), "STREAM"))
                    .filter { !it.directory && it.name.endsWith(".m2ts", true) }.sortedBy { it.name.uppercase() }
                if (clips.isEmpty() || clips.any { it.size <= 0 } ||
                    clips.distinctBy { it.name.uppercase() }.size != clips.size) return fallback
                val sizes = MessageDigest.getInstance("MD5")
                for (clip in clips) sizes.update(ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(clip.size).array())
                val title = if (clips.all { Regex("[0-9]{5}\\.m2ts").matches(it.name) }) {
                    clips.joinToString(", ", "[", "]") { "('" + it.name + "', " + it.size + ")" }
                        .digest("SHA-1").take(16) + ".title"
                } else null
                Identity("f." + sizes.digest().hex().uppercase(), title, clips)
            }.getOrDefault(fallback)
        }
    }
}
fun Source.child(parent: Entry, name: String) = list(parent).first { it.name.equals(name, true) && it.directory }
fun InputStream.limited(): ByteArray {
    val out = ByteArrayOutputStream()
    val block = ByteArray(DEFAULT_BUFFER_SIZE)
    while (true) {
        val n = read(block)
        if (n < 0) return out.toByteArray()
        require(n <= MAX_CAPTION - out.size())
        out.write(block,0,n)
    }
}
fun Source.bytes(item: Entry) = open(item).use { file ->
    require(file.size in 1..MAX_CAPTION.toLong())
    val target = ByteBuffer.allocate(file.size.toInt())
    while (target.hasRemaining()) check(file.read(target.position().toLong(), target) > 0)
    target.array()
}

data class Choice(val entry: Entry, val title: String, val language: String, val start: Long, val alternate: Boolean) {
    val commentary get() = alternate && ("副音轨" in title || "评论" in title)
}
data class Catalog(val title: String?, val choices: List<Choice>) {
    val main get() = listOf("zh-Hans","zh-Hant").firstNotNullOfOrNull { lang ->
        choices.singleOrNull { !it.alternate && it.language == lang }
    }
    companion object {
        fun read(source: Source, id: Identity, playlist: Int, chapters: LongArray): Catalog {
            val folder = source.child(source.root, ".iris-subtitles")
            val root = source.list(folder)
            val title = root.firstOrNull { it.name == id.title }?.let {
                runCatching { source.bytes(it).decodeToString().trim().takeIf { s -> s.isNotBlank() && s.none(Char::isISOControl) } }.getOrNull()
            }
            val entries = root.firstOrNull { it.directory && it.name == id.key }?.let { source.list(it) }.orEmpty()
            val choices = entries.mapNotNull { entry ->
                val p = entry.name.split('.')
                if (!entry.subtitle || entry.size !in 1..MAX_CAPTION.toLong() || p.size !in listOf(5,7) ||
                    p[0] != String.format(Locale.US,"%05d",playlist) || p[1] !in listOf("zh-Hans", "zh-Hant")) return@mapNotNull null
                val chapter = p[2].toIntOrNull()?.let { chapters.getOrNull(it) } ?: return@mapNotNull null
                val offset = p[3].toIntOrNull() ?: return@mapNotNull null
                Choice(entry, if (p.size == 7) p[5] else "正片字幕",p[1],chapter + offset,p.size == 7)
            }.sortedBy { it.title }
            return Catalog(title, choices)
        }
    }
}

data class CaptionFile(val name: String, val text: String, val start: Long = 0) {
    fun save(context: Context, key: String) {
        val file = android.util.AtomicFile(location(context,key))
        val output = file.startWrite()
        try {
            output.write(JSONObject().put("name",name).put("text",text).toString().toByteArray())
            file.finishWrite(output)
        } catch (e: Exception) { file.failWrite(output); throw e }
    }
    companion object {
        fun location(c: Context,key: String) = File(c.filesDir, "subtitle-$key.json")
        fun saved(c: Context,key: String): CaptionFile? = runCatching {
            val data = JSONObject(android.util.AtomicFile(location(c,key)).readFully().decodeToString())
            CaptionFile(data.getString("name"),data.getString("text"))
        }.getOrNull()
        fun local(c: Context, uri: Uri): CaptionFile {
            val name = c.contentResolver.query(uri,arrayOf(OpenableColumns.DISPLAY_NAME),null,null,null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            } ?: error("name")
            return decode(name,c.contentResolver.openInputStream(uri)!!.use { it.limited() })
        }
        fun decode(name: String, bytes: ByteArray, start: Long = 0): CaptionFile {
            require(bytes.size in 1..MAX_CAPTION)
            val text = when {
                bytes.size >= 4 && ByteBuffer.wrap(bytes).int in listOf(0x0000feff,0xfffe0000.toInt()) -> String(bytes,charset("UTF-32"))
                bytes.size >= 2 && ByteBuffer.wrap(bytes).short.toInt() in listOf(-2,-257) -> String(bytes,Charsets.UTF_16)
                else -> runCatching { bytes.decodeToString(throwOnInvalidSequence = true) }
                    .getOrElse { String(bytes,charset("GB18030")) }
            }.trimStart('\uFEFF').replace("\r\n","\n").replace('\r','\n')
            require('\u0000' !in text && '\uFFFD' !in text)
            val ass = when (name.substringAfterLast('.').lowercase()) {
                "ass","ssa" -> text
                "srt" -> convertSrt(text)
                else -> error("format")
            }
            require("[Events]" in ass && "Dialogue:" in ass)
            return CaptionFile(name,ass,start)
        }
        private fun convertSrt(text: String) = buildString {
            appendLine("[Script Info]\nScriptType: v4.00+\nPlayResX: 1280\nPlayResY: 720\nScaledBorderAndShadow: yes")
            appendLine("[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding")
            appendLine("Style: Default,Noto Sans SC,38,&H00FFFFFF,&H00FFFFFF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,2,0,2,40,40,24,1")
            appendLine("[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text")
            val stamp = "(\\d+:\\d{2}:\\d{2})[,.](\\d\\d)\\d?"
            val pattern = Regex(stamp + "\\s*-->\\s*" + stamp)
            for (block in text.trim().split(Regex("\n[ \t]*\n"))) {
                val line = pattern.find(block) ?: continue
                val (a,b,c,d) = line.destructured
                val body = block.substring(line.range.last+1).substringAfter('\n',"").trim()
                    .replace(Regex("<[^>]+>"),"").replace("{","｛").replace("}","｝").replace("\n","\\N")
                if (body.isNotEmpty()) appendLine("Dialogue: 0,$a.$b,$c.$d,Default,,0,0,0,,$body")
            }
        }
    }
}

/** No NAS credentials or automatic queries. Same explicit subtitle-only endpoint as iOS. */
object SubtitleFeed {
    data class Hit(val name: String, val id: Int, val attachment: String? = null)
    private val http = OkHttpClient.Builder().followRedirects(false).callTimeout(30, TimeUnit.SECONDS).build()
    private fun get(url: String): ByteArray {
        val parsed = url.toHttpUrl()
        require(parsed.isHttps && parsed.port == 443 && parsed.username.isEmpty() && parsed.password.isEmpty() &&
            parsed.host in setOf("feed.animetosho.net","storage.animetosho.net"))
        return http.newCall(Request.Builder().url(parsed).build()).execute().use {
            require(it.code == 200)
            it.body!!.byteStream().limited()
        }
    }
    fun search(query: String): List<Hit> {
        val url = "https://feed.animetosho.net/json".toHttpUrl().newBuilder().addQueryParameter("q",query).build()
        val data = JSONArray(get(url.toString()).decodeToString())
        return List(data.length()) { data.getJSONObject(it).run { Hit(getString("title"),getInt("id")) } }
    }
    fun captions(id: Int): List<Hit> = buildList {
        val files = JSONObject(get("https://feed.animetosho.net/json?show=torrent&id=$id").decodeToString())
            .optJSONArray("files") ?: return@buildList
        for (i in 0 until files.length()) {
            val file = files.getJSONObject(i)
            val attachments = file.optJSONArray("attachments") ?: continue
            for (j in 0 until attachments.length()) {
                val a = attachments.getJSONObject(j)
                if (a.optString("type") != "subtitle") continue
                val info = a.optJSONObject("info") ?: continue
                val format = info.optString("format").lowercase()
                if (format !in listOf("srt","ass","ssa")) continue
                val url = runCatching { a.getString("url").toHttpUrl() }.getOrNull() ?: continue
                if (url.host != "storage.animetosho.net" || !url.encodedPath.startsWith("/attachments/") ||
                    !url.encodedPath.endsWith(".xz")) continue
                val language = info.optString("language","未标记语言")
                add(Hit(file.getString("filename") + " · $language.$format",a.getInt("id"),url.toString()))
            }
        }
    }
    fun download(hit: Hit): CaptionFile {
        val input = get(requireNotNull(hit.attachment)).inputStream()
        return CaptionFile.decode(hit.name, XZInputStream(input, (Runtime.getRuntime().maxMemory()/4096).toInt()).use { it.limited() })
    }
}
