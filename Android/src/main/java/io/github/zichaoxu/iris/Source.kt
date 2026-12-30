package io.github.zichaoxu.iris

import android.content.ContentResolver
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.util.Xml
import okhttp3.Credentials
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.xmlpull.v1.XmlPullParser
import java.io.Closeable
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.TimeUnit

data class Entry(val name: String, val id: String, val directory: Boolean, val size: Long = -1) {
    val video get() = !directory && name.substringAfterLast('.').lowercase() in setOf("ts", "mts", "m2ts")
}

interface Source {
    val root: Entry
    fun list(folder: Entry): List<Entry>
    fun open(item: Entry): SourceFile
    fun cancel() {}
}

abstract class SourceFile(val size: Long) : Closeable {
    // This buffer belongs to the caller and is valid only during this call.
    abstract fun read(offset: Long, buffer: ByteBuffer): Int
}

class Local(private val resolver: ContentResolver, private val tree: Uri) : Source {
    override val root = Entry("本机文件夹", DocumentsContract.getTreeDocumentId(tree), true)
    override fun list(folder: Entry): List<Entry> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, folder.id)
        val columns = arrayOf(Document.COLUMN_DISPLAY_NAME, Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE)
        return resolver.query(uri, columns, null, null, null)?.use { cursor ->
            buildList {
                while (cursor.moveToNext()) {
                    add(Entry(cursor.getString(0) ?: continue, cursor.getString(1),
                        cursor.getString(2) == Document.MIME_TYPE_DIR,
                        if (cursor.isNull(3)) -1 else cursor.getLong(3)))
                }
            }
        } ?: throw IOException()
    }

    override fun open(item: Entry): SourceFile {
        val uri = DocumentsContract.buildDocumentUriUsingTree(tree, item.id)
        val fd = resolver.openFileDescriptor(uri, "r") ?: throw IOException()
        val input = ParcelFileDescriptor.AutoCloseInputStream(fd)
        return object : SourceFile(if (item.size >= 0) item.size else fd.statSize) {
            override fun read(offset: Long, buffer: ByteBuffer) =
                input.channel.read(buffer, offset).coerceAtLeast(0)
            override fun close() = input.close()
        }
    }
}

class SourceError(val description: String) : IOException()

class WebDav(address: String, user: String, password: String) : Source {
    private val base = (if ("://" in address) address else "https://$address").trimEnd('/').plus("/").toHttpUrl()
    init {
        require(base.username.isEmpty() && base.password.isEmpty() && base.query == null && base.fragment == null)
    }
    val cleartext get() = !base.isHttps
    override val root = Entry(base.host, base.toString(), true)
    private val authorization = if (user.isEmpty()) null else Credentials.basic(user, password, Charsets.UTF_8)
    // Match the mobile client's request timeout. Never forward credentials on redirects.
    private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .connectTimeout(20, TimeUnit.SECONDS).readTimeout(20, TimeUnit.SECONDS).build()

    override fun cancel() = client.dispatcher.cancelAll()

    private fun request(item: Entry): Request.Builder = Request.Builder().url(item.id).apply {
        if (authorization != null) header("Authorization", authorization)
    }

    override fun list(folder: Entry): List<Entry> {
        val xml = """<propfind xmlns="DAV:"><prop><resourcetype/><getcontentlength/></prop></propfind>"""
        val request = request(folder).header("Depth", "1")
            .method("PROPFIND", xml.toRequestBody("application/xml".toMediaType())).build()
        client.newCall(request).execute().use { response ->
            when (response.code) {
                207 -> Unit
                401, 403 -> throw SourceError("无法访问，请检查用户名、密码和读取权限")
                404 -> throw SourceError("找不到文件夹，请检查地址")
                else -> throw SourceError("请填写 WebDAV 最终地址，包括端口和共享路径")
            }
            val parser = Xml.newPullParser()
            parser.setInput(response.body!!.byteStream(), null)
            val parent = request.url.pathSegments.dropLast(1)
            val entries = mutableListOf<Entry>()
            var href = ""
            var directory = false
            var size = -1L
            while (parser.next() != XmlPullParser.END_DOCUMENT) {
                if (parser.eventType == XmlPullParser.START_TAG) when (parser.name) {
                    "response" -> { href = ""; directory = false; size = -1 }
                    "href" -> if (href.isEmpty()) href = parser.nextText().trim()
                    "collection" -> directory = true
                    "getcontentlength" -> size = parser.nextText().trim().toLongOrNull() ?: -1
                }
                if (parser.eventType != XmlPullParser.END_TAG || parser.name != "response") continue
                val parts = request.url.resolve(href)?.pathSegments?.dropLastWhile { it.isEmpty() } ?: continue
                if (parts.size != parent.size + 1 || parts.dropLast(1) != parent) continue
                val name = parts.last()
                if (name.any { it == '/' || it.isISOControl() }) continue
                // Even when the server returns absolute hrefs, only use the child's name.
                val child = request.url.newBuilder().addPathSegment(name)
                if (directory) child.addPathSegment("")
                entries.add(Entry(name, child.build().toString(), directory, size))
            }
            return entries
        }
    }

    private fun range(item: Entry, offset: Long): Response {
        val request = request(item).header("Range", "bytes=$offset-").header("Accept-Encoding", "identity").build()
        val response = client.newCall(request).execute()
        if (response.code == 206 && response.header("Content-Range")?.startsWith("bytes $offset-") == true)
            return response
        if (offset == 0L && response.code == 200) return response
        response.close()
        throw SourceError("无法定位视频，请确认服务器支持分段读取")
    }

    override fun open(item: Entry): SourceFile {
        val first = if (item.size < 0) range(item, 0) else null
        val length = first?.header("Content-Range")?.substringAfterLast('/')?.toLongOrNull()
            ?: first?.body?.contentLength() ?: item.size
        if (length < 0) { first?.close(); throw IOException() }
        return object : SourceFile(length) {
            private var stream = first
            private var next = 0L
            override fun read(offset: Long, buffer: ByteBuffer): Int {
                if (offset >= size) return 0
                if (offset != next || stream == null) {
                    close()
                    stream = range(item, offset)
                    next = offset
                }
                val n = stream!!.body!!.source().read(buffer)
                if (n <= 0) throw SourceError("视频读取中断，请重新打开")
                next += n
                return n
            }
            override fun close() {
                stream?.close()
                stream = null
            }
        }
    }
}
