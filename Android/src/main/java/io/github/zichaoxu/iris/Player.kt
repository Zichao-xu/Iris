package io.github.zichaoxu.iris

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Matrix
import android.os.*
import android.os.storage.StorageManager
import android.system.ErrnoException
import android.system.OsConstants
import android.text.format.DateUtils
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.widget.*
import org.videolan.libvlc.LibVLC
import org.videolan.libvlc.Media
import org.videolan.libvlc.MediaPlayer
import org.videolan.libvlc.util.VLCVideoLayout
import java.io.Closeable
import java.nio.ByteBuffer

/** A single transport file stays seekable without exposing a network URL to VLC. */
private fun fileDescriptor(activity: Activity, file: SourceFile): ParcelFileDescriptor {
    val worker = HandlerThread("Iris file").apply { start() }
    val callback = object : ProxyFileDescriptorCallback() {
        override fun onGetSize() = file.size
        override fun onRead(offset: Long, size: Int, data: ByteArray): Int {
            try {
                val target = ByteBuffer.wrap(data, 0, size)
                while (target.hasRemaining() && file.read(offset + target.position(), target) > 0) Unit
                return target.position()
            } catch (_: Exception) {
                throw ErrnoException("read", OsConstants.EIO)
            }
        }
        override fun onRelease() {
            try { file.close() } finally { worker.quitSafely() }
        }
    }
    try {
        return activity.getSystemService(StorageManager::class.java)
            .openProxyFileDescriptor(ParcelFileDescriptor.MODE_READ_ONLY, callback, Handler(worker.looper))
    } catch (e: Exception) {
        callback.onRelease()
        throw e
    }
}

