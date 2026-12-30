@file:Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")

package io.github.zichaoxu.iris

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.text.InputType
import android.text.format.Formatter
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.*
import java.util.concurrent.Executors

const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT
const val WRAP = ViewGroup.LayoutParams.WRAP_CONTENT
const val ACCENT = 0xffb3d4ff.toInt()
const val MUTED = 0xffa7afbc.toInt()

// Keep TV text and actions inside the 5% overscan margin of Android TV's 960 × 540 dp canvas.
const val TV_SIDE = 48
const val TV_TOP = 27

fun Context.dp(value: Int) = (resources.displayMetrics.density * value).toInt()
fun Context.label(title: String, size: Int = 16, color: Int = Color.WHITE) = TextView(this).apply {
    text = title
    textSize = size.toFloat()
    setTextColor(color)
}
fun Context.action(title: String, primary: Boolean = false, click: () -> Unit) = Button(this).apply {
    text = title
    isAllCaps = false
    textSize = 15f
    minWidth = dp(48)
    minHeight = dp(48)
    setPadding(dp(14), 0, dp(14), 0)
    val states = arrayOf(intArrayOf(android.R.attr.state_pressed),
        intArrayOf(android.R.attr.state_focused), intArrayOf())
    setTextColor(ColorStateList(states, intArrayOf(Color.WHITE, Color.BLACK,
        if (primary) Color.BLACK else Color.WHITE)))
    val normal = if (primary) ACCENT else 0xe6292e38.toInt()
    background = GradientDrawable().apply {
        cornerRadius = dp(14).toFloat()
        color = ColorStateList(states, intArrayOf(0xff416487.toInt(), Color.WHITE, normal))
        setStroke(dp(2), ColorStateList(states, intArrayOf(ACCENT, ACCENT, Color.TRANSPARENT)))
    }
    setOnClickListener { click() }
}

