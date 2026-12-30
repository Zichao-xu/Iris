package io.github.zichaoxu.iris

import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import java.io.Closeable
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Owns one CIrisDisc session. Navigation and reading must never wait on the UI. */
class Disc(private val source: Source, private val root: Entry, private val listener: Listener, saved: LongArray?) : Closeable {
    companion object { init { System.loadLibrary("iris") } }

    interface Listener {
        fun stream(generation: Int, replace: Boolean)
        fun updated(state: State, image: Bitmap?)
    }
    enum class Key { UP, DOWN, LEFT, RIGHT, ENTER, POPUP, TOP, ZERO, ONE, TWO, THREE, FOUR, FIVE, SIX, SEVEN, EIGHT, NINE }

    // Same order as status() in disc.c.
    class State(values: LongArray) {
        val error = values[0] != 0L
        val menus = values[1] != 0L
        val javaFallback = values[2] != 0L
        val duration = values[3]
        val serial = values[4]
        val width = values[5].toInt()
        val height = values[6].toInt()
        val misses = values[7]
        val audio = values[8].toInt()
        val subtitle = values[9].toInt()
        val paused = values[10] != 0L
        val menu = values[11] != 0L || width > 0
        val playlist = values[12].toInt()
        val chapters = values[13].toInt()
        val popup = values[14] != 0L
        val chinese = values[15].toInt()
        val title = values[16].toInt()
    }

    private val ui = Handler(Looper.getMainLooper())
    private val pending = AtomicBoolean()
    data class SubtitleFrame(val time: Long, val bitmap: Bitmap?, val planeWidth: Int)
    @Volatile private var secondary = -1
    private var activeStream = 0
    private val frames = java.util.ArrayDeque<SubtitleFrame>()
    private var queuedBytes = 0
    private fun clearFrames() { frames.clear(); queuedBytes = 0 }
    fun secondTrack(id: Int) {
        if (secondary != id) { secondary = id; clearFrames() }
    }

    // Called by the single stream pump. Copy only the cropped object before native memory is reused.
    private fun onCaption(stream: Int, pid: Int, ms: Long, w: Int, h: Int, planeWidth: Int, bytes: ByteBuffer?) {
        if (closed || secondary != pid) return
        val bitmap = if (bytes != null) Bitmap.createBitmap(w,h,Bitmap.Config.ARGB_8888).apply {
            copyPixelsFromBuffer(bytes)
        } else null
        ui.post {
            if (!closed && activeStream == stream && pid == secondary) {
                val size = bitmap?.byteCount ?: 0
                // Limit cached pictures to one decoded HDMV plane. Keep the next clear event.
                if (size > 0 && queuedBytes + size > 1920*1080*4) return@post
                if (size == 0 && frames.isNotEmpty() && frames.last.bitmap == null) return@post
                frames.addLast(SubtitleFrame(ms,bitmap,planeWidth))
                queuedBytes += size
            }
        }
    }
    fun subtitleAt(ms: Long): SubtitleFrame? {
        var frame: SubtitleFrame? = null
        while (frames.isNotEmpty() && frames.first.time <= ms) {
            frame = frames.removeFirst()
            queuedBytes -= frame.bitmap?.byteCount ?: 0
        }
        return frame
    }
    private val pump = Executors.newSingleThreadExecutor()
    private val folders = mutableMapOf<String, List<Entry>>()
    private var serial = -1L
    private var overlay: Bitmap? = null
    @Volatile private var closed = false
    private val handle = create(saved).also { check(it != 0L) }

    // Called on libbluray's navigation thread. Only descend through listed children.
    private fun children(entry: Entry): List<Entry> {
        check(!closed)
        return folders.getOrPut(entry.id) { source.list(entry) }
    }

    private fun resolve(path: String): Entry? {
        var entry = root
        for (part in path.split('/')) {
            if (part.isEmpty() || part == ".") continue
            if (part == "..") return null
            entry = children(entry).firstOrNull { it.name.equals(part, ignoreCase = true) } ?: return null
        }
        return entry
    }

