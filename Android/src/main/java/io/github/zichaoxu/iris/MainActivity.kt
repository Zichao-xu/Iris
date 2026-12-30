@file:Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")

package io.github.zichaoxu.iris

import android.app.Activity
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.text.format.Formatter
import android.view.*
import android.view.inputmethod.InputMethodManager
import android.widget.*
import java.util.concurrent.Executors

class MainActivity : Activity() {
    val television by lazy {
        (resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK) == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
            intent.hasCategory(Intent.CATEGORY_LEANBACK_LAUNCHER) ||
            !packageManager.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
    }
    val prefs by lazy { getSharedPreferences("player", MODE_PRIVATE) }
    val book by lazy { ServerBook(this) }
    private val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
    val canPick get() = picker.resolveActivity(packageManager) != null
    private val worker = Executors.newCachedThreadPool()
    private lateinit var root: FrameLayout
    private lateinit var browser: FrameLayout
    private var login: Login? = null
    private var player: Player? = null
    private var location: Folder? = null
    private var origin: Folder? = null
    private var request = 0
    private var pending: Source? = null
    private var forcedPortrait = false

    private class Folder(val storage: Source, val entry: Entry, val parent: Folder?, val entries: List<Entry>) {
        var selected = 0
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        browser = FrameLayout(this)
        root.addView(browser, MATCH, MATCH)
        root.setOnApplyWindowInsetsListener { _, insets ->
            if (Build.VERSION.SDK_INT >= 30) {
                val edges = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
                placeEdges(edges.left,edges.top,edges.right,edges.bottom)
                login?.keyboard(insets.isVisible(WindowInsets.Type.ime()))
            } else {
                placeEdges(insets.systemWindowInsetLeft, insets.systemWindowInsetTop,
                    insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
                login?.keyboard(insets.systemWindowInsetBottom > insets.stableInsetBottom)
            }
            insets
        }
        setContentView(root)
        render()
        if (state == null) login?.autoconnect()
        if (Build.VERSION.SDK_INT >= 33) onBackInvokedDispatcher.registerOnBackInvokedCallback(
            android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT) { back() }
    }

    private fun placeEdges(left: Int, top: Int, right: Int, bottom: Int) {
        browser.setPadding(left,top,right,bottom)
        player?.safeArea(left,top,right,bottom)
    }
    private fun orient() {
        root.requestApplyInsets()
        val home = location == null && player == null
        if (!television && resources.configuration.smallestScreenWidthDp >= 600) {
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        } else {
            requestedOrientation = when {
                television -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                home || (forcedPortrait && !browser.isShown) -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                browser.isShown || prefs.getBoolean("player.landscape", true) -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                else -> ActivityInfo.SCREEN_ORIENTATION_USER
            }
        }
        if (Build.VERSION.SDK_INT >= 30) {
            val controller = window.insetsController
            if (home && !television) controller?.show(WindowInsets.Type.systemBars())
            else {
                controller?.hide(WindowInsets.Type.systemBars())
                controller?.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else window.decorView.systemUiVisibility = if (home && !television) View.SYSTEM_UI_FLAG_VISIBLE
            else View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
    }

    fun rotate() { forcedPortrait = !forcedPortrait; orient() }
    fun autoLandscape() { forcedPortrait = false; orient() }
    fun pickFolder() {
        try { startActivityForResult(picker, 1) }
        catch (_: Exception) { login?.report("这台设备没有系统文件选择器，请使用 WebDAV") }
    }
    fun pickSubtitle() {
        try {
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), 2)
        } catch (_: Exception) { Toast.makeText(this, "没有可用的系统文件选择器", Toast.LENGTH_LONG).show() }
    }
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        super.onActivityResult(code, result, data)
        if (result != RESULT_OK) return
        val uri = data?.data ?: return
        when (code) {
            1 -> {
                val local = Local(contentResolver, uri)
                load(local, local.root, null)
            }
            2 -> player?.importSubtitle(uri)
        }
    }

