package io.github.zichaoxu.iris

import android.content.Context
import android.graphics.*
import android.graphics.drawable.GradientDrawable
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.SystemClock
import android.provider.Settings
import android.text.format.DateFormat
import android.view.*
import android.widget.*
import java.util.Date
import java.util.Locale
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

fun clock(ms: Long): String {
    val t = ms.coerceAtLeast(0) / 1000
    return String.format(Locale.US,"%02d:%02d:%02d",t/3600,t/60%60,t%60)
}
fun rate(speed: Float) = speed.toString().removeSuffix(".0") + "X"

/** The entire track remains focusable and seekable, including the visual chapter gaps. */
class ChapterTrack(context: Context) : SeekBar(context) {
    var cuts = longArrayOf()
    private val pen = Paint(Paint.ANTI_ALIAS_FLAG)
    private val track = Path()
    init { pad(10,0); minimumHeight = context.dp(44); contentDescription = "播放进度" }
    override fun onDraw(canvas: Canvas) {
        val span = width - paddingLeft - paddingRight
        if (max <= 0 || span <= 0) return
        val x = paddingLeft + span * (progress.toFloat() / max)
        val mid = height / 2f
        val half = context.dp(if (isPressed || isFocused) 8 else 5) / 2f
        track.reset()
        var left = paddingLeft.toFloat()
        val gap = context.dp(2) / 2f
        for (ms in cuts) {
            if (ms <= 0 || ms >= max) continue
            val right = paddingLeft + span * (ms.toFloat()/max)
            if (right > left + gap) track.addRoundRect(left,mid-half,right-gap,mid+half,2f,2f,Path.Direction.CW)
            left = right + gap
        }
        track.addRoundRect(left, mid-half,(width-paddingRight).toFloat(),mid+half,2f,2f,Path.Direction.CW)
        pen.color = 0x60ffffff
        canvas.drawPath(track,pen)
        pen.color = if (isFocused) BLUE else Color.WHITE
        canvas.save()
        canvas.clipRect(0f,0f,x,height.toFloat())
        canvas.drawPath(track,pen)
        canvas.restore()
        canvas.drawCircle(x,mid,context.dp(if (isPressed || isFocused) 9 else 6).toFloat(),pen)
    }
}

class Transport(private val p: Player) : FrameLayout(p.activity) {
    private val c = p.activity
    private val tv = c.television
    val header = c.column()
    val bottom = c.column()
    private val time = c.label("",15)
    private val status = c.label("",12,0xccffffff.toInt())
    val title = c.label("",17,bold=true).apply { oneLine() }
    private val skipped = c.label("已跳过 Java 菜单，直接播放正片",12,MUTED)
    private val info = c.icon(Glyph.INFO,"显示播放信息") { p.toggleInfo() }
    private val fill = c.icon(Glyph.EXPAND,"切换填充") {
        val pic = p.picture
        if (pic.manual > 1) { pic.manual = 1f; pic.apply(true) }
        else pic.aspect = if (pic.aspect == "填充") "适应" else "填充"
        refresh()
    }
    val lock = c.icon(Glyph.UNLOCK,"锁定") {
        p.locked = !p.locked
        p.showControls(true)
    }
    val toggle = c.icon(Glyph.PAUSE, "暂停") { p.togglePlay() }
    private val prev = c.icon(Glyph.PREV,"上一章") { p.chapter(-1) }
    private val next = c.icon(Glyph.NEXT,"下一章") { p.chapter(1) }
    private val speed = c.action("1X") { p.panels.show(Page.SPEED) }
    private val resolution = c.action("画质") { p.panels.show(Page.INFO) }
    val seek = ChapterTrack(c)
    private val elapsed = c.label("",13)
    private val length = c.label("",13,0xbfffffff.toInt())
    val thumbnail = ImageView(c)
    private val preview = c.label("",15).apply { pad(12,8); background = c.surface(0xd9000000.toInt()) }
    private var lastStatus = 0L
    var dragging = false
        private set

