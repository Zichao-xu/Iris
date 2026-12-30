package io.github.zichaoxu.iris

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.view.Gravity
import android.webkit.WebView
import android.widget.FrameLayout
import android.widget.ImageView
import org.json.JSONObject
import org.json.JSONTokener
import java.io.File

/** The subtitle surface stays over the visible picture, independent of hand and automatic zoom. */
class CaptionSurface(context: Context) : FrameLayout(context) {
    companion object { init { System.loadLibrary("iris") } }
    private val view = ImageView(context)
    private val thread = HandlerThread("Iris libass").apply { start() }
    private val work = Handler(thread.looper)
    private val ui = Handler(Looper.getMainLooper())
    private var script: WebView? = null
    private var generation = 0
    private var loading = false
    private var closed = false
    private var busy = false
    private var next = 0L
    private var last = -1L
    private var handle = 0L // accessed only on the renderer thread
    private var scriptText = ""
    private var available = false
    private var anchor = 0L
    private var pictureRatio = 16f / 9
    var covered = 0
        set(value) { if (field != value) { field = value; next = 0 } }
    init {
        addView(view, LayoutParams(WRAP,WRAP,Gravity.TOP or Gravity.START))
        addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> next = 0 }
    }
    private fun prepare(): Long {
        if (handle != 0L) return handle
        val dir = File(context.cacheDir,"SubtitleFonts").apply { mkdirs() }
        for (name in context.assets.list("SubtitleFonts").orEmpty()) {
            val out = File(dir,name)
            if (!out.isFile) {
                val temp = File.createTempFile("font", ".tmp", context.cacheDir)
                context.assets.open("SubtitleFonts/$name").use { input -> temp.outputStream().use { input.copyTo(it) } }
                if (!temp.renameTo(out)) temp.delete()
            }
        }
        scriptText = context.assets.open("DualASS.js").bufferedReader().use { it.readText() }
        handle = create(dir.absolutePath)
        check(handle != 0L)
        return handle
    }

    fun clear() {
        ++generation
        loading = false
        available = false
        view.setImageDrawable(null)
    }

    fun show(main: CaptionFile, second: CaptionFile?, layout: JSONObject?, aspect: Float, fail: () -> Unit) {
        val id = ++generation
        loading = true
        val onError = {
            if (id == generation) {
                loading = false
                fail()
            }
        }
        val onText: (String) -> Unit = { text ->
            if (generation == id && !closed) work.post {
                val loaded = runCatching { load(prepare(),text.toByteArray()) }.getOrDefault(false)
                ui.post {
                    if (id != generation) return@post
                    if (!loaded) onError() else {
                        pictureRatio = aspect
                        loading = false
                        available = true
                        anchor = main.start
                        next = 0
                        last = -1
                        view.setImageDrawable(null)
                    }
                }
            }
        }
        if (layout == null) onText(main.text)
        else work.post {
            val source = runCatching {
                prepare()
                val args = listOf(JSONObject.quote(main.text), JSONObject.quote(second?.text.orEmpty()), layout.toString(),
                    layout.optInt("leadDelay").toString(), ((second?.start ?: 0) - main.start + layout.optInt("filmDelay")).toString(),
                    aspect.toString())
                // Only bundled code runs. Untrusted dialogue is always a quoted string argument.
                scriptText + "\nDualASS.compose(" + args.joinToString(",") + ")"
            }.getOrNull()
            ui.post {
                if (generation == id && !closed) {
                    if (source == null) onError() else compose(source,onText,onError)
                }
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun compose(source: String, onText: (String) -> Unit, failed: () -> Unit) {
        runCatching {
            val page = script ?: WebView(context).apply {
                settings.blockNetworkLoads = true
                settings.allowContentAccess = false
                settings.allowFileAccess = false
                settings.javaScriptEnabled = true
                script = this
            }
            page.evaluateJavascript(source) { result ->
                val value = runCatching { JSONTokener(result).nextValue() as? String }.getOrNull()
                if (value == null || "Dialogue:" !in value) failed() else onText(value)
            }
        }.onFailure { failed() }
    }

    fun frame(ms: Long) {
        if (closed || loading || !available || busy || width <= 0 || height <= 0) return
        val time = ms - anchor
        if (time >= last && time < next && last >= 0) return
        val id = generation
        val h = minOf(height - covered, (width / pictureRatio).toInt()).coerceAtLeast(1)
        val w = minOf(width, (h * pictureRatio).toInt()).coerceAtLeast(1)
        val left = (width - w) / 2
        val top = (height - covered - h) / 2
        val old = last
        last = time
        busy = true
        work.post {
            val rect = IntArray(5)
            val boundary = render(handle,w,h,time,rect)
            val bitmap = if (rect[0] > 0 && rect[3] > 0 && rect[4] > 0) {
                Bitmap.createBitmap(rect[3],rect[4],Bitmap.Config.ARGB_8888).also { copy(handle,it) }
            } else null
            ui.post {
                busy = false
                if (id == generation && !closed) {
                    next = boundary
                    if (rect[0] != 0 || old == -1L) {
                        view.setImageBitmap(bitmap)
                        view.x = (left + rect[1]).toFloat()
                        view.y = (top + rect[2]).toFloat()
                    }
                }
            }
        }
    }
    fun close() {
        closed = true
        clear()
        script?.destroy()
        work.post { destroy(handle); thread.quitSafely() }
    }
    private external fun create(directory: String): Long
    private external fun load(handle: Long, bytes: ByteArray): Boolean
    private external fun render(handle: Long, w: Int, h: Int, ms: Long, rect: IntArray): Long
    private external fun copy(handle: Long, bitmap: Bitmap)
    private external fun destroy(handle: Long)
}
