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
class Disc(private val source: Source, private val root: Entry, private val listener: Listener) : Closeable {
    companion object { init { System.loadLibrary("iris") } }

    interface Listener {
        fun stream(generation: Int, replace: Boolean)
        fun updated(state: State, image: Bitmap?)
    }
    enum class Key { UP, DOWN, LEFT, RIGHT, ENTER, POPUP, TOP }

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
    }

    private val ui = Handler(Looper.getMainLooper())
    private val pending = AtomicBoolean()
    private val pump = Executors.newSingleThreadExecutor()
    private val folders = mutableMapOf<String, List<Entry>>()
    private var serial = -1L
    private var overlay: Bitmap? = null
    @Volatile private var closed = false
    private val handle = create().also { check(it != 0L) }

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
        val (reader, writer) = ParcelFileDescriptor.createPipe()
        pump.execute {
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(writer).use { output ->
                    // One conventional pipe buffer per write. Short reads are valid.
                    val block = ByteBuffer.allocateDirect(64 * 1024)
                    while (!closed) {
                        val n = pull(handle, generation, block)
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

    override fun close() {
        if (closed) return
        closed = true
        source.cancel()
        stop(handle)
        // Queued behind the last reader. The player also closes the pipe.
        pump.execute { destroy(handle) }
        pump.shutdown()
    }

    private external fun create(): Long
    private external fun stop(handle: Long)
    private external fun destroy(handle: Long)
    private external fun press(handle: Long, key: Int)
    private external fun tap(handle: Long, x: Int, y: Int)
    private external fun seek(handle: Long, ms: Long)
    private external fun pull(handle: Long, generation: Int, block: ByteBuffer): Int
    private external fun position(handle: Long, generation: Int, ms: Long): Long
    private external fun status(handle: Long): LongArray
    private external fun paint(handle: Long, bitmap: Bitmap): Boolean
}