    fun connect(server: Server, secret: String, remember: Boolean) {
        if (pending != null) return
        val storage = WebDav(server.address, server.user, secret)
        load(storage, storage.root, null, connecting = true) { book.save(server, secret, remember) }
    }
    fun forgot(server: Server) {
        if (origin?.storage?.identity == WebDav(server.address, server.user, "").identity) origin = null
    }
    private fun cancel() {
        ++request
        pending?.cancel()
        pending = null
    }
    private fun load(storage: Source, entry: Entry, parent: Folder?, connecting: Boolean = false, save: (() -> Unit)? = null) {
        cancel()
        val ticket = request
        pending = storage
        getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(root.windowToken, 0)
        val busy = column().apply {
            gravity = Gravity.CENTER
            pad(20)
            addView(ProgressBar(context))
            row(label(if (connecting) "正在连接…" else "正在读取目录", 16).apply { gravity = Gravity.CENTER }, 12)
            row(action(if (connecting) "返回登录页" else "取消") { back() }, 12)
        }
        if (connecting && player == null) replace(busy) else panel(busy, entry.name, parent != null)
        worker.execute {
            val result = runCatching {
                val all = storage.list(entry)
                val visible = all.filter { !it.name.startsWith(".") && (it.directory || it.video) }
                    .sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.name })
                val single = visible.singleOrNull()?.takeIf { it.directory }
                val mounted = if (connecting && single != null && all.any { it.name == ".iris-subtitles" && it.directory })
                    single.takeIf { runCatching { storage.list(it).any(Entry::bdmv) }.getOrDefault(false) } else null
                Folder(storage, entry, parent, visible) to mounted
            }
            runOnUiThread {
                if (ticket != request) return@runOnUiThread
                pending = null
                result.fold({ (folder, mounted) ->
                    if (runCatching { save?.invoke() }.isFailure) {
                        render("无法更新密码保存设置，请解锁设备后重试")
                        return@runOnUiThread
                    }
                    login = null
                    if (mounted != null) {
                        location = null
                        play(storage, mounted)
                    } else {
                        location = folder
                        render()
                    }
                }, { cause ->
                    val message = when (cause) {
                        is SourceError -> cause.description
                        is javax.net.ssl.SSLException -> "这台服务器的证书不受信任"
                        is SecurityException -> "没有读取权限，请重新选择文件夹"
                        else -> "连不上这个地址，请检查地址、端口，以及设备是否在同一个网络"
                    }
                    if (location == null) render(message)
                    else panel(column().apply {
                        row(label(message, 15).apply { pad(12) })
                        row(action("重试") { load(storage, entry, parent) })
                    }, entry.name, true, backAction = { render() })
                })
            }
        }
    }

    private fun replace(view: View) {
        browser.removeAllViews()
        browser.visible(true)
        browser.addView(view, MATCH, MATCH)
        player?.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
        player?.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        orient()
        if (television) view.post { if (view.isShown) view.restoreDefaultFocus() }
    }

    private fun render(problem: String? = null) {
        val current = location
        if (current == null) {
            val form = login ?: Login(this, player != null).also { login = it }
            (form.parent as? ViewGroup)?.removeView(form)
            if (player == null) replace(form) else panel(form, "添加 NAS", false)
            if (problem != null) form.report(problem)
            return
        }
        val disc = current.entries.any(Entry::bdmv)
        val heading = when {
            current.parent == null -> "片源"
            disc -> "光盘文件"
            else -> current.entry.name
        }
        val list = ListView(this).apply {
            divider = null
            pad(8)
            selector = surface(0xff243c55.toInt(), 12, 0xffaed6ff.toInt())
            if (disc) {
                val first = FrameLayout(context).apply { addView(sourceRow(Glyph.PLAY,"播放蓝光原盘","")) }
                addHeaderView(first,null,true)
                val ticket = request
                val metadata = current.storage.session()
                worker.execute {
                    val title = runCatching {
                        val id = Identity.read(metadata,current.entry)
                        if (id.title != null) Catalog.read(metadata,id,-1,longArrayOf()).title else null
                    }.getOrNull()
                    if (title != null) runOnUiThread {
                        if (ticket == request && location === current && first.isAttachedToWindow) {
                            first.removeAllViews()
                            first.addView(sourceRow(Glyph.PLAY,title,"播放蓝光原盘"))
                        }
                    }
                }
            }
            if (current.entries.isEmpty()) addHeaderView(label("此目录没有蓝光原盘或可播放的视频", 15, MUTED)
                .apply { pad(16) }, null, false)
            adapter = object : BaseAdapter() {
                override fun getCount() = current.entries.size
                override fun getItem(i: Int) = current.entries[i]
                override fun getItemId(i: Int) = i.toLong()
                override fun getView(i: Int, recycled: View?, parent: ViewGroup): View {
                    val item = getItem(i)
                    val detail = if (item.video && item.size > 0) Formatter.formatFileSize(context, item.size) else ""
                    return sourceRow(if (item.directory) Glyph.FOLDER else Glyph.FILM, item.name, detail)
                }
            }
            isFocusedByDefault = true
            setSelection(current.selected)
            setOnItemClickListener { _, _, index, _ ->
                current.selected = index
                if (disc && index == 0) play(current.storage, current.entry)
                else {
                    val item = current.entries[index - headerViewsCount]
                    if (item.directory) load(current.storage, item, current)
                    else play(current.storage, item)
                }
            }
        }
        panel(list, heading, true, reload = { load(current.storage, current.entry, current.parent) })
    }

    private fun sourceRow(icon: Glyph, title: String, detail: String) = line().apply {
        pad(8, 7)
        minimumHeight = dp(if (television) 62 else 48)
        addView(Symbol(context, icon), dp(28), dp(30))
        flex(column().apply {
            pad(10, 0)
            row(label(title, if (television) 20 else 16, bold = true).apply {
                maxLines = 2; ellipsize = android.text.TextUtils.TruncateAt.END
            })
            if (detail.isNotEmpty()) row(label(detail, if (television) 15 else 12, MUTED), 3)
        })
        if (icon == Glyph.FOLDER) addView(Symbol(context, Glyph.RIGHT, 14).apply { tint = MUTED }, dp(18), dp(24))
    }

    private fun panel(body: View, name: String, parent: Boolean, reload: (() -> Unit)? = null, backAction: () -> Unit = { back() }) {
        val header = line().apply {
            pad(0, 4)
            if (parent) addView(icon(Glyph.LEFT, "上一级", backAction))
            flex(label(name, if (television) 21 else 17, bold = true).apply {
                oneLine(); pad(if (parent) 2 else 16, 0)
            })
            if (reload != null) addView(icon(Glyph.RETRY, "刷新", reload))
            if (player != null) addView(icon(Glyph.CLOSE, "收起片源") { hideBrowser() })
        }
        val card = column().apply {
            background = surface(0xee262628.toInt(), 24, 0x20ffffff)
            clipToOutline = true
            isClickable = true
            row(header)
            row(View(context).apply { setBackgroundColor(0x30ffffff) }, height = 1)
            row(body)
        }
        val surface = line().apply {
            if (television) pad(TV_SIDE, TV_TOP) else pad(12)
            if (player != null) {
                setBackgroundColor(0x3d000000)
                setOnClickListener { hideBrowser() }
            }
            addView(if (player == null) DiscArt(context) else View(context), LinearLayout.LayoutParams(0, MATCH, 1f))
            addView(card, LinearLayout.LayoutParams(dp(if (television) 486 else 354), WRAP))
            addOnLayoutChangeListener { v, _, _, _, _, _, _, _, _ ->
                val w = minOf(dp(if (television) 486 else 354), v.width - v.paddingLeft - v.paddingRight)
                if (w > 0 && card.layoutParams.width != w) card.layoutParams = card.layoutParams.apply { width = w }
            }
        }
        replace(surface)
    }

    fun browse() { if (pending == null) render() }
    private fun hideBrowser() {
        cancel()
        login?.mask()
        browser.visible(false)
        browser.removeAllViews()
        player?.apply {
            descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
            requestFocus()
        }
        orient()
    }
    fun versions(item: Entry): List<Entry> {
        val (title,height) = item.version ?: return emptyList()
        return origin?.entries.orEmpty().filter {
            val version = it.version
            version != null && version.first == title && version.second != height
        }.sortedByDescending { it.version?.second }
    }
    fun changeVersion(old: Player, item: Entry) {
        if (old !== player || browser.isShown) return
        location = origin
        play(old.source, item, old.position(), old.paused)
    }

    fun restart(old: Player, beginning: Boolean = false) {
        if (old !== player || browser.isShown) return
        location = origin
        val key = old.identity?.key
        if (beginning && key != null) prefs.edit().remove((if (old.item.directory) "disc." else "file.") + key).apply()
        play(old.source,old.item)
    }
    private fun play(storage: Source, item: Entry, startAt: Long? = null, paused: Boolean = false) {
        player?.let { it.close(); root.removeView(it) }
        origin = location
        login = null
        forcedPortrait = false
        val screen = Player(this, storage.session(), item, startAt, paused)
        player = screen
        root.addView(screen, 0, FrameLayout.LayoutParams(MATCH, MATCH))
        hideBrowser()
        screen.start()
    }
    val hasDirectory get() = origin != null
    fun leavePlayer(home: Boolean = false) {
        cancel()
        player?.let { it.close(); root.removeView(it) }
        player = null
        login = null
        location = if (home) null else origin
        origin = null
        render()
    }

    private fun back() {
        when {
            pending != null -> { cancel(); render() }
            !browser.isShown && player != null -> if (player?.dismissControls() != true) leavePlayer()
            location != null -> { location = location?.parent; render() }
            player != null -> hideBrowser()
            else -> finish()
        }
    }
    override fun onBackPressed() = back()
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (!browser.isShown && player?.key(event) == true) return true
        return super.dispatchKeyEvent(event)
    }
    override fun onPause() { login?.mask(); player?.suspendVideo(); super.onPause() }
    override fun onResume() { super.onResume(); player?.resumeVideo() }
    override fun onDestroy() {
        cancel()
        player?.close()
        worker.shutdownNow()
        super.onDestroy()
    }
}
private val Entry.bdmv get() = directory && name.equals("BDMV", true)