class Player(private val activity: Activity, private val source: Source, private val item: Entry,
             private val exit: () -> Unit) : FrameLayout(activity), Disc.Listener, Closeable {
    private val vlc = LibVLC(activity, arrayListOf("--no-video-title-show", "--no-sub-autodetect-file"))
    private val engine = MediaPlayer(vlc)
    private val video = VLCVideoLayout(activity)
    private val image = ImageView(activity).apply { scaleType = ImageView.ScaleType.FIT_CENTER }
    private val message = activity.label("正在打开…", 16).apply {
        setBackgroundColor(0xb3101217.toInt())
        setPadding(context.dp(18), context.dp(12), context.dp(18), context.dp(12))
    }
    private val controls = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        setBackgroundColor(0xc4090b11.toInt())
        setPadding(context.dp(12), context.dp(8), context.dp(12), context.dp(12))
    }
    private val toggle = activity.action("暂停") { togglePlay() }
    private val clock = activity.label("", 13)
    private val seek = SeekBar(activity)
    private val hide = Runnable { if (engine.isPlaying || state?.menu == true) showControls(false) }
    private val ui = Handler(Looper.getMainLooper())
    private var descriptor: ParcelFileDescriptor? = null
    private var disc: Disc? = null
    private var state: Disc.State? = null
    private var generation = 0
    private var pending: Int? = null
    private var ended = false
    private var closed = false
    private var dragging = false
    private var paused = false
    private var manualAudio = false
    private var manualSubtitles = false

    init {
        setBackgroundColor(Color.BLACK)
        keepScreenOn = true
        isFocusableInTouchMode = true
        addView(video, MATCH, MATCH)
        addView(image, MATCH, MATCH)
        addView(message, LayoutParams(WRAP, WRAP, Gravity.CENTER))
        val row = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
        row.addView(seek, LinearLayout.LayoutParams(0, WRAP, 1f))
        row.addView(clock)
        controls.addView(row, MATCH, WRAP)
        seek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onStartTrackingTouch(bar: SeekBar) { dragging = true; ui.removeCallbacks(hide) }
            override fun onProgressChanged(bar: SeekBar, value: Int, user: Boolean) {
                if (user) {
                    updateClock(value.toLong())
                    if (!dragging) jump(value.toLong())
                }
            }
            override fun onStopTrackingTouch(bar: SeekBar) { dragging = false; jump(bar.progress.toLong()) }
        })
        val buttons = LinearLayout(context)
        fun button(view: Button) = buttons.addView(view, LinearLayout.LayoutParams(WRAP, WRAP).apply {
            marginEnd = context.dp(8)
        })
        button(activity.action("返回", click = exit))
        button(toggle)
        button(activity.action("−10 秒") { jump(position() - 10000) })
        button(activity.action("+10 秒") { jump(position() + 10000) })
        if (item.directory) {
            button(activity.action("主菜单") { menu(Disc.Key.TOP) })
            button(activity.action("弹出菜单") { menu(Disc.Key.POPUP) })
        }
        button(activity.action("音轨") { tracks(true) })
        button(activity.action("字幕") { tracks(false) })
        controls.addView(HorizontalScrollView(context).apply { addView(buttons) }, MATCH, WRAP)
        addView(controls, LayoutParams(MATCH, WRAP, Gravity.BOTTOM))
        image.setOnTouchListener { _, event ->
            if (event.action == MotionEvent.ACTION_UP) {
                val inverse = Matrix()
                val point = floatArrayOf(event.x, event.y)
                image.imageMatrix.invert(inverse)
                inverse.mapPoints(point)
                val menu = state
                if (menu != null && point[0] >= 0 && point[0] < menu.width &&
                    point[1] >= 0 && point[1] < menu.height) {
                    disc?.click(point[0].toInt(), point[1].toInt())
                } else showControls(controls.visibility != VISIBLE)
            }
            true
        }
    }

    fun start() {
        engine.attachViews(video, null, true, false)
        if (item.directory) disc = Disc(source, item, this)
        else Thread {
            val result = runCatching { fileDescriptor(activity, source.open(item)) }
            ui.post {
                if (closed) result.getOrNull()?.close()
                else result.fold({ play(it) }, { problem("文件无法打开，请检查读取权限和网络连接") })
            }
        }.start()
    }

    private fun problem(text: String) {
        message.text = text
        message.visibility = VISIBLE
        showControls(true)
        ui.removeCallbacks(hide)
    }

    private fun play(input: ParcelFileDescriptor) {
        engine.setEventListener(null)
        if (descriptor != null) engine.stop()
        descriptor?.close()
        descriptor = input
        ended = false
        val media = Media(vlc, input.fileDescriptor).apply {
            setHWDecoderEnabled(true, false)
            addOption(":demux=ts")
        }
        engine.setEventListener { event ->
            if (closed || descriptor !== input) return@setEventListener
            when (event.type) {
                MediaPlayer.Event.Playing -> {
                    message.visibility = GONE
                    if (paused || state?.paused == true) engine.pause()
                    toggle.text = if (paused) "播放" else "暂停"
                    followDisc()
                    showControls(controls.visibility == VISIBLE)
                }
                MediaPlayer.Event.TimeChanged -> if (!dragging) updateClock(position())
                MediaPlayer.Event.EndReached -> {
                    ended = true
                    val next = pending
                    if (next != null) stream(next, true)
                    else if (disc == null) exit()
                }
                MediaPlayer.Event.EncounteredError -> {
                    val next = pending
                    if (next != null) stream(next, true)
                    else problem("无法播放这段视频，请检查文件格式和网络连接")
                }
            }
        }
        engine.play(media)
    }

    override fun stream(generation: Int, replace: Boolean) {
        if (!replace && this.generation != 0 && !ended) { pending = generation; return }
        pending = null
        this.generation = generation
        val pipe = runCatching { disc!!.pipe(generation) }.getOrNull()
        if (pipe == null) problem("无法打开原盘视频流") else play(pipe)
    }

    override fun updated(state: Disc.State, image: Bitmap?) {
        val previous = this.state
        this.state = state
        if (state.error) { problem("原盘无法打开，请选择含有完整 BDMV 目录的未加密蓝光原盘"); return }
        if (state.javaFallback && previous?.javaFallback != true)
            Toast.makeText(context, "不支持 BD-J 菜单，尝试播放正片", Toast.LENGTH_LONG).show()
        if (previous?.serial != state.serial) {
            this.image.setImageBitmap(image)
            this.image.invalidate()
            if (image != null) { message.visibility = GONE; showControls(false) }
        }
        if (previous != null && previous.misses != state.misses) showControls(controls.visibility != VISIBLE)
        if (previous?.audio != state.audio || previous.subtitle != state.subtitle) followDisc()
        if (previous?.paused != state.paused && !paused && generation != 0) {
            if (state.paused && engine.isPlaying) engine.pause()
            else if (previous?.paused == true && !state.paused && !ended) engine.play()
        }
    }

    private fun followDisc() {
        val info = state ?: return
        if (!engine.isPlaying) return
        if (!manualAudio && info.audio >= 0 && engine.audioTrack != info.audio) engine.setAudioTrack(info.audio)
        if (!manualSubtitles && engine.spuTrack != info.subtitle) engine.setSpuTrack(info.subtitle)
    }

    private fun tracks(audio: Boolean) {
        val options = (if (audio) engine.audioTracks else engine.spuTracks).orEmpty()
            .filter { !audio || it.id >= 0 }
        if (options.isEmpty()) {
            Toast.makeText(context, if (audio) "没有可选音轨" else "没有可选字幕", Toast.LENGTH_SHORT).show()
            return
        }
        val selected = if (audio) engine.audioTrack else engine.spuTrack
        val names = options.mapIndexed { i, track ->
            if (track.id < 0) "关闭" else track.name.orEmpty().replace(Regex("^Track ", RegexOption.IGNORE_CASE),
                if (audio) "音轨 " else "字幕 ").ifBlank { "第 " + (i + 1) + " 项" }
        }
        ui.removeCallbacks(hide)
        AlertDialog.Builder(activity).setTitle(if (audio) "音轨" else "字幕")
            .setSingleChoiceItems(names.toTypedArray(), options.indexOfFirst { it.id == selected }) { dialog, i ->
                if (!closed) {
                    if (audio) manualAudio = engine.setAudioTrack(options[i].id)
                    else manualSubtitles = engine.setSpuTrack(options[i].id)
                }
                dialog.dismiss()
            }.setOnDismissListener { if (!closed) showControls(true) }.show()
    }

    private fun scheduleHide() {
        ui.removeCallbacks(hide)
        if (!dragging && !paused) ui.postDelayed(hide, 2000)
    }

    private fun showControls(show: Boolean) {
        ui.removeCallbacks(hide)
        controls.visibility = if (show) VISIBLE else GONE
        if (show) {
            updateClock(position())
            if (!isInTouchMode && !controls.hasFocus()) toggle.requestFocus()
            scheduleHide()
        } else requestFocus()
    }

    private fun duration() = state?.duration ?: engine.length
    private fun position() = (disc?.elapsed(generation, engine.time) ?: engine.time).coerceAtLeast(0)
    private fun updateClock(ms: Long) {
        val total = duration()
        seek.isEnabled = total > 0 && (disc != null || engine.isSeekable)
        seek.max = total.coerceIn(0, Int.MAX_VALUE.toLong()).toInt()
        if (!dragging) seek.progress = ms.coerceAtMost(seek.max.toLong()).toInt()
        clock.text = if (total > 0) DateUtils.formatElapsedTime(ms / 1000) + " / " +
            DateUtils.formatElapsedTime(total / 1000) else ""
    }

    private fun jump(target: Long) {
        if (duration() <= 0) return
        val ms = target.coerceIn(0, duration() - 1)
        if (disc != null) disc?.jump(ms) else if (engine.isSeekable) engine.setTime(ms)
        showControls(true)
    }

    private fun menu(key: Disc.Key) {
        if (state?.menus != true) {
            Toast.makeText(context, "这张原盘没有可用的 HDMV 菜单", Toast.LENGTH_SHORT).show()
            return
        }
        disc?.key(key)
        showControls(false)
    }

    fun pause() {
        paused = true
        if (engine.isPlaying) engine.pause()
        toggle.text = "播放"
        showControls(true)
    }

    private fun togglePlay() {
        if (engine.isPlaying) pause()
        else if (descriptor != null && !ended) {
            paused = false
            engine.play()
            toggle.text = "暂停"
            showControls(true)
        }
    }

    fun key(code: Int): Boolean {
        when (code) {
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_SPACE -> togglePlay()
            KeyEvent.KEYCODE_MEDIA_PAUSE -> pause()
            KeyEvent.KEYCODE_MEDIA_PLAY -> if (!engine.isPlaying) togglePlay()
            KeyEvent.KEYCODE_MENU -> showControls(controls.visibility != VISIBLE)
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> jump(position() + 10000)
            KeyEvent.KEYCODE_MEDIA_REWIND -> jump(position() - 10000)
            else -> {
                if (controls.visibility == VISIBLE) {
                    scheduleHide()
                    return false
                }
                val key = when (code) {
                    KeyEvent.KEYCODE_DPAD_UP -> Disc.Key.UP
                    KeyEvent.KEYCODE_DPAD_DOWN -> Disc.Key.DOWN
                    KeyEvent.KEYCODE_DPAD_LEFT -> Disc.Key.LEFT
                    KeyEvent.KEYCODE_DPAD_RIGHT -> Disc.Key.RIGHT
                    KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER -> Disc.Key.ENTER
                    else -> return false
                }
                if (state?.menu == true) disc?.key(key) else showControls(true)
            }
        }
        return true
    }

    override fun close() {
        if (closed) return
        closed = true
        ui.removeCallbacks(hide)
        engine.setEventListener(null)
        disc?.close()
        source.cancel()
        engine.stop()
        descriptor?.close()
        engine.detachViews()
        engine.release()
        vlc.release()
    }
}
