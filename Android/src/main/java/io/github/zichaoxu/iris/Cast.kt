package io.github.zichaoxu.iris

import android.util.Xml
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.xmlpull.v1.XmlPullParser
import java.io.Closeable
import java.net.*
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** One explicit LAN renderer, one temporary file URL. The TV never receives NAS credentials. */
class Cast(private val source: Source, private val item: Entry) : Closeable {
    private val http = OkHttpClient.Builder().followRedirects(false).callTimeout(8,TimeUnit.SECONDS).build()
    private val workers = Executors.newCachedThreadPool()
    private val clients = ConcurrentHashMap.newKeySet<Socket>()
    private val path = "/" + UUID.randomUUID() + "." + item.name.substringAfterLast('.')
    private val service = "urn:schemas-upnp-org:service:AVTransport:1"
    private lateinit var peer: InetAddress
    private lateinit var local: InetAddress
    private lateinit var control: HttpUrl
    @Volatile private var server: ServerSocket? = null
    @Volatile private var closed = false

    private fun allowed(url: HttpUrl): HttpUrl {
        require(url.scheme == "http" && url.host == peer.hostAddress && url.username.isEmpty() && url.password.isEmpty())
        return url
    }

    fun find(input: String): String {
        val direct = input.takeIf { it.startsWith("http://") }?.toHttpUrl()
        val host = direct?.host ?: input
        require(host.matches(Regex("""\d{1,3}(\.\d{1,3}){3}""")))
        peer = InetAddress.getByName(host)
        require(peer.hostAddress == host && (peer.isSiteLocalAddress || peer.isLinkLocalAddress))
        val url = DatagramSocket().use { socket ->
            socket.connect(peer,1900)
            local = socket.localAddress
            if (direct != null) return@use allowed(direct)
            socket.soTimeout = 5000
            val request = ("M-SEARCH * HTTP/1.1\r\nHOST: $host:1900\r\nMAN: \"ssdp:discover\"\r\n" +
                "MX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n").toByteArray()
            socket.send(DatagramPacket(request,request.size))
            val response = DatagramPacket(ByteArray(65535),65535)
            socket.receive(response)
            val lines = String(response.data,0,response.length).lineSequence()
            allowed(lines.first { it.startsWith("location:",true) }.substringAfter(':').trim().toHttpUrl())
        }
        return http.newCall(Request.Builder().url(url).build()).execute().use { response ->
            check(response.isSuccessful && !closed)
            val parser = Xml.newPullParser()
            parser.setInput(response.body!!.byteStream().limited().inputStream(),null)
            var name = host
            var type = ""
            var endpoint = ""
            while (parser.next() != XmlPullParser.END_DOCUMENT) {
                if (parser.eventType == XmlPullParser.START_TAG) when (parser.name) {
                    "friendlyName" -> if (name == host) name = parser.nextText().trim()
                    "service" -> { type = ""; endpoint = "" }
                    "serviceType" -> type = parser.nextText().trim()
                    "controlURL" -> endpoint = parser.nextText().trim()
                }
                if (parser.eventType == XmlPullParser.END_TAG && parser.name == "service" &&
                    type.startsWith(service.substringBeforeLast(':') + ":") && endpoint.isNotBlank()) {
                    control = allowed(requireNotNull(url.resolve(endpoint)))
                    break
                }
            }
            check(::control.isInitialized)
            name
        }
    }

    private fun send(action: String, args: String = "") {
        val xml = """<?xml version="1.0" encoding="utf-8"?>
            <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
            <s:Body><u:$action xmlns:u="$service"><InstanceID>0</InstanceID>$args</u:$action></s:Body></s:Envelope>"""
        val request = Request.Builder().url(control).header("SOAPAction","\"$service#$action\"")
            .post(xml.toRequestBody("text/xml; charset=utf-8".toMediaType())).build()
        http.newCall(request).execute().use { check(it.isSuccessful) }
    }

    fun play() {
        val listener = synchronized(this) {
            check(!closed && server == null)
            ServerSocket(0,0,local).also { server = it }
        }
        workers.execute {
            runCatching {
                while (!closed) {
                    val socket = listener.accept()
                    if (socket.inetAddress != peer || closed) { socket.close(); continue }
                    clients.add(socket)
                    workers.execute {
                        try { socket.use { runCatching { serve(it) } } } finally { clients.remove(socket) }
                    }
                }
            }
        }
        val uri = "http://" + local.hostAddress + ":" + listener.localPort + path
        try {
            send("SetAVTransportURI","<CurrentURI>$uri</CurrentURI><CurrentURIMetaData/>")
            check(!closed)
            send("Play","<Speed>1</Speed>")
        } catch (e: Exception) {
            close()
            throw e
        }
    }

    private fun serve(socket: Socket) {
        socket.soTimeout = 10000
        val reader = socket.getInputStream().buffered()
        val header = StringBuilder()
        // Same 16 KiB request header limit as the iOS relay.
        while (header.length < 16384 && !header.endsWith("\r\n\r\n")) {
            val n = reader.read()
            if (n == -1) return
            header.append(n.toChar())
        }
        if (!header.endsWith("\r\n\r\n") || closed) return
        val lines = header.lines()
        val parts = lines.first().split(' ')
        if (parts.size != 3 || parts[1] != path || parts[0] !in listOf("GET","HEAD")) return
        val out = socket.getOutputStream()
        source.open(item).use { file ->
            val n = file.size
            val range = lines.firstOrNull { it.startsWith("range:",true) }?.substringAfter(':')?.trim()
            val match = range?.let { Regex("""bytes=(\d*)-(\d*)""").matchEntire(it) }
            val start = match?.groupValues?.get(1)
            val end = match?.groupValues?.get(2)?.toLongOrNull()
            val from = when {
                range == null -> 0L
                start == "" && end != null -> (n-end).coerceAtLeast(0)
                else -> start?.toLongOrNull() ?: -1L
            }
            val to = if (start == "" || end == null) n-1 else minOf(end,n-1)
            if (from !in 0L..to) {
                out.write("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */$n\r\nContent-Length: 0\r\n\r\n".toByteArray())
                return
            }
            val status = if (range == null) "200 OK" else "206 Partial Content\r\nContent-Range: bytes $from-$to/$n"
            val length = to-from+1
            out.write(("HTTP/1.1 $status\r\nContent-Type: video/mpeg\r\nAccept-Ranges: bytes\r\n" +
                "Content-Length: $length\r\ntransferMode.dlna.org: Streaming\r\nConnection: close\r\n\r\n").toByteArray())
            if (parts[0]=="HEAD") return
            val buffer = ByteBuffer.allocate(64 * 1024)
            var at = from
            while (!closed && at <= to) {
                buffer.clear()
                buffer.limit(minOf(buffer.capacity().toLong(),to-at+1).toInt())
                val count = file.read(at,buffer)
                if (count <= 0 || closed) break
                out.write(buffer.array(),0,count)
                at += count
            }
        }
    }
    @Synchronized override fun close() {
        if (closed) return
        closed = true
        runCatching { server?.close() }
        clients.forEach { runCatching { it.close() } }
        source.cancel()
        if (server != null) workers.execute { runCatching { send("Stop") } }
        workers.shutdown()
    }
}