    private fun listFiles(path: String): String? = resolve(path)?.takeIf { it.directory }
        ?.let { children(it).filterNot { item -> '\n' in item.name }.joinToString("\n") { item -> item.name } }

    private fun openFile(path: String): SourceFile? =
        resolve(path)?.takeUnless { it.directory }?.let { source.open(it) }

    private fun onStream(generation: Int, replace: Boolean) {
        ui.post { if (!closed) listener.stream(generation, replace) }
    }

    private fun onChange() {
        if (!pending.compareAndSet(false, true)) return
        ui.post {
            pending.set(false)
            if (closed) return@post
            val state = State(status(handle))
            if (state.serial != serial) {
                serial = state.serial
                overlay = if (state.width > 0 && state.height > 0) {
                    val bitmap = overlay?.takeIf { it.width == state.width && it.height == state.height }
                        ?: Bitmap.createBitmap(state.width, state.height, Bitmap.Config.ARGB_8888)
                    bitmap.takeIf { paint(handle, it) }
                } else null
            }
            listener.updated(state, overlay)
        }
    }

    fun pipe(generation: Int): ParcelFileDescriptor {
        activeStream = generation
        clearFrames()
        val (reader, writer) = ParcelFileDescriptor.createPipe()
        pump.execute {
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(writer).use { output ->
                    // One conventional pipe buffer per write. Short reads are valid.
                    val block = ByteBuffer.allocateDirect(64 * 1024)
                    while (!closed) {
                        val n = pull(handle, generation, block, secondary)
                        if (n <= 0) break
                        block.clear()
                        block.limit(n)
                        while (block.hasRemaining()) output.channel.write(block)
                    }
                }
            } catch (_: IOException) {
                // Switching media closes the old read end.
            }
        }
        return reader
    }

    fun key(key: Key) = press(handle, key.ordinal)
    fun click(x: Int, y: Int) = tap(handle, x, y)
    fun jump(ms: Long) = seek(handle, ms)
    fun elapsed(generation: Int, ms: Long) = position(handle, generation, ms.coerceAtLeast(0))

    fun singleClip(playlist: Int) = clip(handle, playlist)
    fun previewAt(playlist: Int, ms: Long) = preview(handle, playlist, ms)
    private external fun clip(handle: Long, playlist: Int): Int
    private external fun preview(handle: Long, playlist: Int, ms: Long): DoubleArray?
    fun chapters(count: Int) = LongArray(count) { chapter(handle, it, false) }
    fun skipToChapter(index: Int) { chapter(handle, index, true) }
    fun mixTracks(playlist: Int, lead: Int, bed: Int, level: Float) = mix(handle, playlist, lead, bed, level)
    fun mixed() = pairs(handle)
    fun currentMark(generation: Int, ms: Long) = bookmark(handle, generation, ms)
    override fun close() {
        if (closed) return
        closed = true
        source.cancel()
        stop(handle)
        // Queued behind the last reader. The player also closes the pipe.
        pump.execute { destroy(handle) }
        pump.shutdown()
    }

    private external fun create(saved: LongArray?): Long
    private external fun chapter(handle: Long, index: Int, jump: Boolean): Long
    private external fun mix(handle: Long, playlist: Int, lead: Int, bed: Int, level: Float)
    private external fun pairs(handle: Long): Int
    private external fun bookmark(handle: Long, generation: Int, ms: Long): LongArray?
    private external fun stop(handle: Long)
    private external fun destroy(handle: Long)
    private external fun press(handle: Long, key: Int)
    private external fun tap(handle: Long, x: Int, y: Int)
    private external fun seek(handle: Long, ms: Long)
    private external fun pull(handle: Long, generation: Int, block: ByteBuffer, pid: Int): Int
    private external fun position(handle: Long, generation: Int, ms: Long): Long
    private external fun status(handle: Long): LongArray
    private external fun paint(handle: Long, bitmap: Bitmap): Boolean
}
