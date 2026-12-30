package io.github.zichaoxu.iris

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Color
import android.os.*
import android.os.storage.StorageManager
import android.system.ErrnoException
import android.system.OsConstants
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewConfiguration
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


class Player(val activity: MainActivity, val source: Source, val item: Entry,
             private val startAt: Long?, initialPause: Boolean) : FrameLayout(activity), Disc.Listener, Closeable {
    companion object { const val CONTROL_DELAY = 4000L }
    val prefs = activity.prefs
    val ui = Handler(Looper.getMainLooper())
    val io = java.util.concurrent.Executors.newCachedThreadPool()
    val tv = activity.television
    private val vlc = LibVLC(activity, arrayListOf("--no-video-title-show","--no-sub-autodetect-file"))
    val engine = MediaPlayer(vlc)
    private val video = VLCVideoLayout(activity)
    val picture = Picture(this,video)
    private val secondary = ImageView(activity)
    val image = ImageView(activity).apply { scaleType = ImageView.ScaleType.FIT_CENTER }
    private val message = activity.label("正在读碟",16).apply {
        background = activity.surface(0xc0000000.toInt(),12)
        pad(18,12); gravity = Gravity.CENTER
    }
    private val diagnostic = activity.label("",12).apply {
        background = activity.surface(0xc0000000.toInt(),10)
        pad(11,8); visible(false)
    }

    var name = if (item.directory) "蓝光原盘" else item.name
        private set
    var disc: Disc? = null
        private set
    var state: Disc.State? = null
        private set
    var chapters = longArrayOf()
        private set
    var identity: Identity? = null
        private set
    val mediaKey get() = if (identity == null || (item.directory &&
        ((state?.playlist ?: -1) < 0 || state?.title == 0 || state?.title == 0xffff))) ""
        else identity!!.key + "." + (state?.playlist ?: -1)
    val inMenu get() = state?.menu == true
    var opening = true
    var locked = false
    var ended = false
    var closed = false
    var paused = initialPause
    val jumpMs get() = prefs.getInt("player.jump",10)*1000
    var speed: Float
        get() = prefs.getFloat("player.speed",1f)
        set(value) { prefs.edit().putFloat("player.speed",value).apply(); updateRate(); hud.refresh() }
    val details get() = prefs.getBoolean("player.info",false)

    val tracks = Tracks(this)
    val hud = Transport(this)
    val panels = Panels(this)
    val remote = Remote(this)
    private val touch = Touch(this)
    val system = SystemPlayback(this)
    val controlsShown get() = hud.visibility == VISIBLE
    private var generation = 0
    private var pending: Int? = null
    private var descriptor: ParcelFileDescriptor? = null
    private var holdingConfirm = false
    private var explainedMenu = false
    private var resumeOnForeground = false
    private var restored = false
    private var lastSaved = 0L
    private var waitingForSeek: Long? = null
    private var lastClip: Long? = null
    private var lastInfo = 0L
    private var failed = false
    private val hide = Runnable { if (!hud.dragging && !opening && (!paused || locked)) showControls(false) }
    private val revealControls = Runnable { if (holdingConfirm) showControls(true) }
    private val hideMessage = Runnable { if (!opening && !failed) message.visible(false) }
    private val renderFrame = object : Runnable {
        override fun run() {
            if (closed) return
            if (tracks.external && !inMenu && !opening) tracks.surface.frame(position() - tracks.offset)
            if (!tracks.external && tracks.secondary >= 0 && !inMenu && !opening) {
                disc?.subtitleAt(engine.time - tracks.offset)?.let { frame ->
                    val b = frame.bitmap
                    secondary.setImageBitmap(b)
                    if (b != null) {
                        val ratio = minOf(width.toFloat(),height*videoRatio()) / frame.planeWidth
                        secondary.layoutParams = LayoutParams((b.width*ratio).toInt(),(b.height*ratio).toInt(),
                            Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply {
                            topMargin = ((height - minOf(height.toFloat(),width/videoRatio()))/2).toInt() + activity.dp(12)
                        }
                    }
                }
            }
            postOnAnimation(this)
        }
    }

    init {
        setBackgroundColor(Color.BLACK)
        keepScreenOn = true
        isFocusableInTouchMode = true
        descendantFocusability = FOCUS_AFTER_DESCENDANTS
        addView(video,MATCH,MATCH)
        addView(image,MATCH,MATCH)
        image.setOnTouchListener(touch)
        addView(secondary,WRAP,WRAP)
        addView(tracks.surface,MATCH,MATCH)
        addView(hud,MATCH,MATCH)
        addView(diagnostic,LayoutParams(WRAP,WRAP,Gravity.TOP or Gravity.START).apply {
            topMargin = activity.dp(82); marginStart = activity.dp(12)
        })
        addView(message,LayoutParams(WRAP,WRAP,Gravity.CENTER))
        addView(remote,MATCH,MATCH)
        addView(panels,MATCH,MATCH)
        remote.visible(false)
    }
    fun safeArea(left: Int, top: Int, right: Int, bottom: Int) {
        for (layer in listOf(hud, remote, panels)) {
            val params = layer.layoutParams as LayoutParams
            if (params.leftMargin != left || params.topMargin != top || params.rightMargin != right || params.bottomMargin != bottom) {
                params.setMargins(left,top,right,bottom)
                layer.layoutParams = params
            }
        }
    }
    fun start() {
        (source as? WebDav)?.apply {
            ahead = prefs.getInt("player.ahead",WebDav.DEFAULT_AHEAD)
            onReadFailed = { ui.post { if (!closed && !failed) problem("读取中断了，请检查 NAS 连接和光盘状态。") } }
        }
        engine.attachViews(video,null,true,false)
        showControls(!tv)
        postOnAnimation(renderFrame)
        io.execute {
            val id = Identity.read(source,item)
            if (item.directory) {
                val mark = prefs.getString("disc."+id.key,null)?.split(',')?.mapNotNull { it.toLongOrNull() }?.toLongArray()
                ui.post {
                    if (!closed) {
                        identity = id
                        disc = Disc(source,item,this,mark)
                    }
                }
            } else {
                val result = runCatching { fileDescriptor(activity,source.open(item)) }
                ui.post {
                    if (closed) result.getOrNull()?.close()
                    else {
                        identity = id
                        tracks.switch()
                        result.fold({play(it)},{problem("文件无法打开，请检查读取权限和网络连接")})
                    }
                }
            }
        }
    }

    private fun clip(id: Int) = identity?.clips?.firstOrNull { it.name.substringBefore('.').toIntOrNull() == id }
    fun castItem(): Entry? {
        if (!item.directory) return item
        return clip(disc?.singleClip(state?.playlist ?: -1) ?: return null)
    }
    fun changeVersion(entry: Entry) {
        val height = entry.version?.second ?: return
        val length = duration()
        val session = source.session()
        announce("正在检查画面规格和时长…")
        io.execute {
            val ok = runCatching {
                session.inspect(entry) {
                    val h = extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull()
                    val ms = extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
                    h == height && ms != null && kotlin.math.abs(ms - length) <= 1000
                }
            }.getOrDefault(false)
            session.cancel()
            ui.post {
                if (!closed && panels.inInfo) {
                    if (ok) activity.changeVersion(this,entry)
                    else Toast.makeText(activity,"无法打开或画面规格、时长不匹配，已保留原片。",Toast.LENGTH_LONG).show()
                }
            }
        }
    }
    private var thumbnailBusy = false
    private var latestThumbnail: Long? = null
    fun preview(ms: Long) {
        latestThumbnail = ms
        if (thumbnailBusy || closed || inMenu || !hud.dragging) return
        val part = disc?.previewAt(state?.playlist ?: -1,ms)
        val file = if (!item.directory) item else clip(part?.get(0)?.toInt() ?: return) ?: return
        val stamp = part?.get(1)?.let { (it * 1000000).toLong() } ?: ms*1000
        val session = source.session()
        val width = activity.dp(160).coerceAtMost(1024)
        thumbnailBusy = true
        io.execute {
            val result = runCatching {
                session.inspect(file) {
                    if (Build.VERSION.SDK_INT >= 27)
                        getScaledFrameAtTime(stamp,android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC,width,width*9/16)
                    else getFrameAtTime(stamp,android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                }
            }.getOrNull()
            session.cancel()
            ui.post {
                thumbnailBusy = false
                if (closed || !hud.dragging) return@post
                if (result != null) hud.thumbnail.setImageBitmap(result)
                latestThumbnail?.takeIf { it != ms }?.let { preview(it) }
            }
        }
    }
    fun setDiscTitle(text: String?) {
        if (text != null) { name = text; hud.title.text = text }
    }
    fun importSubtitle(uri: android.net.Uri) = tracks.importFile { CaptionFile.local(activity,uri) }
    fun announce(text: String, sticky: Boolean = false) {
        if (failed || closed) return
        ui.removeCallbacks(hideMessage)
        message.text = text
        message.visible(text.isNotEmpty())
        if (!sticky) ui.postDelayed(hideMessage,1000)
    }
    private fun problem(text: String) {
        if (failed || closed) return
        failed = true; opening = false
        message.visible(false)
        locked = false
        showControls(false)
        remote.visible(false)
        save(position(),true)
        val panel = activity.column().apply {
            gravity = Gravity.CENTER
            setBackgroundColor(Color.BLACK)
            isClickable = true
            pad(24)
            addView(Symbol(context,Glyph.DISC,46),activity.dp(60),activity.dp(60))
            addView(activity.label(if (text.startsWith("读取中断")) "读取中断" else "无法打开片源",22,bold=true))
            addView(activity.label(text,15,MUTED).apply { gravity = Gravity.CENTER; pad(16) })
            addView(activity.line().apply {
                addView(activity.action("返回") { activity.leavePlayer() })
                addView(activity.action("重试",true) { activity.restart(this@Player) }.apply { isFocusedByDefault = tv })
            })
        }
        addView(panel,MATCH,MATCH)
        if (tv) panel.restoreDefaultFocus()
    }

    private fun play(input: ParcelFileDescriptor) {
        engine.setEventListener(null)
        if (descriptor != null) engine.stop()
        descriptor?.close()
        descriptor = input
        failed = false; ended = false
        val media = Media(vlc,input.fileDescriptor).apply {
            setHWDecoderEnabled(prefs.getBoolean("player.hw",true),false)
            addOption(":demux=ts")
        }
        engine.setEventListener { event ->
            if (closed || descriptor !== input) return@setEventListener
            when(event.type) {
                MediaPlayer.Event.Playing -> {
                    val first = opening
                    opening = false
                    message.visible(false)
                    if (!item.directory && !restored && engine.length > 0) tryRestore()
                    if ((paused || state?.paused == true) && engine.isPlaying) engine.pause()
                    updateRate()
                    tracks.apply()
                    picture.reset()
                    showControls(!first && controlsShown)
                    system.update()
                }
                MediaPlayer.Event.ESAdded -> tracks.apply()
                MediaPlayer.Event.Vout -> {
                    if (!opening) { picture.reset(); hud.refresh() }
                }
                MediaPlayer.Event.LengthChanged -> {
                    if (!item.directory && !restored && !opening) tryRestore()
                    hud.refresh()
                }
                MediaPlayer.Event.TimeChanged -> {
                    if (!item.directory && !restored) tryRestore()
                    val ms = position()
                    if (controlsShown) hud.tick(ms)
                    save(ms,false)
                    val now = SystemClock.elapsedRealtime()
                    if (details && now-lastInfo >= 1000) { lastInfo = now; refreshInfo() }
                }
                MediaPlayer.Event.EndReached -> {
                    ended = true
                    val next = pending
                    if (next != null) stream(next,true)
                    else if (!inMenu && (disc == null || duration()-position() <= 1000)) {
                        paused = true; locked = false
                        identity?.let { prefs.edit().remove((if (item.directory) "disc." else "file.") + it.key).apply() }
                        showControls(true)
                        system.update()
                    }
                }
                MediaPlayer.Event.EncounteredError -> {
                    val next = pending
                    if (next != null) stream(next,true)
                    else problem("无法播放这段视频，请检查文件格式和网络连接")
                }
            }
        }
        engine.play(media)
    }
    private fun tryRestore() {
        val id = identity ?: return
        if (engine.length <= 0 || !engine.isSeekable) return
        restored = true
        val target = startAt ?: prefs.getLong("file." + id.key,0)
        if (target > 0 && target < engine.length - 1000) {
            waitingForSeek = target
            engine.setTime(target)
            lastSaved = target
        }
    }
    private fun save(ms: Long,force: Boolean) {
        val id = identity ?: return
        if (ended || opening || inMenu || ms <= 0 || duration() <= 0 || mediaKey.isEmpty()) return
        waitingForSeek?.let {
            if (ms < it - 1000) return
            waitingForSeek = null
        }
        val mark = if (item.directory) disc?.currentMark(generation,engine.time) ?: return else null
        if (!force && lastClip == mark?.get(2) && kotlin.math.abs(lastSaved - ms) < 5000 && duration()-ms > 1000) return
        lastClip = mark?.get(2)
        val key = (if (item.directory) "disc." else "file.") + id.key
        val edit = prefs.edit()
        if (duration()-ms <= 1000) edit.remove(key)
        else if (mark != null) edit.putString(key,mark.joinToString(",")) else if (restored) edit.putLong(key,ms)
        lastSaved = ms
        edit.apply()
    }

    override fun stream(generation: Int, replace: Boolean) {
        if (failed || closed) return
        if (!replace && this.generation != 0 && !ended) { pending = generation; return }
        pending = null
        this.generation = generation
        clearSecondary()
        val pipe = runCatching { disc!!.pipe(generation) }.getOrNull()
        if (pipe == null) problem("无法打开原盘视频流") else play(pipe)
    }

    override fun updated(state: Disc.State, image: Bitmap?) {
        if (failed || closed) return
        val previous = this.state
        this.state = state
        if (state.error) { problem("读不到完整的蓝光目录，请确认文件夹里的 BDMV 是完整的。"); return }
        if (previous?.playlist != state.playlist || previous.chapters != state.chapters) {
            chapters = disc?.chapters(state.chapters) ?: longArrayOf()
            lastSaved = 0
            picture.reset()
        }
        if (previous?.serial != state.serial) {
            this.image.setImageBitmap(image)
            this.image.invalidate()
            if (image != null) {
                opening = false
                message.visible(false)
                if (previous == null || previous.width == 0) showControls(false)
                if (tv && !explainedMenu) {
                    explainedMenu = true
                    Toast.makeText(context,"方向键选择，确认键进入，长按确认键显示播放控制栏",Toast.LENGTH_LONG).show()
                }
            }
        }
        if (previous?.menu != state.menu) {
            secondary.visible(!state.menu)
            tracks.surface.visible(!state.menu)
            picture.reset(); updateRate()
        }
        if (previous != null && previous.misses != state.misses) showControls(!controlsShown)
        tracks.switch()
        if (previous?.audio != state.audio || previous.subtitle != state.subtitle || previous.chinese != state.chinese)
            tracks.apply()
        if (previous?.paused != state.paused && !paused && generation != 0) {
            if (state.paused && engine.isPlaying) engine.pause()
            else if (previous?.paused == true && !state.paused && !ended) engine.play()
        }
        if (controlsShown) hud.refresh()
        remote.refresh()
    }

    fun updateRate() { if (engine.hasMedia()) engine.rate = if (inMenu) 1f else speed }
    fun toggleInfo() { prefs.edit().putBoolean("player.info",!details).apply(); refreshInfo(); hud.refresh() }
    fun infoText(): String {
        val video = engine.currentVideoTrack
        val media = engine.media
        val stats = try { media?.stats } finally { media?.release() }
        return buildString {
            if (video != null) {
                append(video.codec.uppercase() + "   " + video.width + " × " + video.height)
                if (video.frameRateDen > 0) append("   %.2f fps".format(video.frameRateNum.toDouble()/video.frameRateDen))
            }
            if (stats != null) append("\n已显示 " + stats.displayedPictures + " 帧   丢帧 " + stats.lostPictures)
            append("\n" + clock(position()) + " / " + clock(duration()))
        }.trim()
    }
    private fun refreshInfo() {
        val on = details && !inMenu && !opening && !panels.open && !failed
        diagnostic.visible(on)
        if (on) diagnostic.text = infoText()
    }
    fun activityTick() {
        ui.removeCallbacks(hide)
        if (!tv && controlsShown && !failed) ui.postDelayed(hide,CONTROL_DELAY)
    }
    fun showControls(show: Boolean) {
        hud.visible(show && !panels.open)
        if (controlsShown) { hud.refresh(); hud.focusButton() }
        else if (!panels.open) requestFocus()
        hud.coverage()
        remote.refresh()
        refreshInfo()
        activityTick()
    }
    override fun dispatchTouchEvent(event: android.view.MotionEvent): Boolean {
        if (event.actionMasked == android.view.MotionEvent.ACTION_DOWN) ui.removeCallbacks(hide)
        if (event.actionMasked == android.view.MotionEvent.ACTION_UP || event.actionMasked == android.view.MotionEvent.ACTION_CANCEL)
            activityTick()
        return super.dispatchTouchEvent(event)
    }
    fun duration() = (state?.duration ?: engine.length).coerceAtLeast(0L)
    fun position() = (disc?.elapsed(generation,engine.time) ?: engine.time).coerceAtLeast(0)
    fun clearSecondary() = secondary.setImageDrawable(null)
    fun videoRatio(): Float {
        val t = engine.currentVideoTrack ?: return 16f/9
        return if (t.width > 0 && t.height > 0) t.width.toFloat()/t.height else 16f/9
    }
    fun jump(target: Long) {
        if (duration() <= 0) return
        val ms = target.coerceIn(0,duration()-1)
        restored = true
        waitingForSeek = null
        if (disc != null) disc?.jump(ms) else if (engine.isSeekable) engine.setTime(ms)
        activityTick()
    }
    fun skip(direction: Int) {
        val ms = position()
        val to = (ms + direction * jumpMs).coerceIn(0,duration())
        announce("%+.1f 秒 · ".format((to-ms)/1000.0)+clock(to))
        jump(to)
    }
    fun chapter(step: Int) {
        if (chapters.isEmpty()) return
        val index = chapters.indexOfLast { it <= position()+500 }
        disc?.skipToChapter((index+step).coerceIn(chapters.indices))
        activityTick()
    }
    fun pause() {
        cancelConfirm()
        save(position(),true)
        paused = true
        if (engine.isPlaying) engine.pause()
        showControls(true)
        system.update()
    }
    fun togglePlay() {
        if (ended) { activity.restart(this,true); return }
        if (engine.isPlaying) pause()
        else if (descriptor != null) {
            paused = false
            engine.play()
            showControls(!tv)
            system.update()
        }
    }
    fun suspendVideo() {
        touch.cancel()
        panels.stopCast()
        if (!prefs.getBoolean("player.backgroundAudio",false)) {
            resumeOnForeground = !paused && !ended
            if (resumeOnForeground) pause()
        }
    }
    fun resumeVideo() {
        if (resumeOnForeground && paused) {
            paused = false
            if (!opening && !ended && descriptor != null) engine.play()
        }
        resumeOnForeground = false
    }

    fun dismissControls(): Boolean {
        if (panels.open) { panels.back(); return true }
        if (remote.expanded) { remote.show(Remote.Mode.DOT); return true }
        if (locked) { showControls(true); return true }
        if (!tv || !controlsShown) return false
        showControls(false)
        return true
    }
    // A five-button remote must reach the player even while the disc owns the D-pad.
    // Wait for release before sending Enter so a long press never activates a disc item.
    fun key(event: KeyEvent): Boolean {
        if (panels.open || failed) return false
        val code = event.keyCode
        val confirm = code == KeyEvent.KEYCODE_DPAD_CENTER || code == KeyEvent.KEYCODE_ENTER ||
            code == KeyEvent.KEYCODE_NUMPAD_ENTER
        if (tv && confirm && holdingConfirm) {
            if (event.action == KeyEvent.ACTION_UP) {
                cancelConfirm()
                if (!event.isCanceled && !controlsShown && state?.menu == true)
                    disc?.key(Disc.Key.ENTER)
            }
            return true
        }
        if (event.action != KeyEvent.ACTION_DOWN) return false
        if (tv && confirm && !controlsShown && state?.menu == true) {
            holdingConfirm = true
            ui.postDelayed(revealControls, ViewConfiguration.getLongPressTimeout().toLong())
            return true
        }
        if (event.repeatCount > 0 && (confirm || code == KeyEvent.KEYCODE_MENU ||
            code == KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE || code == KeyEvent.KEYCODE_SPACE)) return true
        when (code) {
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_SPACE -> togglePlay()
            KeyEvent.KEYCODE_MEDIA_PAUSE -> pause()
            KeyEvent.KEYCODE_MEDIA_PLAY -> if (!engine.isPlaying) togglePlay()
            KeyEvent.KEYCODE_MENU -> showControls(!controlsShown)
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> jump(position() + jumpMs)
            KeyEvent.KEYCODE_MEDIA_REWIND -> jump(position() - jumpMs)
            else -> {
                if (controlsShown) {
                    activityTick()
                    return false
                }
                val key = when (code) {
                    KeyEvent.KEYCODE_DPAD_UP -> Disc.Key.UP
                    KeyEvent.KEYCODE_DPAD_DOWN -> Disc.Key.DOWN
                    KeyEvent.KEYCODE_DPAD_LEFT -> Disc.Key.LEFT
                    KeyEvent.KEYCODE_DPAD_RIGHT -> Disc.Key.RIGHT
                    KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> Disc.Key.ENTER
                    else -> return false
                }
                when {
                    state?.menu == true -> disc?.key(key)
                    tv && (key == Disc.Key.LEFT || key == Disc.Key.RIGHT) && duration() > 0 -> {
                        jump(position() + if (key == Disc.Key.LEFT) -jumpMs else jumpMs)
                        showControls(true)
                        hud.seek.requestFocus()
                    }
                    else -> showControls(true)
                }
            }
        }
        return true
    }

    private fun cancelConfirm() {
        ui.removeCallbacks(revealControls)
        holdingConfirm = false
    }

    override fun close() {
        if (closed) return
        save(position(),true)
        cancelConfirm()
        touch.cancel()
        closed = true
        removeCallbacks(renderFrame)
        ui.removeCallbacks(hide)
        ui.removeCallbacks(hideMessage)
        engine.setEventListener(null)
        system.close()
        panels.stopCast()
        picture.close()
        tracks.close()
        disc?.close()
        (source as? WebDav)?.onReadFailed = null
        source.cancel()
        io.shutdownNow()
        engine.stop()
        descriptor?.close()
        engine.detachViews()
        engine.release()
        vlc.release()
    }
}
