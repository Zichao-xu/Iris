package io.github.zichaoxu.iris

import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import android.view.SurfaceView
import android.view.View
import org.videolan.libvlc.MediaPlayer
import org.videolan.libvlc.util.VLCVideoLayout
import kotlin.math.abs

/** Same edge probes, hysteresis and crop budget as IrisCore/BlackBars.swift. */
private class BlackBars {
    data class Inset(val x: Float = 0f, val y: Float = 0f) {
        fun close(b: Inset) = abs(x - b.x) <= .006f && abs(y - b.y) <= .006f
    }
    var inset = Inset()
    private var pending: Inset? = null
    private var count = 0
    val undecided get() = pending?.close(inset) == false

    fun inspect(b: Bitmap) {
        val w = b.width; val h = b.height
        val pixels = IntArray(w * h)
        b.getPixels(pixels, 0, w, 0, 0, w, h)
        fun edge(rows: Boolean, reverse: Boolean): Pair<Int, Boolean>? {
            val size = if (rows) h else w
            fun lit(line: Int): Int {
                val pos = if (reverse) size - 1 - line else line
                var hits = 0
                for (probe in 0 until 128) {
                    val a = (2 * probe + 1) * (if (rows) w else h) / 256
                    val rgb = pixels[if (rows) pos * w + a else a * w + pos]
                    if (maxOf(rgb shr 16 and 255, rgb shr 8 and 255, rgb and 255) > 14) hits++
                }
                return hits
            }
            val depth = (0 until size).firstOrNull { lit(it) > 1 } ?: return null
            return depth to (depth..minOf(size - 1, depth + maxOf(3, size / 180))).any { lit(it) >= 64 }
        }
        val t = edge(true,false) ?: return; val btm = edge(true,true) ?: return
        val l = edge(false,false) ?: return; val r = edge(false,true) ?: return
        var straight = true
        fun share(a: Pair<Int,Boolean>, b: Pair<Int,Boolean>, size: Int): Float {
            val value = minOf(a.first, b.first).toFloat() / size
            if (value < .01f) return 0f
            if (!a.second || !b.second || abs(a.first - b.first) > .02f * size || value > .2f) straight = false
            return value
        }
        val sample = Inset(share(l,r,w), share(t,btm,h))
        if (sample.x < inset.x - .006f || sample.y < inset.y - .006f) {
            inset = if (straight) Inset(minOf(inset.x, sample.x), minOf(inset.y, sample.y)) else Inset()
            pending = null
        } else if (!straight) pending = null
        else {
            if (pending?.close(sample) == true) count++ else { pending = sample; count = 1 }
            if (count >= 3 && !inset.close(sample)) inset = sample
        }
    }
}

/** Only the picture surface is zoomed. Disc graphics and subtitles remain in screen coordinates. */
class Picture(private val player: Player, private val video: VLCVideoLayout) {
    private val prefs get() = player.activity.prefs
    private val ui = Handler(Looper.getMainLooper())
    private val surface: SurfaceView? get() = video.findViewById(org.videolan.R.id.surface_video)
    private val spu: SurfaceView? get() = video.findViewById(org.videolan.R.id.surface_subtitles)
    private var bars = BlackBars()
    private var epoch = 0
    private val sample = Runnable { scan() }
    var manual = 1f
    var aspect: String
        get() = prefs.getString("player.aspect", "适应")!!
        set(value) { prefs.edit().putString("player.aspect", value).apply(); manual = 1f; reset() }

    init { video.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> if (!player.closed) reset() } }

    fun reset() {
        ++epoch
        ui.removeCallbacks(sample)
        bars = BlackBars()
        val mode = if (player.inMenu) "适应" else aspect
        player.engine.videoScale = when (mode) {
            "填充" -> MediaPlayer.ScaleType.SURFACE_FIT_SCREEN
            "4:3" -> MediaPlayer.ScaleType.SURFACE_4_3
            "16:9" -> MediaPlayer.ScaleType.SURFACE_16_9
            else -> MediaPlayer.ScaleType.SURFACE_BEST_FIT
        }
        player.engine.aspectRatio = if (mode == "21:9") "21:9" else if (mode == "4:3" || mode == "16:9") mode else null
        apply(false)
        if (mode == "适应" && !player.inMenu && player.engine.spuTrack < 0 &&
            prefs.getBoolean("player.adaptsAspect", true)) ui.post(sample)
    }

    private fun scan() {
        if (player.closed || player.inMenu) return
        val delay = (prefs.getFloat("player.lookInterval", 5f) * 1000).toLong()
        val view = surface
        if (view == null || !view.holder.surface.isValid || !player.engine.isPlaying) {
            ui.postDelayed(sample, delay)
            return
        }
        val stamp = epoch
        val thumb = Bitmap.createBitmap(320, 180, Bitmap.Config.ARGB_8888)
        val started = android.os.SystemClock.uptimeMillis()
        try {
            PixelCopy.request(view, thumb, { result ->
                if (stamp == epoch && !player.closed) {
                    if (result == PixelCopy.SUCCESS) {
                        val last = bars.inset
                        bars.inspect(thumb)
                        if (last != bars.inset) apply(true)
                    }
                    val cost = android.os.SystemClock.uptimeMillis() - started
                    ui.postDelayed(sample, maxOf(if (bars.undecided) 120L else delay, cost * 3))
                }
                thumb.recycle()
            }, ui)
        } catch (_: IllegalArgumentException) { thumb.recycle(); ui.postDelayed(sample, delay) }
    }

    fun apply(animate: Boolean) {
        val view = surface ?: return
        val w = video.width.toFloat(); val h = video.height.toFloat()
        if (w <= 0 || h <= 0 || view.width == 0 || view.height == 0) return
        val across = w / (view.width * (1 - 2 * bars.inset.x))
        val down = h / (view.height * (1 - 2 * bars.inset.y))
        val whole = maxOf(1f, minOf(across, down))
        val full = maxOf(across, down)
        val fit = if (prefs.getBoolean("player.fillsScreen", true) && full > whole && 1 - whole/full <= .1f) full else whole
        val scale = when {
            player.inMenu -> 1f
            aspect == "填充" -> manual * maxOf(1f,full)
            aspect == "适应" && player.engine.spuTrack < 0 && prefs.getBoolean("player.adaptsAspect",true) -> manual * fit
            else -> manual
        }
        view.animate().cancel()
        if (animate) view.animate().scaleX(scale).scaleY(scale).start()
        else { view.scaleX = scale; view.scaleY = scale }
        spu?.apply {
            scaleX = prefs.getFloat("bitmap.scale",1f)
            scaleY = scaleX
            translationY = -prefs.getFloat("bitmap.lift",0f) * h
        }
    }

    fun close() { ++epoch; ui.removeCallbacks(sample) }
}