class MainActivity : Activity() {
    val television by lazy {
        (resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK) == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
            intent.hasCategory(Intent.CATEGORY_LEANBACK_LAUNCHER) ||
            !packageManager.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
    }
    private val work = Executors.newSingleThreadExecutor()
    private lateinit var root: FrameLayout
    private lateinit var login: ScrollView
    private lateinit var error: TextView
    private lateinit var password: EditText
    private var source: Source? = null
    private var player: Player? = null
    private val stack = mutableListOf<View>()
    private var loading = false
    private var request = 0

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (television) {
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            if (Build.VERSION.SDK_INT >= 30) {
                window.insetsController?.hide(WindowInsets.Type.systemBars())
                window.insetsController?.systemBarsBehavior =
                    android.view.WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            } else {
                window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_FULLSCREEN or
                    View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            }
        }
        root = FrameLayout(this)
        root.setOnApplyWindowInsetsListener { view, insets ->
            if (Build.VERSION.SDK_INT >= 30) {
                val edges = insets.getInsets(WindowInsets.Type.systemBars() or
                    WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
                view.setPadding(edges.left, edges.top, edges.right, edges.bottom)
            } else {
                view.setPadding(insets.systemWindowInsetLeft, insets.systemWindowInsetTop,
                    insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
            }
            insets
        }
        setContentView(root)
        login = home()
        show(login)
        if (Build.VERSION.SDK_INT >= 33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(
                android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT) { back() }
        }
    }

    private fun show(view: View) {
        if (television) root.getChildAt(0)?.let { page -> page.tag = page.findFocus() }
        root.removeAllViews()
        root.addView(view, MATCH, MATCH)
        if (television && view !is Player) {
            view.post {
                if (view.parent === root && (view.tag as? View)?.requestFocus() != true) {
                    view.restoreDefaultFocus()
                }
            }
        }
    }

    private fun home(): ScrollView {
        val form = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            if (!television) setPadding(dp(24), dp(32), dp(24), dp(32))
        }
        fun row(view: View, gap: Int = 12) {
            form.addView(view, LinearLayout.LayoutParams(MATCH, WRAP).apply { topMargin = dp(gap) })
        }
        val brand = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(ImageView(context).apply { setImageResource(R.drawable.iris) }, dp(64), dp(64))
            addView(label("Iris", 36).apply { setTypeface(typeface, Typeface.BOLD); setPadding(dp(12), 0, 0, 0) })
        }
        if (!television) row(brand, 0)
        row(label("连接 WebDAV", if (television) 24 else 21), if (television) 0 else 26)
        row(label("输入共享目录地址，建议使用 HTTPS 和只读账号。", if (television) 16 else 14, MUTED), 6)
        fun field(hintText: String, type: Int) = EditText(this).apply {
            hint = hintText
            setSingleLine()
            inputType = InputType.TYPE_CLASS_TEXT or type
            textSize = if (television) 18f else 16f
            imeOptions = EditorInfo.IME_ACTION_NEXT
            minHeight = dp(52)
            setHintTextColor(MUTED)
            setPadding(dp(16), 0, dp(16), 0)
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xff191c23.toInt())
                setStroke(dp(if (television) 2 else 1), ColorStateList(arrayOf(intArrayOf(android.R.attr.state_focused), intArrayOf()),
                    intArrayOf(ACCENT, 0xff323640.toInt())))
            }
            row(this)
        }
        val address = field("https://nas.example.com:5006/", InputType.TYPE_TEXT_VARIATION_URI)
        val user = field("用户名（可选）", InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS)
        password = field("密码（仅本次使用）", InputType.TYPE_TEXT_VARIATION_PASSWORD)
        address.isFocusedByDefault = television
        password.isSaveEnabled = false
        password.imeOptions = EditorInfo.IME_ACTION_DONE
        error = label("", 14, 0xffffb4a9.toInt()).apply { visibility = View.GONE }
        row(error)
        fun connect() {
            val url = address.text.toString().trim()
            val remote = try { WebDav(url, user.text.toString().trim(), password.text.toString()) }
                catch (_: IllegalArgumentException) { report("请输入有效的 WebDAV 地址，账号和密码请分开填写"); return }
            fun start() = browse(remote, remote.root)
            if (remote.cleartext) {
                android.app.AlertDialog.Builder(this).setTitle("使用明文连接？")
                    .setMessage("HTTP 会明文传输账号、密码和影片内容。请仅在可信网络中使用。")
                    .setNegativeButton("取消", null).setPositiveButton("继续") { _, _ -> start() }.show()
            } else start()
        }
        password.setOnEditorActionListener { _, action, event ->
            when {
                action == EditorInfo.IME_ACTION_DONE -> { connect(); true }
                event?.keyCode == KeyEvent.KEYCODE_ENTER -> {
                    if (event.action == KeyEvent.ACTION_UP) connect()
                    true
                }
                else -> false
            }
        }
        row(action("连接", true) { connect() }, 18)
        val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        val local = picker.resolveActivity(packageManager) != null
        if (local || !television) {
            row(action("打开本机文件夹") {
                try { startActivityForResult(picker, 1) }
                catch (_: android.content.ActivityNotFoundException) { report("这台设备没有系统文件选择器，请使用 WebDAV") }
            })
        }
        val help = "选择包含 BDMV 的文件夹，或播放 M2TS、MTS 和 TS 文件。仅支持未加密内容。"
        if (television) {
            val intro = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(0, 0, dp(TV_SIDE), 0)
                addView(brand)
                addView(label("蓝光原盘播放", 26).apply { setPadding(0, dp(28), 0, dp(12)) })
                addView(label(help, 17, MUTED).apply { setLineSpacing(0f, 1.25f) })
                if (!local) addView(label("电视没有系统文件选择器，可通过 WebDAV 连接 NAS。", 16, ACCENT)
                    .apply { setPadding(0, dp(18), 0, 0) })
            }
            val columns = LinearLayout(this).apply {
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(TV_SIDE), dp(TV_TOP), dp(TV_SIDE), dp(TV_TOP))
                addView(intro, LinearLayout.LayoutParams(0, WRAP, 1f))
                addView(form, LinearLayout.LayoutParams(0, WRAP, 1.2f))
            }
            return ScrollView(this).apply {
                descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
                isFillViewport = true
                addView(columns, MATCH, WRAP)
            }
        }
        row(label(help, 13, MUTED), 18)
        val center = FrameLayout(this).apply {
            addView(form, FrameLayout.LayoutParams(MATCH, WRAP, Gravity.CENTER))
            addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
                val width = minOf(view.width, dp(500))
                if (form.layoutParams.width != width) form.layoutParams = form.layoutParams.apply { this.width = width }
            }
        }
        return ScrollView(this).apply { isFillViewport = true; addView(center, MATCH, WRAP) }
    }

    private fun report(message: String) {
        error.text = message
        error.visibility = View.VISIBLE
        error.post { error.requestRectangleOnScreen(android.graphics.Rect(0, 0, error.width, error.height)) }
    }

    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        super.onActivityResult(code, result, data)
        if (code != 1 || result != RESULT_OK) return
        val local = Local(contentResolver, data?.data ?: return)
        browse(local, local.root)
    }

    private fun browse(storage: Source, folder: Entry) {
        getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(root.windowToken, 0)
        error.visibility = View.GONE
        source = storage
        loading = true
        val ticket = ++request
        show(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            addView(ProgressBar(context))
            addView(label("正在读取文件夹…", 16).apply { setPadding(0, dp(18), 0, dp(20)) })
            addView(action("取消") { back() })
        })
        work.execute {
            val result = runCatching {
                storage.list(folder).filter { it.directory || it.video }
                    .sortedWith(compareByDescending<Entry> { it.directory }.thenBy { it.name.lowercase() })
            }
            runOnUiThread {
                if (ticket != request) return@runOnUiThread
                loading = false
                result.fold({ entries ->
                    password.text.clear()
                    val page = directory(storage, folder, entries)
                    stack.add(page)
                    show(page)
                }, { exception ->
                    val message = (exception as? SourceError)?.description ?: when (exception) {
                        is javax.net.ssl.SSLException -> "无法验证安全连接，请检查 HTTPS 证书和端口"
                        is SecurityException -> "没有读取权限，请重新选择文件夹"
                        else -> "无法读取文件夹，请检查地址、网络和权限"
                    }
                    show(stack.lastOrNull() ?: login)
                    if (stack.isEmpty()) { source = null; report(message) }
                    else Toast.makeText(this, message, Toast.LENGTH_LONG).show()
                })
            }
        }
    }

    private fun directory(storage: Source, folder: Entry, entries: List<Entry>): View {
        val page = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            if (television) setPadding(dp(TV_SIDE), dp(TV_TOP), dp(TV_SIDE), dp(TV_TOP))
            else setPadding(dp(20), dp(18), dp(20), 0)
        }
        val title = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(action("返回") { back() })
            addView(label(folder.name, if (television) 24 else 21).apply {
                setSingleLine(); ellipsize = android.text.TextUtils.TruncateAt.END
                setPadding(dp(16), 0, dp(16), 0)
            }, LinearLayout.LayoutParams(0, WRAP, 1f))
        }
        page.addView(title, MATCH, WRAP)
        val disc = entries.any { it.directory && it.name.equals("BDMV", true) }
        if (disc) {
            val start = action("播放蓝光原盘", true) { play(storage, folder) }
            start.isFocusedByDefault = television
            if (television) title.addView(start)
            else page.addView(start, LinearLayout.LayoutParams(MATCH, WRAP).apply { topMargin = dp(20) })
        }
        if (entries.isEmpty()) page.addView(label("这里没有文件夹或可播放的视频", 16, MUTED)
            .apply { gravity = Gravity.CENTER }, MATCH, MATCH)
        else page.addView(ListView(this).apply {
            setPadding(0, dp(12), 0, 0)
            if (television) {
                isFocusedByDefault = !disc
                selector = GradientDrawable().apply {
                    cornerRadius = dp(12).toFloat()
                    setColor(0xff243c55.toInt())
                    setStroke(dp(2), ACCENT)
                }
                divider = null
            }
            adapter = object : BaseAdapter() {
                override fun getCount() = entries.size
                override fun getItem(i: Int) = entries[i]
                override fun getItemId(i: Int) = i.toLong()
                override fun getView(i: Int, recycled: View?, parent: ViewGroup): View {
                    val line = recycled as? LinearLayout ?: LinearLayout(context).apply {
                        orientation = LinearLayout.VERTICAL
                        setPadding(dp(10), dp(14), dp(10), dp(14))
                        addView(label("", if (television) 20 else 17).apply { maxLines = 2; ellipsize = android.text.TextUtils.TruncateAt.END })
                        addView(label("", if (television) 15 else 13, MUTED))
                    }
                    val item = entries[i]
                    (line.getChildAt(0) as TextView).text = item.name
                    (line.getChildAt(1) as TextView).text = when {
                        item.directory -> "文件夹  ›"
                        item.size > 0 -> "视频  ·  " + Formatter.formatFileSize(context, item.size)
                        else -> "视频"
                    }
                    return line
                }
            }
            setOnItemClickListener { _, _, i, _ ->
                val item = entries[i]
                if (item.directory) browse(storage, item) else play(storage, item)
            }
        }, MATCH, MATCH)
        return page
    }

    private fun play(storage: Source, item: Entry) {
        val screen = Player(this, storage, item) { leavePlayer() }
        player = screen
        show(screen)
        screen.start()
    }

    private fun leavePlayer() {
        player?.close()
        player = null
        show(stack.last())
    }

    private fun back() {
        when {
            player != null -> {
                if (player?.dismissControls() != true) leavePlayer()
                return
            }
            loading -> { ++request; loading = false; source?.cancel() }
            stack.isNotEmpty() -> stack.removeAt(stack.lastIndex)
            else -> { finish(); return }
        }
        if (stack.isEmpty()) { source?.cancel(); source = null }
        show(stack.lastOrNull() ?: login)
    }

    override fun onBackPressed() = back()
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (player?.key(event) == true) return true
        return super.dispatchKeyEvent(event)
    }

    override fun onPause() { player?.pause(); super.onPause() }
    override fun onDestroy() {
        ++request
        player?.close()
        source?.cancel()
        work.shutdownNow()
        super.onDestroy()
    }
}
