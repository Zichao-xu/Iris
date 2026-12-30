package io.github.zichaoxu.iris

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.*
import android.graphics.drawable.GradientDrawable
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.*
import androidx.core.graphics.PathParser

const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT
const val WRAP = ViewGroup.LayoutParams.WRAP_CONTENT
const val BLUE = 0xff0a84ff.toInt()
const val MUTED = 0xffadadb4.toInt()
const val FIELD = 0xff292929.toInt()
// Android TV overscan margins on a 960 × 540 dp canvas.
const val TV_SIDE = 48
const val TV_TOP = 27

fun Context.dp(value: Int) = (resources.displayMetrics.density * value + .5f).toInt()
fun View.pad(x: Int, y: Int = x) = setPadding(context.dp(x), context.dp(y), context.dp(x), context.dp(y))
fun View.visible(show: Boolean) { visibility = if (show) View.VISIBLE else View.GONE }
fun Context.line() = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
fun Context.column() = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
fun LinearLayout.row(child: View, gap: Int = 0, height: Int = WRAP) =
    addView(child, LinearLayout.LayoutParams(MATCH, height).apply { topMargin = context.dp(gap) })
fun LinearLayout.flex(child: View, weight: Float = 1f) =
    addView(child, if (orientation == LinearLayout.HORIZONTAL) LinearLayout.LayoutParams(0, WRAP, weight)
        else LinearLayout.LayoutParams(MATCH, 0, weight))
fun Context.label(title: String, size: Int = 16, color: Int = Color.WHITE, bold: Boolean = false) =
    TextView(this).apply {
        text = title
        textSize = size.toFloat()
        setTextColor(color)
        includeFontPadding = false
        if (bold) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    }
fun TextView.oneLine() { setSingleLine(); ellipsize = TextUtils.TruncateAt.MIDDLE }
private val states = arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf(android.R.attr.state_pressed),
    intArrayOf(android.R.attr.state_focused), intArrayOf())
fun Context.surface(fill: Int, radius: Int = 13, border: Int = 0, interactive: Boolean = false) =
    GradientDrawable().apply {
        cornerRadius = dp(radius).toFloat()
        if (interactive) {
            color = ColorStateList(states, intArrayOf(0x20ffffff, 0x664a8dcc, 0xff23436a.toInt(), fill))
            setStroke(dp(1), ColorStateList(states, intArrayOf(0, BLUE, 0xffaed6ff.toInt(), border)))
        } else {
            setColor(fill)
            if (border != 0) setStroke(dp(1), border)
        }
    }
fun View.pressable(onClick: () -> Unit) {
    isFocusable = true
    setOnClickListener { onClick() }
}
fun Context.action(title: String, primary: Boolean = false, click: () -> Unit) =
    label(title, if (primary) 17 else 16, bold = primary).apply {
        gravity = Gravity.CENTER
        minWidth = dp(44); minHeight = dp(if (primary) 48 else 44)
        pad(10, 0)
        setTextColor(ColorStateList(states, intArrayOf(0x73ffffff, Color.WHITE, Color.WHITE,
            if (primary) Color.BLACK else Color.WHITE)))
        background = surface(if (primary) Color.WHITE else 0, 13, interactive = true)
        pressable(click)
    }

fun Context.setting(title: String, checked: Boolean, note: String = "", change: (Boolean) -> Unit): View =
    line().apply {
        minimumHeight = dp(44)
        background = surface(0, 10, interactive = true)
        flex(column().apply {
            row(label(title, 16))
            if (note.isNotEmpty()) row(label(note, 12, MUTED), 3)
        })
        val control = Switch(context).apply {
            isChecked = checked
            isFocusable = false; isClickable = false
            thumbTintList = ColorStateList.valueOf(Color.WHITE)
            trackTintList = ColorStateList(arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()),
                intArrayOf(BLUE, 0xff57575c.toInt()))
            setOnCheckedChangeListener { _, value -> change(value) }
        }
        addView(control)
        pressable { control.toggle() }
    }