    init {
        val horizontal = c.dp(if (tv) TV_SIDE else 10)
        setPadding(horizontal,c.dp(if (tv) TV_TOP else 14),horizontal,c.dp(if (tv) TV_TOP else 6))
        background = GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
            intArrayOf(0xbd000000.toInt(),0,0,0xd6000000.toInt()))
        if (!tv) header.row(FrameLayout(c).apply {
            addView(time, LayoutParams(WRAP,WRAP,Gravity.CENTER))
            addView(status,LayoutParams(WRAP,WRAP,Gravity.CENTER_VERTICAL or Gravity.END).apply { marginEnd = c.dp(12) })
        },height=c.dp(20))
        header.row(c.line().apply {
            addView(c.icon(Glyph.BACK,"返回登录页") { c.leavePlayer(true) })
            flex(c.column().apply { row(title); row(skipped) })
            addView(info)
            addView(c.icon(Glyph.ROUTE,"播放设备") { p.panels.route() })
            addView(fill)
            addView(c.icon(Glyph.MORE,"设置") { p.panels.show(Page.SETTINGS) })
        })
        addView(header,LayoutParams(MATCH,WRAP,Gravity.TOP))
        bottom.row(c.line().apply { pad(10,0); addView(elapsed); addView(length) })
        bottom.row(c.line().apply {
            flex(seek)
            addView(c.icon(if (tv) Glyph.EXPAND else Glyph.ROTATE,if(tv) "画面比例" else "切换横竖屏") {
                if (tv) p.panels.show(Page.SETTINGS) else c.rotate()
            })
        })
        bottom.row(c.line().apply {
            addView(toggle); addView(prev); addView(next)
            flex(View(c))
            val options = c.line().apply {
                addView(speed)
                addView(c.action("音频") { p.panels.show(Page.AUDIO) })
                addView(c.action("字幕") { p.panels.show(Page.SUBS) })
                addView(resolution)
            }
            addView(HorizontalScrollView(c).apply { isHorizontalScrollBarEnabled = false; isFocusable = false; addView(options) })
        })
        addView(bottom,LayoutParams(MATCH,WRAP,Gravity.BOTTOM))
        lock.background = c.surface(0x73000000,22,0x59ffffff,interactive=true)
        addView(lock,LayoutParams(c.dp(44),c.dp(44),Gravity.TOP or Gravity.END).apply { topMargin = c.dp(68) })
        preview.visible(false)
        val scrubCard = c.column().apply {
            gravity = Gravity.CENTER_HORIZONTAL
            addView(thumbnail,c.dp(160),c.dp(90)); addView(preview)
            visible(false)
        }
        addView(scrubCard,LayoutParams(WRAP,WRAP,Gravity.CENTER))
        seek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            private var cancel = false
            override fun onStartTrackingTouch(bar: SeekBar) {
                dragging = true; cancel = false
                p.activityTick()
            }
            override fun onProgressChanged(bar: SeekBar,value: Int,user: Boolean) {
                if (!user) return
                if (dragging) {
                    scrubCard.visible(true)
                    preview.visible(true)
                    if (!cancel) p.preview(value.toLong())
                    preview.text = if (cancel) "松开取消跳转" else clock(value.toLong())
                    elapsed.text = clock(value.toLong())
                } else p.jump(value.toLong())
            }
            override fun onStopTrackingTouch(bar: SeekBar) {
                dragging = false; scrubCard.visible(false); thumbnail.setImageDrawable(null)
                if (!cancel) p.jump(bar.progress.toLong())
                p.activityTick()
            }
            init {
                seek.setOnTouchListener { _, e ->
                    cancel = e.action == MotionEvent.ACTION_CANCEL || e.y < -c.dp(44)
                    if (dragging && cancel) preview.text = "松开取消跳转"
                    false
                }
            }
        })
        bottom.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> coverage() }
    }

    fun coverage() {
        p.tracks.surface.covered = if (isShown && bottom.visibility == VISIBLE) bottom.height + c.dp(16) else 0
    }
    fun refresh() {
        title.text = p.name
        skipped.visible(p.state?.javaFallback == true)
        info.visible(!p.inMenu)
        info.tint = if (p.details) BLUE else Color.WHITE
        fill.glyph = if (p.picture.aspect == "填充" || p.picture.manual > 1) Glyph.FIT else Glyph.EXPAND
        header.visible(!p.locked)
        lock.visible(!tv && !p.opening)
        lock.glyph = if (p.locked) Glyph.LOCK else Glyph.UNLOCK
        lock.contentDescription = if (p.locked) "解锁" else "锁定"
        background.alpha = if (p.locked) 0 else 255
        val showTransport = !p.opening && p.duration() > 0 && !(p.inMenu && p.state?.popup != true)
        bottom.visible(!p.locked && (showTransport || (tv && !p.inMenu && !p.opening)))
        toggle.glyph = when { p.ended -> Glyph.RETRY; p.paused -> Glyph.PLAY; else -> Glyph.PAUSE }
        toggle.contentDescription = when { p.ended -> "重播"; p.paused -> "播放"; else -> "暂停" }
        prev.visible(p.chapters.size > 1); next.visible(p.chapters.size > 1)
        speed.text = rate(p.speed)
        val height = p.engine.currentVideoTrack?.height ?: 0
        resolution.text = when(height) { 2160 -> "4K"; 0 -> "画质"; else -> "$height" + "P" }
        seek.cuts = p.chapters
        val end = p.duration().coerceIn(0, Int.MAX_VALUE.toLong()).toInt()
        seek.isEnabled = end > 0 && (p.disc != null || p.engine.isSeekable)
        if (seek.max != end) { seek.max = end; seek.keyProgressIncrement = p.jumpMs }
        tick(p.position())
        coverage()
    }
    fun tick(position: Long) {
        if (!dragging) {
            elapsed.text = clock(position)
            length.text = "/" + clock(p.duration())
            seek.progress = position.coerceIn(0,seek.max.toLong()).toInt()
        }
        val now = SystemClock.elapsedRealtime()
        if (!tv && (lastStatus == 0L || now - lastStatus >= 15000)) {
            lastStatus = now
            time.text = DateFormat.getTimeFormat(c).format(Date())
            val battery = c.getSystemService(BatteryManager::class.java).getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
            val cm = c.getSystemService(ConnectivityManager::class.java)
            val caps = cm.getNetworkCapabilities(cm.activeNetwork)
            val network = when {
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true -> "Wi-Fi"
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true -> "蜂窝网络"
                caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true -> "以太网"
                else -> ""
            }
            status.text = network + if (battery in 0..100) "   $battery%" else ""
        }
    }

    fun focusButton() {
        if (tv && !hasFocus()) {
            if (bottom.visibility == VISIBLE) toggle.requestFocus() else header.getChildAt(header.childCount-1).requestFocus()
        }
    }
}

