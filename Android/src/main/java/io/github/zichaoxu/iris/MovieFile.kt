package io.github.zichaoxu.iris

import android.media.MediaDataSource
import android.media.MediaMetadataRetriever
import java.nio.ByteBuffer

/** The decoder never receives a NAS URL. Metadata probes have their own read cursor. */
class MovieFile(private val file: SourceFile) : MediaDataSource() {
    override fun getSize() = file.size
    override fun close() = file.close()
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        if (position >= file.size) return -1
        val window = ByteBuffer.wrap(buffer,offset,size)
        while (window.hasRemaining()) {
            val at = position + window.position() - offset
            if (at >= file.size || file.read(at,window) <= 0) break
        }
        return (window.position()-offset).takeIf { it > 0 } ?: -1
    }
}
fun <T> Source.inspect(item: Entry,block: MediaMetadataRetriever.()->T): T = MovieFile(open(item)).use { media ->
    val reader = MediaMetadataRetriever()
    try { reader.setDataSource(media); reader.block() } finally { reader.release() }
}

val Entry.version: Pair<String,Int>? get() {
    if (!video || size <= 0) return null
    val stem = name.substringBeforeLast('.').trimEnd(']',')',' ')
    val parts = Regex("""^(.+?)[ ._\-\[(]+(4k|\d+p)$""",RegexOption.IGNORE_CASE).matchEntire(stem) ?: return null
    val suffix = parts.groupValues[2].lowercase()
    val h = if (suffix == "4k") 2160 else suffix.dropLast(1).toIntOrNull() ?: return null
    return parts.groupValues[1] to h
}