// Native vector controls on the same 44-point grid as the phone player.
enum class Glyph(val path: String, val solid: Boolean = false) {
    BACK("M20 12H4M11 5L4 12L11 19"), LEFT("M15 5L8 12L15 19"), RIGHT("M9 5L16 12L9 19"),
    UP("M5 15L12 8L19 15"), DOWN("M5 9L12 16L19 9"), CLOSE("M6 6L18 18M6 18L18 6"),
    PLUS("M4 12H20M12 4V20"), CHECK("M4 12L10 18L20 6"),
    SETTINGS("M9 4L10 2H14L15 4L17 5L20 5L22 9L20 11V13L22 15L20 19L17 19L15 20L14 22H10L9 20L7 19L4 19L2 15L4 13V11L2 9L4 5L7 5ZM16 12A4 4 0 1 1 8 12A4 4 0 1 1 16 12"),
    HISTORY("M3 10A9 9 0 1 1 4 17M2 5V10H7M12 7V12L16 14"),
    RETRY("M20 10A8 8 0 1 0 19 17M20 5V10H15"),
    EYE("M2 12Q12 -2 22 12Q12 26 2 12ZM15 12A3 3 0 1 1 9 12A3 3 0 1 1 15 12"),
    HIDDEN("M2 3L22 21M5 9L2 12Q8 20 15 18M9 6Q16 4 22 12L19 15"),
    FOLDER("M2 6Q2 4 4 4H9L12 7H20Q22 7 22 9V18Q22 20 20 20H4Q2 20 2 18ZM3 10H21"),
    FILM("M3 4H21V20H3ZM7 4V20M17 4V20M3 9H7M3 15H7M17 9H21M17 15H21M7 12H17"),
    PLAY("M6 3L21 12L6 21Z",true), PAUSE("M5 4H10V20H5ZM14 4H19V20H14Z",true),
    PREV("M4 5H7V19H4ZM19 5L7 12L19 19Z", true), NEXT("M17 5H20V19H17ZM5 5L17 12L5 19Z", true),
    EXPAND("M14 4H20V10M20 4L14 10M10 20H4V14M4 20L10 14"),
    FIT("M20 10H14V4M14 10L20 4M4 14H10V20M10 14L4 20"),
    ROUTE("M6 17H3V4H21V17H18M6 21L12 14L18 21Z"),
    ROTATE("M4 8H20V18H4ZM5 5Q12 -1 19 5M16 5H19V2M8 21H16"),
    LOCK("M5 10H19V21H5ZM8 10V7A4 4 0 1 1 16 7V10"),
    UNLOCK("M5 10H19V21H5ZM8 10V7A4 4 0 1 1 16 7"),
    MORE("M4 12h.1M12 12h.1M20 12h.1"),
    INFO("M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M12 7V7.2M10 11H12V17M10 17H14"),
    REMOTE("M9 2H15V9H22V15H15V22H9V15H2V9H9ZM12 12h.1"),
    DISC("M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12M15 12A3 3 0 1 1 9 12A3 3 0 1 1 15 12M5 12Q5 7 10 5"),
    PIN("M9 3H20L17 6L18 12L20 14H10L4 21L9 14H4L6 12L7 6L5 3Z"),
    SLIDERS("M3 6H9M13 6H21M10 4V8M3 12H14M18 12H21M15 10V14M3 18H6M10 18H21M7 16V20"),
    MENU("M3 4H21V20H3ZM7 9H17M7 13H17M7 17H12"),
    NUMBER("M9 3L6 21M18 3L15 21M3 9H22M2 15H21"),
    CIRCLE("M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12");
    val shape: Path by lazy { PathParser.createPathFromPathData(path)!! }
}

class Symbol(context: Context, symbol: Glyph, private val size: Int = 21) : View(context) {
    var glyph = symbol
        set(value) { field = value; invalidate() }
    var tint = Color.WHITE
        set(value) { field = value; invalidate() }
    private val pen = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        strokeJoin = Paint.Join.ROUND; strokeCap = Paint.Cap.ROUND
    }
    override fun onMeasure(w: Int, h: Int) = setMeasuredDimension(
        resolveSize(context.dp(44), w), resolveSize(context.dp(44), h))
    override fun onDraw(canvas: Canvas) {
        val scale = context.dp(size) / 24f
        canvas.translate(width / 2f - 12 * scale, height / 2f - 12 * scale)
        canvas.scale(scale, scale)
        pen.color = tint
        pen.strokeWidth = if (glyph == Glyph.MORE) 3.8f else 1.85f
        pen.style = if (glyph.solid) Paint.Style.FILL else Paint.Style.STROKE
        canvas.drawPath(glyph.shape, pen)
    }
}
fun Context.icon(glyph: Glyph, title: String, click: () -> Unit) = Symbol(this, glyph).apply {
    contentDescription = title
    background = surface(0, 22, interactive = true)
    pressable(click)
}

class DiscArt(context: Context) : View(context) {
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG)
    override fun onDraw(canvas: Canvas) {
        val unit = minOf(width, height).toFloat()
        val cx = width / 2f; val cy = height / 2f
        ink.shader = SweepGradient(cx, cy, intArrayOf(Color.BLACK, Color.WHITE, Color.GRAY,
            Color.BLACK, Color.WHITE, Color.GRAY, Color.BLACK), null)
        ink.style = Paint.Style.FILL; ink.alpha = 36
        canvas.drawCircle(cx, cy, unit * .4f, ink)
        ink.style = Paint.Style.STROKE; ink.alpha = 102; ink.strokeWidth = 1f
        canvas.drawCircle(cx, cy, unit * .4f, ink)
        ink.alpha = 56; ink.strokeWidth = unit * .012f
        canvas.drawCircle(cx, cy, unit * .354f, ink)
        ink.shader = null; ink.style = Paint.Style.FILL; ink.color = Color.BLACK
        canvas.drawCircle(cx, cy, unit * .22f, ink)
        ink.color = Color.WHITE; ink.textSize = unit * .115f
        ink.textAlign = Paint.Align.CENTER; ink.typeface = Typeface.create("sans-serif-medium", 0)
        canvas.drawText("Iris", cx, cy - (ink.ascent() + ink.descent()) / 2, ink)
    }
}