class Touch(private val p: Player) : View.OnTouchListener {
    private val c = p.activity
    private val audio = c.getSystemService(AudioManager::class.java)
    private var down = PointF()
    private var last = PointF()
    private var lastTime = 0L
    private var movement = ""
    private var value = 0f
    private var target = 0L
    private val canMove get() = !p.locked && !p.inMenu && !p.opening && !p.ended
    private val fast = Runnable {
        if (canMove && movement.isEmpty() && !p.paused && p.speed < 2f) {
            movement = "hold"
            p.engine.rate = 2f
            p.announce("2X 快进",sticky=true)
        }
    }
    private val pinch = ScaleGestureDetector(c,object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(detector: ScaleGestureDetector): Boolean {
            if (!canMove) return false
            p.picture.manual = (p.picture.manual * detector.scaleFactor).coerceAtLeast(1f)
            p.picture.apply(false)
            return true
        }
    })
    private fun tap(e: MotionEvent) {
        val x = e.x; val y = e.y
        val double = canMove && e.eventTime - lastTime < 350 && hypot(x-last.x,y-last.y) < c.dp(44)
        lastTime = if (double) 0 else e.eventTime
        last.set(x,y)
        if (double) {
            val visible = p.controlsShown
            when {
                x < p.width/3f -> p.skip(-1)
                x > 2*p.width/3f -> p.skip(1)
                else -> { p.togglePlay(); p.announce(if (p.paused) "已暂停" else "继续播放") }
            }
            p.showControls(!visible)
        } else if (p.inMenu && !p.locked && !p.controlsShown && p.image.drawable != null) {
            val point = floatArrayOf(x,y)
            val inv = Matrix()
            p.image.imageMatrix.invert(inv)
            inv.mapPoints(point)
            val s = p.state ?: return
            if (point[0] >= 0 && point[0] < s.width && point[1] >= 0 && point[1] < s.height)
                p.disc?.click(point[0].toInt(),point[1].toInt())
            else p.showControls(true)
        } else p.showControls(!p.controlsShown)
    }

    override fun onTouch(v: View,e: MotionEvent): Boolean {
        pinch.onTouchEvent(e)
        val dx = e.x - down.x; val dy = down.y - e.y
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                down.set(e.x,e.y); movement = ""
                p.ui.postDelayed(fast,500)
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                cancel(); movement = "pinch"
            }
            MotionEvent.ACTION_MOVE -> {
                if (!canMove || movement in listOf("hold","pinch")) return true
                if (movement.isEmpty()) {
                    if (hypot(dx,dy) < c.dp(10)) return true
                    p.ui.removeCallbacks(fast)
                    when {
                        abs(dx) > abs(dy) -> { movement = "seek"; value = p.position().toFloat() }
                        down.x < p.width/2f -> {
                            movement = "light"
                            value = c.window.attributes.screenBrightness.takeIf { it >= 0 } ?:
                                (Settings.System.getInt(c.contentResolver,Settings.System.SCREEN_BRIGHTNESS,128)/255f)
                        }
                        else -> {
                            movement = "sound"
                            value = audio.getStreamVolume(AudioManager.STREAM_MUSIC).toFloat() /
                                audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                        }
                    }
                }
                val amount = (value + dy / p.height.coerceAtLeast(1)).coerceIn(0f,1f)
                when (movement) {
                    "seek" -> {
                        target = (value + dx / p.width.coerceAtLeast(1) * p.duration()).toLong().coerceIn(0,p.duration())
                        p.announce(String.format(Locale.US,"%+.1f 秒 · ",(target-value)/1000) + clock(target))
                    }
                    "light" -> {
                        c.window.attributes = c.window.attributes.apply { screenBrightness = amount }
                        p.announce("亮度  " + (amount*100).roundToInt() + "%")
                    }
                    "sound" -> {
                        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        runCatching { audio.setStreamVolume(AudioManager.STREAM_MUSIC,(max*amount).roundToInt(),0) }
                        val pct = 100 * audio.getStreamVolume(AudioManager.STREAM_MUSIC) / max.coerceAtLeast(1)
                        p.announce("系统音量  $pct%")
                    }
                }
            }
            MotionEvent.ACTION_UP -> {
                if (movement.isEmpty()) tap(e)
                if (movement == "seek" && canMove) p.jump(target)
                cancel()
            }
            MotionEvent.ACTION_CANCEL -> cancel()
        }
        return true
    }
    fun cancel() {
        p.ui.removeCallbacks(fast)
        if (movement == "hold") { p.updateRate(); p.announce("") }
        movement = ""
    }
}
