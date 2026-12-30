package io.github.zichaoxu.iris

import android.app.AlertDialog
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.text.method.PasswordTransformationMethod
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.*
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

class Login(private val host: MainActivity, private val panel: Boolean) : ScrollView(host) {
    private val book get() = host.book
    private val tv = host.television && !panel
    private val form = host.column()
    private val brand = host.column()
    private val error = host.label("", 13, 0xffff625e.toInt())
    private val address = field("WebDAV 地址和端口", InputType.TYPE_TEXT_VARIATION_URI)
    private val user = field("用户名", InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS)
    private val password = field("密码", InputType.TYPE_TEXT_VARIATION_PASSWORD)
    // A remembered password must not become the editor's text, hint, saved state or autofill value.
    private val storedLine = host.label("",17).apply {
        setSingleLine(); gravity = Gravity.END or Gravity.CENTER_VERTICAL
        isSaveEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        setBackgroundColor(FIELD)
    }
    private val history = host.icon(Glyph.HISTORY, "连接历史") { historyMenu() }
    private val clear = host.icon(Glyph.CLOSE, "清空密码") { clearPassword() }
    private val eye = host.icon(Glyph.HIDDEN, "显示密码") { reveal(!revealed) }
    private val check = Symbol(host, Glyph.CHECK, 18)
    private val submit = host.action("连接", true) { connect() }
    private val secure = Switch(host)
    private var remember = true
    private var editing = false
    private var stored: String? = null
    private var revealed = false
    private val secret get() = stored ?: password.text.toString()
    private val scheme get() = if (secure.isChecked) "https://" else "http://"

    private fun field(name: String, kind: Int) = EditText(host).apply {
        setSingleLine()
        inputType = InputType.TYPE_CLASS_TEXT or kind
        setTextColor(Color.WHITE)
        textSize = 17f
        hint = name
        contentDescription = name
        setHintTextColor(0xff86868c.toInt())
        background = null
        pad(0)
        isSaveEnabled = false
        imeOptions = EditorInfo.IME_ACTION_NEXT or EditorInfo.IME_FLAG_NO_EXTRACT_UI
    }

    private fun group(field: EditText, vararg icons: View) = host.line().apply {
        minimumHeight = host.dp(if (panel) 44 else 52)
        setPadding(host.dp(16), 0, host.dp(6), 0)
        fun paint() {
            background = host.surface(FIELD, 13, if (tv && field.hasFocus()) BLUE else 0)
        }
        paint()
        field.onFocusChangeListener = OnFocusChangeListener { _, focused ->
            paint()
            if (field == password && !focused && !tv) reveal(false)
            refresh()
        }
        if (field === password) flex(FrameLayout(host).apply {
            addView(field,MATCH,host.dp(44))
            addView(storedLine,MATCH,host.dp(44))
        }) else flex(field)
        icons.forEach { addView(it) }
    }

