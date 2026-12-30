package io.github.zichaoxu.iris

import android.graphics.Color
import android.graphics.PointF
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.widget.*
import kotlin.math.abs
import kotlin.math.hypot

/** Drag and dock the same remote independently in each orientation. */
class Remote(private val p: Player) : FrameLayout(p.activity) {
    enum class Mode { DOT, MINI, FULL, QUICK }
    private val c = p.activity
    private val prefs get() = c.prefs
    private val axis get() = if (width > height) "remote.wide" else "remote.tall"
    private var mode = Mode.DOT
    private var lastMenu = false
    private var visiblePopup = false
    private var automatic = false
    private var body: View? = null
    private val pin get() = prefs.getBoolean("remote.pin",false)
    val enabled get() = prefs.getBoolean("remote.enabled",true)
    private val right get() = prefs.getBoolean("$axis.right",true)
    val expanded get() = mode != Mode.DOT
    private val fade = Runnable {
        if (mode == Mode.DOT) body?.let {
            val fadeX = if (right) width - it.width - c.dp(8) + it.width/3f else c.dp(8) - it.width/3f
            it.animate().alpha(.32f).x(fadeX).start()
        }
    }
    init {
        addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> dock() }
    }
    fun refresh() {
        val menu = p.inMenu
        val canShow = !c.television && !p.closed && !p.locked && !p.panels.open &&
            !p.opening && !p.ended && p.state?.menus == true && (enabled || expanded)
        visible(canShow)
        if (!canShow) return
        if (menu && !lastMenu && enabled && !expanded) {
            automatic = true
            show(Mode.MINI)
        } else if (!menu && lastMenu && automatic && !pin) show(Mode.DOT)
        else if (body == null || visiblePopup != (p.state?.popup == true)) show(mode)
        lastMenu = menu
        if (!menu) automatic = false
        dock()
    }

    fun show(next: Mode) {
        p.ui.removeCallbacks(fade)
        mode = next
        visiblePopup = p.state?.popup == true
        if (mode == Mode.DOT || mode == Mode.QUICK) automatic = false
        removeAllViews()
        if (expanded) addView(View(c).apply { setOnClickListener { show(Mode.DOT) } }, MATCH,MATCH)
        val control = if (!expanded) c.icon(Glyph.REMOTE,"悬浮遥控器") { show(Mode.MINI) }.apply {
            background = c.surface(0xca39393d.toInt(),22,0x33ffffff)
            alpha = .85f
            drag(this,true)
        } else pad()
        body = control
        val width = c.dp(when (mode) { Mode.DOT -> 44; Mode.MINI -> 192; Mode.FULL -> 236; Mode.QUICK -> 264 })
        addView(control,LayoutParams(width,WRAP))
        control.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> dock() }
        visible(enabled || expanded)
        if (!expanded) p.ui.postDelayed(fade,Player.CONTROL_DELAY)
    }

    fun dock() {
        val v = body ?: return
        if (!isShown || v.width == 0) return
        val margin = c.dp(8)
        val covered = if (p.controlsShown && p.hud.bottom.isShown && !expanded) p.hud.bottom.height else 0
        val fraction = prefs.getFloat("$axis.y",if(width > height) .5f else 1f)
        v.x = (if (right) width - v.width - margin else margin).toFloat()
        v.y = (height*fraction - v.height/2).coerceIn(margin.toFloat(), maxOf(margin,height - covered - v.height - margin).toFloat())
        if (!expanded && right && p.hud.lock.isShown) {
            val lock = p.hud.lock
            lock.translationX = if (v.y < lock.bottom && v.y + v.height > lock.top) -v.width.toFloat() else 0f
        } else p.hud.lock.translationX = 0f
    }

    private fun drag(view: View, dot: Boolean) {
        val down = PointF()
        val origin = PointF()
        var moved = false
        val hold = Runnable { if (dot && !moved) show(Mode.QUICK) }
        view.setOnTouchListener { _, e ->
            val v = body ?: return@setOnTouchListener true
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    p.ui.removeCallbacks(fade)
                    v.animate().cancel(); v.alpha = 1f
                    dock()
                    down.set(e.rawX,e.rawY); origin.set(v.x,v.y); moved = false
                    if (dot) view.postDelayed(hold,ViewConfiguration.getLongPressTimeout().toLong())
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX-down.x; val dy = e.rawY-down.y
                    if (hypot(dx,dy) > ViewConfiguration.get(c).scaledTouchSlop) moved = true
                    if (moved) {
                        view.removeCallbacks(hold)
                        v.x = origin.x+dx; v.y = origin.y+dy
                    }
                }
                MotionEvent.ACTION_UP,MotionEvent.ACTION_CANCEL -> {
                    view.removeCallbacks(hold)
                    if (e.actionMasked == MotionEvent.ACTION_UP && moved) {
                        prefs.edit().putBoolean("$axis.right",v.x + v.width/2 > width/2)
                            .putFloat("$axis.y",((v.y+v.height/2)/height.coerceAtLeast(1)).coerceIn(0f,1f)).apply()
                        dock()
                    } else if (dot && e.actionMasked == MotionEvent.ACTION_UP && !expanded) view.performClick()
                    else dock()
                    if (!expanded) p.ui.postDelayed(fade,Player.CONTROL_DELAY)
                }
            }
            true
        }
    }
    private fun direction(icon: Glyph, name: String,key: Disc.Key) = c.icon(icon,name) { p.disc?.key(key) }
    private fun pad(): View {
        val box = c.column().apply {
            setPadding(c.dp(8),0,c.dp(8),c.dp(8))
            background = c.surface(0xe135353a.toInt(),22,0x24ffffff)
            isClickable = true
        }
        box.row(c.line().apply {
            addView(c.icon(Glyph.PIN,"固定") { prefs.edit().putBoolean("remote.pin",!pin).apply(); show(mode) }
                .apply { tint = if (pin) BLUE else Color.WHITE })
            flex(FrameLayout(c).apply {
                minimumHeight = c.dp(44)
                addView(View(c).apply { background = c.surface(MUTED,3) },LayoutParams(c.dp(44),c.dp(5),Gravity.CENTER))
                drag(this,false)
            })
            addView(c.icon(Glyph.CLOSE,"收起") { show(Mode.DOT) })
        })
        val content = c.column().apply { gravity = Gravity.CENTER_HORIZONTAL }
        val swipe = prefs.getBoolean("remote.swipe",false)
        fun open(page: Page) { show(Mode.DOT); p.panels.show(page) }
        if (mode == Mode.QUICK) {
            content.addView(c.label("观影快捷设置",17,bold=true))
            if (p.tracks.commentary != null) {
                content.row(c.action("恢复正片") { p.tracks.select("auto"); show(Mode.DOT) })
                if (p.tracks.hasFilm) {
                    val settings = p.tracks.layout
                    content.row(c.setting("双字幕",settings.optBoolean("show",true)) {
                        settings.put("show",it); p.tracks.recompose(); show(Mode.QUICK)
                    })
                    if (settings.optBoolean("show",true)) content.row(c.setting("正片置顶",settings.optBoolean("upper")) {
                        settings.put("upper",it); p.tracks.recompose()
                    })
                }
                content.row(c.action("字幕样式") { open(Page.PAIR) })
            } else {
                p.tracks.choices.filter { it.commentary }.forEach { choice ->
                    content.row(c.action("角色评论模式 · " + choice.title) {
                        p.tracks.choose(choice,true); show(Mode.DOT)
                    })
                }
                content.row(c.action("字幕设置") { open(Page.SUBS) })
            }
            content.row(c.action("音轨设置") { open(Page.AUDIO) })
            content.row(c.setting("悬浮遥控器",enabled) {
                prefs.edit().putBoolean("remote.enabled",it).apply(); show(Mode.DOT)
            })
            content.row(c.setting("手势方向板",swipe) { prefs.edit().putBoolean("remote.swipe",it).apply() })
            content.row(c.action("返回方向键") { show(Mode.MINI) })
        } else {
            if (swipe) {
                val field = c.label("滑动选方向\n轻点确定 · 长按设置",14).apply {
                    gravity = Gravity.CENTER
                    background = c.surface(0x19ffffff)
                }
                val point = PointF()
                field.setOnTouchListener { _,e ->
                    if (e.action == MotionEvent.ACTION_DOWN) point.set(e.x,e.y)
                    if (e.action == MotionEvent.ACTION_UP) {
                        val dx=e.x-point.x; val dy=e.y-point.y
                        if (hypot(dx,dy)<ViewConfiguration.get(c).scaledTouchSlop) {
                            if (e.eventTime-e.downTime >= ViewConfiguration.getLongPressTimeout()) show(Mode.QUICK)
                            else p.disc?.key(Disc.Key.ENTER)
                        } else p.disc?.key(if (abs(dx)>abs(dy)) {
                            if (dx>0) Disc.Key.RIGHT else Disc.Key.LEFT
                        } else if (dy>0) Disc.Key.DOWN else Disc.Key.UP)
                    }
                    true
                }
                content.row(field,height=c.dp(132))
            } else {
                content.addView(direction(Glyph.UP,"上",Disc.Key.UP))
                content.addView(c.line().apply {
                    addView(direction(Glyph.LEFT,"左",Disc.Key.LEFT))
                    addView(direction(Glyph.CHECK,"确定",Disc.Key.ENTER).apply { background = c.surface(0x40ffffff,22,interactive=true) })
                    addView(direction(Glyph.RIGHT,"右",Disc.Key.RIGHT))
                })
                content.addView(direction(Glyph.DOWN,"下",Disc.Key.DOWN))
            }
            content.addView(c.line().apply {
                addView(direction(Glyph.DISC,"主菜单",Disc.Key.TOP))
                if (visiblePopup) addView(direction(Glyph.MENU,"弹出或关闭菜单",Disc.Key.POPUP))
                addView(c.icon(Glyph.SLIDERS,"观影快捷设置") { show(Mode.QUICK) })
                addView(c.icon(Glyph.NUMBER,"数字键") { show(if (mode == Mode.FULL) Mode.MINI else Mode.FULL) })
            })
            if (mode == Mode.FULL) for (row in 0..1) content.row(c.line().apply {
                for (i in 1..5) {
                    val n = (row*5+i)%10
                    flex(c.action("$n") { p.disc?.key(Disc.Key.entries[Disc.Key.ZERO.ordinal+n]) })
                }
            })
        }
        box.row(ScrollView(c).apply { addView(content,MATCH,WRAP) })
        return box
    }
}