    private fun observe(field: EditText, block: () -> Unit) {
        field.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) {
                if (!editing) { error.visible(false); block(); refresh() }
            }
        })
    }

    init {
        isFillViewport = true
        descendantFocusability = FOCUS_AFTER_DESCENDANTS
        if (!panel) background = GradientDrawable().apply {
            gradientType = GradientDrawable.RADIAL_GRADIENT
            setGradientCenter(.5f, 0f)
            gradientRadius = host.dp(590).toFloat()
            colors = intArrayOf(0xff252525.toInt(), 0xff090909.toInt())
        }
        brand.gravity = Gravity.CENTER_HORIZONTAL
        brand.addView(ImageView(host).apply {
            setImageResource(R.drawable.iris)
            background = host.surface(Color.BLACK,36)
            clipToOutline = true
        }, host.dp(72), host.dp(72))
        brand.row(host.label("Iris", 26, bold = true).apply { gravity = Gravity.CENTER }, 14)
        brand.setPadding(0, 0, 0, host.dp(32))
        if (!panel && !tv) {
            form.row(host.line().apply {
                gravity = Gravity.END
                addView(host.icon(Glyph.SETTINGS, "连接设置") { settings() })
            }, 10)
            form.row(brand, (resources.configuration.screenHeightDp * .036f).toInt().coerceAtMost(64))
        }
        val gap = if (panel) 8 else 10
        address.isFocusedByDefault = tv
        password.imeOptions = EditorInfo.IME_ACTION_GO or EditorInfo.IME_FLAG_NO_EXTRACT_UI
        password.importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
        password.setOnEditorActionListener { _, action, event ->
            if (event != null && event.keyCode != KeyEvent.KEYCODE_ENTER) false
            else if (action == EditorInfo.IME_ACTION_GO || event?.action == KeyEvent.ACTION_UP) {
                connect(); true
            } else event != null
        }
        history.tint = MUTED; clear.tint = MUTED; eye.tint = MUTED
        form.row(group(address, history))
        form.row(group(user), if (panel) gap else 18)
        form.row(group(password, clear, eye), gap)
        form.row(host.line().apply {
            val save = host.line().apply {
                background = host.surface(0, interactive = true)
                pressable { remember = !remember; refresh() }
                addView(check, host.dp(20), host.dp(44))
                addView(host.label("记住密码", 13, MUTED).apply { pad(6, 0) })
            }
            addView(save)
            flex(View(host))
            if (!panel) addView(host.action("忘记密码？") {
                mask()
                AlertDialog.Builder(host).setTitle("忘记密码？").setMessage("请在 NAS 管理页面重设账号密码，或联系管理员。")
                    .setPositiveButton("好", null).show()
            }.apply { textSize = 13f; setTextColor(MUTED); pad(0) })
        })
        form.row(host.line().apply {
            minimumHeight = host.dp(36)
            flex(host.label("HTTPS 安全访问", 17, MUTED))
            addView(secure)
            secure.isFocusable = false; secure.isClickable = false
            background = host.surface(0, interactive = true)
            pressable { secure.toggle() }
        }, if (panel) 0 else 8)
        error.visible(false)
        form.row(error, 6)
        form.row(submit, gap)
        if (!panel) {
            form.flex(View(host).apply { minimumHeight = host.dp(32) })
            form.row(host.line().apply {
                gravity = Gravity.CENTER
                addView(host.action("新建连接") { select(null); address.requestFocus() }.apply { setTextColor(MUTED) })
                addView(View(host), host.dp(16), 1)
                addView(host.action("连接帮助") { settings() }.apply { setTextColor(MUTED) })
            })
        }
        if (tv) {
            val picker = host.action("打开本机文件夹") { host.pickFolder() }
            val intro = host.column().apply {
                gravity = Gravity.CENTER
                addView(brand, MATCH, WRAP)
                row(host.label("蓝光原盘播放", 22, bold = true).apply { gravity = Gravity.CENTER })
                row(host.label("选择包含 BDMV 的文件夹，或播放 M2TS、MTS 和 TS 文件。仅支持未加密内容。", 16, MUTED)
                    .apply { pad(16, 0) }, 14)
                if (host.canPick) row(picker.apply { background = host.surface(FIELD, interactive = true) }, 20)
                else row(host.label("电视没有系统文件选择器，可通过 WebDAV 连接 NAS。", 15, MUTED), 15)
                setPadding(0,0,host.dp(TV_SIDE),0)
            }
            addView(host.line().apply {
                pad(TV_SIDE, TV_TOP)
                flex(intro); flex(form, 1.2f)
            }, MATCH, WRAP)
        } else if (panel) {
            form.pad(6)
            addView(form, MATCH, WRAP)
        } else {
            form.setPadding(0, 0, 0, host.dp(12))
            addView(FrameLayout(host).apply {
                addView(form, FrameLayout.LayoutParams(MATCH, MATCH, Gravity.CENTER_HORIZONTAL))
                addOnLayoutChangeListener { view, _, _, _, _, _, _, _, _ ->
                    val w = (view.width - host.dp(38)).coerceIn(1, host.dp(430))
                    if (form.layoutParams.width != w) form.layoutParams = form.layoutParams.apply { width = w }
                }
            }, MATCH, WRAP)
        }
        observe(address) {
            val text = address.text.toString().trim()
            if (text.startsWith("https://", true) || text.startsWith("http://", true)) {
                editing = true
                secure.isChecked = text.startsWith("https://", true)
                address.setText(text.substringAfter("://"))
                address.setSelection(address.length())
                editing = false
            }
            clearPassword()
        }
        observe(user) { clearPassword() }
        observe(password) {
            if (stored != null || password.text.isEmpty()) { stored = null; reveal(false) }
        }
        secure.setOnCheckedChangeListener { _, _ -> if (!editing) clearPassword() }
        select(book.history.firstOrNull())
    }

    private fun current(): Server? {
        val text = address.text.toString().trim()
        if (text.isEmpty() || "://" in text || '@' in text.substringBefore('/')) return null
        val url = (scheme + text).toHttpUrlOrNull() ?: return null
        if (url.username.isNotEmpty() || url.password.isNotEmpty() || url.query != null || url.fragment != null) return null
        return Server(url.toString().trimEnd('/'), user.text.toString().trim())
    }

    private fun select(server: Server?) {
        editing = true
        secure.isChecked = server?.address?.startsWith("https://") == true
        address.setText(server?.address?.substringAfter("://").orEmpty())
        user.setText(server?.user.orEmpty())
        password.text.clear()
        stored = server?.let(book::secret)?.takeIf { it.isNotEmpty() }
        remember = server == null || book.remembered(server)
        editing = false
        error.visible(false)
        mask()
    }

    private fun clearPassword() {
        stored = null
        password.text.clear()
        error.visible(false)
        reveal(false)
    }

    private fun reveal(show: Boolean) {
        revealed = show
        val wasEditing = editing
        editing = true
        password.transformationMethod = if (show && stored == null) null else PasswordTransformationMethod.getInstance()
        password.setSelection(password.length())
        editing = wasEditing
        eye.glyph = if (show) Glyph.EYE else Glyph.HIDDEN
        eye.contentDescription = if (show) "隐藏密码" else "显示密码"
        refresh()
    }

    fun mask() = reveal(false)
    fun keyboard(visible: Boolean) { if (!panel && !tv) brand.visible(!visible) }
    fun report(message: String) {
        error.text = message
        error.visible(true)
        error.post { error.requestRectangleOnScreen(android.graphics.Rect(0, 0, error.width, error.height)) }
    }
    private fun refresh() {
        check.glyph = if (remember) Glyph.CHECK else Glyph.CIRCLE
        check.tint = if (remember) BLUE else MUTED
        check.contentDescription = if (remember) "已勾选" else "未勾选"
        storedLine.visible(stored != null)
        storedLine.text = stored?.let { if (revealed) it else "•".repeat(it.codePointCount(0,it.length)) }
        storedLine.gravity = Gravity.START or Gravity.CENTER_VERTICAL
        storedLine.post {
            val end = storedLine.layout?.getLineWidth(0)?.toInt() ?: 0
            storedLine.scrollTo((end-storedLine.width).coerceAtLeast(0),0)
        }
        clear.visible((password.hasFocus() || tv) && secret.isNotEmpty())
        eye.isEnabled = secret.isNotEmpty()
        submit.isEnabled = current() != null && (user.text.isBlank() || secret.isNotEmpty())
        if (!address.hasFocus() && address.text.isNotEmpty() && current() == null) report("请检查 WebDAV 地址和端口")
    }
    fun autoconnect() {
        if (remember && stored != null && submit.isEnabled) connect()
    }
    private fun connect() {
        val server = current() ?: return
        if (!submit.isEnabled) return
        mask()
        host.connect(server, secret, remember)
    }

    private fun historyMenu() {
        mask()
        val servers = book.history
        val server = current()
        val entries = servers.map { it.address + if (it.user.isEmpty()) "" else "\n" + it.user }.toMutableList()
        if (entries.isEmpty()) entries += "暂无连接记录"
        if (server in servers) entries += "忘记此连接"
        AlertDialog.Builder(host).setTitle("连接历史").setItems(entries.toTypedArray()) { _, index ->
            if (index < servers.size) select(servers[index])
            else if (server != null && server in servers) {
                AlertDialog.Builder(host).setTitle("忘记此连接？").setMessage("仅移除本机保存的连接和密码，NAS 上的文件会保留。")
                    .setNegativeButton("取消", null).setPositiveButton("忘记") { _, _ ->
                        runCatching { book.forget(server) }.onSuccess {
                            host.forgot(server)
                            select(book.history.firstOrNull())
                        }.onFailure { report("无法移除已存密码，请解锁后重试") }
                    }.show()
            }
        }.show()
    }

    private fun settings() {
        mask()
        host.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(windowToken, 0)
        val page = host.column().apply { pad(19) }
        val dialog = AlertDialog.Builder(host).setView(ScrollView(host).apply { addView(page) }).create()
        page.row(host.line().apply {
            addView(host.icon(Glyph.BACK, "返回") { dialog.dismiss() })
            flex(host.label("连接设置", 17, bold = true).apply { gravity = Gravity.CENTER })
            addView(View(host), host.dp(44), 1)
        })
        page.row(host.label("WebDAV 连接方式", 14, MUTED), 18)
        val methods = listOf("HTTPS 安全访问", "HTTP 普通访问").mapIndexed { i, name ->
            host.action(name) { secure.isChecked = i == 0; dialog.dismiss() }.apply {
                gravity = Gravity.CENTER_VERTICAL; background = host.surface(FIELD, interactive = true)
                if ((i == 0) == secure.isChecked) { text = "$name    ✓"; setTextColor(BLUE) }
            }
        }
        methods.forEach { page.row(it, 5) }
        page.row(host.label("请与 NAS 上启用的协议和端口保持一致。HTTP 不加密传输，仅建议在可信的局域网中使用。", 14, MUTED), 10)
        page.row(host.label("如何填写", 14, MUTED), 24)
        page.row(host.label("在 NAS 的 WebDAV 设置中查看端口。地址可填 IP 或域名，后面加冒号和端口，例如 nas.local:5005。也可以粘贴完整网址。"), 8)
        page.row(host.label("请使用有权读取影片目录的 NAS 账号。勾选后，连接成功会把密码加密保存在本机。取消勾选并连接成功后，Iris 会移除已存密码，只在这次运行期间使用。"), 12)
        if (host.canPick && !tv) page.row(host.action("打开本机文件夹") { dialog.dismiss(); host.pickFolder() }, 24)
        dialog.show()
        if (!tv) dialog.window?.apply {
            setBackgroundDrawableResource(android.R.color.black)
            setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
        }
    }
}
