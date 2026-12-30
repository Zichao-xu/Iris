package io.github.zichaoxu.iris

import android.app.AlertDialog
import android.content.Intent
import android.graphics.Color
import android.provider.Settings
import android.text.InputType
import android.view.*
import android.widget.*
import org.json.JSONObject
import java.util.Locale
import kotlin.math.roundToInt

enum class Page(val title: String) {
    SETTINGS("设置"), ADVANCED("高级设置"), SPEED("倍速"), AUDIO("音频"), SUBS("字幕"),
    ADD("选择添加字幕方式"), NAS("添加 NAS 字幕文件"), ONLINE("搜索下载字幕"),
    PAIR("字幕样式"), ADJUST("字幕调整"), CAST("DLNA 投屏"), INFO("播放详细信息");
    val parent get() = when(this) {
        ADVANCED, CAST -> SETTINGS
        ADD, PAIR, ADJUST -> SUBS
        NAS, ONLINE -> ADD
        else -> null
    }
}

class Panels(private val p: Player) : FrameLayout(p.activity) {
    private val c = p.activity
    private val prefs get() = p.prefs
    private val t get() = p.tracks
    private var page: Page? = null
    val open get() = page != null
    val inInfo get() = page == Page.INFO
    private var serial = 0
    private val drawer = c.column()
    private val scroll = ScrollView(c)
    private val rows = c.column()
    private val header = c.line()
    private var styleTab = 0
    private var casting: Cast? = null
    private var nas = mutableListOf<Entry>()
    private val input = c.dp(44)
    init {
        visible(false)
        setBackgroundColor(0x1f000000)
        setOnClickListener { show(null) }
        isFocusable = false
        drawer.setBackgroundColor(0xd6000000.toInt())
        drawer.isClickable = true
        drawer.setPadding(c.dp(18),c.dp(if (p.tv) TV_TOP else 8),
            c.dp(if (p.tv) TV_SIDE else 18), c.dp(if (p.tv) TV_TOP else 0))
        drawer.row(header,height=input)
        rows.pad(2,10)
        scroll.addView(rows,MATCH,WRAP)
        scroll.isVerticalScrollBarEnabled = false
        drawer.flex(scroll)
        addView(drawer,LayoutParams(c.dp(320),MATCH,Gravity.END))
        addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            val desired = minOf(width - c.dp(32),maxOf(c.dp(320),(width * .414).roundToInt()))
            if (desired > 0 && desired != drawer.width) drawer.layoutParams = drawer.layoutParams.apply { width = desired }
        }
        var start = 0f
        header.setOnTouchListener { _,event ->
            if (event.action == MotionEvent.ACTION_DOWN) start = event.x
            if (event.action == MotionEvent.ACTION_UP && event.x-start > c.dp(44)) show(null)
            true
        }
    }
    fun back() {
        if (page == Page.NAS && nas.size > 1) { nas.removeAt(nas.lastIndex); rebuild() }
        else show(page?.parent)
    }
    fun route() {
        if (p.tv) { show(Page.SETTINGS); return }
        val names = arrayOf("系统播放设备","DLNA 投屏")
        AlertDialog.Builder(c).setTitle("播放设备").setItems(names) { _,i ->
            if (i == 1) show(Page.CAST) else runCatching { c.startActivity(Intent(Settings.ACTION_CAST_SETTINGS)) }
                .onFailure { p.announce("请在系统设置中选择播放设备") }
        }.show()
    }
    fun show(next: Page?) {
        if (p.closed) return
        if (page == Page.CAST && next != page) stopCast()
        if (next == Page.NAS && next != page) nas = mutableListOf(t.source.root)
        if (next == Page.PAIR && next != page) styleTab = 0
        val fresh = page == null
        page = next
        ++serial
        visible(open)
        p.showControls(!open)
        if (!open) {
            c.getSystemService(android.view.inputmethod.InputMethodManager::class.java).hideSoftInputFromWindow(windowToken,0)
            return
        }
        rebuild(false)
        if (fresh) {
            drawer.translationX = p.width * .414f
            drawer.animate().translationX(0f).start()
        }
    }
    fun stopCast() {
        casting?.close()
        casting = null
        if (page == Page.CAST && !p.closed) ++serial
    }
    fun refreshTracks() { if (page == Page.SUBS || page == Page.AUDIO) rebuild() }

    private fun rebuild(keep: Boolean = true) {
        val active = page ?: return
        ++serial
        val y = if (keep) scroll.scrollY else 0
        val focus = if (keep) (findFocus() as? TextView)?.text else null
        header.removeAllViews()
        rows.removeAllViews()
        if (active.parent != null) header.addView(c.icon(Glyph.LEFT,"返回") { back() })
        header.flex(c.label(active.title,17,bold=true))
        when (active) {
            Page.SETTINGS -> header.addView(c.icon(Glyph.SETTINGS,"高级设置") { show(Page.ADVANCED) })
            Page.SUBS -> if (t.commentary == null) header.addView(c.icon(Glyph.SETTINGS,"调整") { show(Page.ADJUST) })
            Page.ADJUST -> header.addView(c.icon(Glyph.RETRY,"重置") {
                t.style.keys().asSequence().toList().forEach { t.style.remove(it) }
                prefs.edit().remove("bitmap.scale").remove("bitmap.lift").apply()
                t.offset = 0; t.apply(); t.recompose(); p.picture.apply(false); rebuild()
            })
            else -> Unit
        }
        when (active) {
            Page.SETTINGS -> settings()
            Page.ADVANCED -> advanced()
            Page.SPEED -> speeds()
            Page.AUDIO -> tracks(true)
            Page.SUBS -> tracks(false)
            Page.ADD -> {
                action("搜索下载字幕") { show(Page.ONLINE) }
                action("添加 NAS 字幕文件") { show(Page.NAS) }
                action("从手机文件添加") { c.pickSubtitle() }
            }
            Page.ADJUST -> adjustments()
            Page.PAIR -> pair()
            Page.INFO -> {
                c.versions(p.item).forEach { entry ->
                    action("切换清晰度 · " + entry.name) { p.changeVersion(entry) }
                }
                flag("显示播放详细信息",p.details) { p.toggleInfo() }
                note(p.infoText())
            }
            Page.ONLINE -> online()
            Page.NAS -> nasFiles()
            Page.CAST -> cast()
        }
        scroll.post {
            if (page == active) {
                scroll.scrollTo(0,y)
                if (p.tv) {
                    val match = (0 until rows.childCount).map(rows::getChildAt)
                        .firstOrNull { it is TextView && it.text == focus }
                    (match ?: rows).requestFocus()
                }
            }
        }
    }

    private fun add(v: View) = rows.row(v,8)
    private fun note(text: String) = add(c.label(text,14,MUTED))
    private fun action(text: String, selected: Boolean = false, onClick: () -> Unit) {
        add(c.action(text,click=onClick).apply {
            gravity = Gravity.CENTER_VERTICAL
            background = c.surface(if (selected) 0xff1a3b60.toInt() else 0x1affffff,8,interactive=true)
            if (selected) { this.text = "✓   $text"; isSelected = true }
        })
    }
    private fun flag(title: String,value: Boolean,note: String = "",onChange: (Boolean)->Unit) {
        add(c.setting(title,value,note,onChange))
    }
    private fun group(names: List<String>, index: Int, choose: (Int)->Unit) {
        add(c.line().apply {
            background = c.surface(0xff202020.toInt(),8)
            names.forEachIndexed { i,name ->
                flex(c.action(name) { choose(i) }.apply {
                    textSize = 14f; pad(1,0)
                    if (i == index) { setTextColor(0xff56aaff.toInt()); isSelected = true }
                })
            }
        })
    }
    private fun step(name: String, value: String, change: (Int)->Unit) {
        add(c.line().apply {
            flex(c.label("$name  $value",15))
            addView(c.action("−") { change(-1); rebuild() }.apply { contentDescription = "减少$name" })
            addView(c.action("+") { change(1); rebuild() }.apply { contentDescription = "增加$name" })
        })
    }
    private fun slider(title:String,range:IntRange,current:Int,unit:String="%",change:(Int)->Unit) {
        val caption = c.label("$title   $current$unit",15)
        add(caption)
        add(SeekBar(c).apply {
            max = range.last - range.first
            progress = current - range.first
            contentDescription = title
            minimumHeight = c.dp(36)
            setOnSeekBarChangeListener(object: SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(b: SeekBar,n:Int,user:Boolean) {
                    if (user) {
                        val v = n + range.first
                        caption.text = "$title   $v$unit"
                        change(v)
                    }
                }
                override fun onStartTrackingTouch(b: SeekBar) { drawer.alpha = .25f }
                override fun onStopTrackingTouch(b: SeekBar) { drawer.alpha = 1f }
            })
        })
    }
    private fun number(title:String,current:Float,onValue:(Float)->Unit) {
        val field = EditText(c).apply {
            inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_FLAG_DECIMAL or InputType.TYPE_NUMBER_FLAG_SIGNED
            setText(current.toString()); selectAll()
        }
        AlertDialog.Builder(c).setTitle(title).setView(field).setNegativeButton("取消",null)
            .setPositiveButton("应用") { _,_ ->
                val n = field.text.toString().replace(',','.').toFloatOrNull()
                if (n == null || !n.isFinite()) toast("请输入有效数值") else onValue(n)
            }.show()
    }
    private fun toast(text: String) = Toast.makeText(c,text,Toast.LENGTH_SHORT).show()
    private fun settings() {
        if (!p.tv) flag("自动横屏",prefs.getBoolean("player.landscape",true)) {
            prefs.edit().putBoolean("player.landscape",it).apply(); c.autoLandscape()
        }
        flag("后台播放音频",prefs.getBoolean("player.backgroundAudio",false)) {
            prefs.edit().putBoolean("player.backgroundAudio",it).apply(); p.system.update()
        }
        if (!p.inMenu) {
            if (p.castItem() != null) action("DLNA 投屏") { show(Page.CAST) }
            else note("DLNA 投屏   仅支持单文件")
        }
        note("画面比例")
        val shapes = listOf("适应","填充","4:3","16:9","21:9")
        group(shapes,shapes.indexOf(p.picture.aspect)) { p.picture.aspect = shapes[it]; rebuild() }
        if (p.picture.aspect == "适应") {
            val auto = prefs.getBoolean("player.adaptsAspect",true)
            flag("自动适配画幅",auto,"识别片中黑边，随画幅变化缩放") {
                prefs.edit().putBoolean("player.adaptsAspect",it).apply(); p.picture.reset(); rebuild()
            }
            if (auto) {
                flag("接近全屏时铺满",prefs.getBoolean("player.fillsScreen",true),"最多裁掉 10% 的边缘") {
                    prefs.edit().putBoolean("player.fillsScreen",it).apply(); p.picture.apply(true)
                }
                note("识别间隔   越短反应越快，也更费电")
                val times = listOf(.5f,1f,2f,5f)
                group(times.map { it.toString().removeSuffix(".0")+" 秒" },times.indexOf(prefs.getFloat("player.lookInterval",5f))) {
                    prefs.edit().putFloat("player.lookInterval",times[it]).apply(); p.picture.reset(); rebuild()
                }
            }
        }
        if (!p.inMenu && p.duration() > 0) action("从头播放") {
            show(null); p.jump(0); if (p.paused) p.togglePlay()
        }
        if (p.state?.menus == true) {
            if (!p.tv) flag("悬浮遥控器",p.remote.enabled) { prefs.edit().putBoolean("remote.enabled",it).apply() }
            add(c.line().apply {
                flex(c.action("主菜单") { show(null); p.showControls(false); p.disc?.key(Disc.Key.TOP) })
                if (p.state?.popup == true) flex(c.action("弹出菜单") { show(null); p.showControls(false); p.disc?.key(Disc.Key.POPUP) })
                if (!p.tv) flex(c.action("遥控器") { show(null); p.remote.show(Remote.Mode.FULL) })
            })
        }
        add(c.line().apply {
            flex(c.action("片源") { show(null); p.showControls(false); c.browse() })
            if (c.hasDirectory) flex(c.action("返回目录") { c.leavePlayer() })
        })
    }
    private fun advanced() {
        note("解码方式 · 重新打开影片后生效")
        group(listOf("硬解优先","软解码"),if (prefs.getBoolean("player.hw",true)) 0 else 1) {
            prefs.edit().putBoolean("player.hw",it == 0).apply(); rebuild()
        }
        flag("显示播放详细信息",p.details) { p.toggleInfo(); rebuild() }
        if (p.details) note(p.infoText())
        if (p.source is WebDav) {
            val amount = prefs.getInt("player.ahead",WebDav.DEFAULT_AHEAD)
            step("预读窗口","$amount MiB") {
                val size = (amount+it).coerceIn(0,WebDav.DEFAULT_AHEAD)
                prefs.edit().putInt("player.ahead",size).apply()
                p.source.ahead = size
            }
        }
        step("双击快进或快退","" + p.jumpMs/1000 + " 秒") {
            val max = ((p.duration()+999)/1000).coerceIn(1,Int.MAX_VALUE/1000L).toInt()
            prefs.edit().putInt("player.jump",(p.jumpMs/1000+it).coerceIn(1,max)).apply()
        }
        action("恢复默认预读和跳转") {
            prefs.edit().remove("player.jump").remove("player.ahead").apply()
            (p.source as? WebDav)?.ahead = WebDav.DEFAULT_AHEAD
            rebuild()
        }
        note("杜比视界、杜比全景声暂不支持手动切换")
    }
    private fun speeds() {
        for (row in listOf(.5f,.75f,1f,1.25f,1.5f,1.75f,2f).chunked(3)) add(c.line().apply {
            row.forEach { v -> flex(c.action(rate(v)) { p.speed = v; show(null) }.apply {
                background = c.surface(if (p.speed == v) BLUE else 0x24ffffff,8,interactive=true)
            }) }
            repeat(3-row.size) { flex(View(c)) }
        })
        action("自定义倍速") { number("自定义倍速",p.speed) {
            if (it > 0) { p.speed = it; show(null) } else toast("请输入播放器支持的正数倍速")
        } }
    }

    private fun tracks(audio: Boolean) {
        val sounds = t.audio()
        if (t.commentary != null) {
            action("退出角色评论 · 恢复正片") { t.select("auto"); rebuild() }
            action("字幕样式   " + t.commentary!!.title) { show(Page.PAIR) }
            if (sounds.size > 1) {
                note("主声 · 切换音轨")
                sounds.forEachIndexed { i,track ->
                    action(t.trackName(track,i,true),t.lead == track.id) { t.switchLead(track.id); rebuild() }
                }
                if (sounds.size > 2) {
                    note("背景声 · 选择音轨")
                    sounds.forEachIndexed { i,track -> if (track.id != t.lead)
                        action(t.trackName(track,i,true),t.bed == track.id) { t.bed = track.id; t.updateMix(); rebuild() }
                    }
                }
                if (t.mixable(t.lead) && t.mixable(t.bed)) {
                    slider("额外背景声",0..100,(t.balance*100).roundToInt()) { t.balance = it/100f; t.updateMix() }
                    note(if ((p.disc?.mixed() ?: 0)>t.mixedAt) "双轨混音 · 主声响起时自动降低背景声"
                        else "仅在双声道 LPCM 音轨同步时混入额外背景声。")
                } else note("这组音轨仅能播放主声")
            } else note("仅一条音轨，使用原声")
            if (t.hasFilm) {
                pairFlags()
                adjustDelay("正片字幕","filmDelay")
            } else note("未找到可叠加的正片 ASS 台词")
            adjustDelay("评论字幕","leadDelay")
            return
        }
        t.choices.filter { it.commentary }.forEach { choice ->
            action("角色评论模式\n" + choice.title + "主讲 · 保留原混音 · 双字幕") { t.choose(choice,true) }
        }
        if (audio) {
            note("音轨列表")
            action("按首选语言或原盘选择") { t.selectAudio(-1); rebuild() }
            val langs = listOf("","zho,chi,zh","jpn,ja","eng,en")
            group(listOf("原盘","中文","日语","英语"),langs.indexOf(prefs.getString("player.language",""))) {
                prefs.edit().putString("player.language",langs[it]).apply(); t.selectAudio(-1); rebuild()
            }
            step("音频延迟","%+.2f 秒".format(t.audioDelay/1000.0)) { t.audioDelay += it*50; t.apply() }
            if (t.audioDelay != 0L) action("重置音频延迟") { t.audioDelay = 0; t.apply(); rebuild() }
            sounds.forEachIndexed { i,item ->
                action(t.trackName(item,i,true),p.engine.audioTrack == item.id) { t.selectAudio(item.id); show(null) }
            }
            if (sounds.isEmpty()) note("暂无可选音轨")
        } else {
            add(c.line().apply {
                flex(c.label("字幕列表",15,MUTED))
                addView(c.action("＋ 字幕") { show(Page.ADD) })
            })
            val options = t.subtitles().filter { t.allowSecondary(it.id) }
            if ((t.external || p.engine.spuTrack >= 0) && options.isNotEmpty()) {
                val names = listOf("关闭副字幕") + options.mapIndexed { i,track -> t.trackName(track,i,false) }
                val current = options.indexOfFirst { it.id == t.secondary } + 1
                action("副字幕    " + if (current == 0) "关闭" else names[current]) {
                    AlertDialog.Builder(c).setTitle("副字幕")
                        .setSingleChoiceItems(names.toTypedArray(),current) { dialog,i ->
                            t.selectSecondary(if (i == 0) -1 else options[i-1].id)
                            dialog.dismiss()
                            rebuild()
                        }.show()
                }
            }
            action("关闭",t.mode=="off") { t.select("off"); show(null) }
            t.saved?.let { file ->
                action(file.name,t.mode=="manual") { t.select("manual"); show(null) }
                action("删除字幕副本") {
                    AlertDialog.Builder(c).setMessage("删除 Iris 中的字幕副本？原文件会保留。")
                        .setNegativeButton("取消",null)
                        .setPositiveButton("删除副本") { _,_ -> t.deleteCopy(); rebuild() }.show()
                }
            }
            action("自动匹配中文",t.mode=="auto") { t.select("auto"); show(null) }
            t.choices.forEach { choice ->
                action(choice.title,t.mode=="nas:"+choice.entry.name) { t.choose(choice,false); show(null) }
            }
            action("跟随原盘",t.mode=="disc") { t.select("disc"); show(null) }
            t.subtitles().forEachIndexed { i,item ->
                action(t.trackName(item,i,false),p.engine.spuTrack == item.id) { t.select(item.id.toString()); show(null) }
            }
        }
    }

    private fun adjustDelay(title:String,key:String) {
        val ms = t.layout.optInt(key,0)
        step(title,"%+.1f 秒".format(ms/1000.0)) { t.layout.put(key,ms+it*100); t.recompose() }
    }
    private fun pairFlags() {
        val visible = t.layout.optBoolean("show",true)
        flag("同时显示正片字幕",visible) { t.layout.put("show",it); t.recompose(); rebuild() }
        if (visible) flag("正片字幕置顶",t.layout.optBoolean("upper")) { t.layout.put("upper",it); t.recompose(); rebuild() }
    }
    private fun pair() {
        val options = if (t.hasFilm) listOf("评论字幕","正片字幕","布局") else listOf("评论字幕")
        group(options,styleTab) { styleTab = it; rebuild() }
        if (styleTab == 2) {
            pairFlags()
            if (!t.layout.optBoolean("upper")) slider("两套字幕间距",0..25,t.layout.optInt("gap",2)) {
                t.layout.put("gap",it); t.recompose()
            }
        } else lane(t.layout,if (styleTab==0) "lead" else "film",true)
        action("恢复双字幕推荐设置") {
            for (key in listOf("lead","film","gap","upper","show")) t.layout.remove(key)
            t.recompose(); rebuild()
        }
        note("只调整对白，保留画面注释和特效。拖动时可直接看画面。")
    }
    private fun lane(layout: JSONObject, name: String, pair: Boolean) {
        val opts = layout.optJSONObject(name) ?: JSONObject().also { layout.put(name,it) }
        fun update(key:String,value:Any) { opts.put(key,value); t.recompose() }
        fun value(label:String,key:String,range:IntRange,default:Int) {
            slider(label,range,opts.optInt(key,default)) { update(key,it) }
        }
        if (pair) {
            value("字号","size",50..200,if (name=="film") 80 else 100)
            value("不透明度","opacity",0..100,if (name=="film") 75 else 100)
            value(if (layout.optBoolean("upper") && name=="film") "距顶部增加" else "向上移动","lift",0..65,0)
        } else {
            value("位置","lift",0..100,0)
            slider("字号",13..34,opts.optInt("size",100)/5,"") { update("size",it*5) }
        }
        val fonts = listOf("","Noto Sans SC","Noto Serif SC","LXGW WenKai Lite")
        group(listOf("原字体","黑体","宋体","楷体"),fonts.indexOf(opts.optString("font"))) {
            update("font",fonts[it]); rebuild()
        }
        if (pair) group(listOf("原粗细","常规","粗体"),opts.optInt("bold",-1)+1) { update("bold",it-1); rebuild() }
        for ((label,key) in listOf("字色" to "color","描边" to "edge")) {
            add(c.line().apply {
                flex(c.label(label,14))
                val colors = listOf("","#FFFFFF","#FFDC63","#75DFFF","#FFB4CD","#000000")
                colors.forEachIndexed { index, rgb ->
                    val swatch = c.action(if (rgb.isEmpty()) "原" else "") { update(key,rgb); rebuild() }
                    swatch.contentDescription = label + listOf("原色","白色","黄色","青色","粉色","黑色")[index]
                    swatch.pad(0)
                    swatch.background = c.surface(if (rgb.isEmpty()) Color.BLACK else Color.parseColor(rgb),18,
                        if (opts.optString(key)==rgb) BLUE else MUTED,interactive=true)
                    addView(swatch,LinearLayout.LayoutParams(c.dp(30),c.dp(30)).apply { marginStart=c.dp(5) })
                }
            })
        }
        value("描边粗细","outline",0..300,100)
        value("背景不透明度","background",0..100,0)
        if (pair) action("恢复这套字幕的原样") {
            layout.put(name,JSONObject().put("size",100).put("opacity",100)); t.recompose(); rebuild()
        }
    }
    private fun adjustments() {
        note("偏移")
        fun delay(value:Long) {
            t.offset = value.coerceIn(-p.duration(),p.duration())
            t.apply(); rebuild()
        }
        add(c.line().apply {
            addView(c.action("延迟") { delay(t.offset+100) })
            flex(c.action("%.2f 秒".format(t.offset/1000.0)) {
                number("字幕偏移（秒）",t.offset/1000f) { delay((it*1000).toLong()) }
            })
            addView(c.action("加快") { delay(t.offset-100) })
        })
        if (t.external) lane(t.style,"lead",false)
        else {
            slider("图形字幕位置",0..100,(prefs.getFloat("bitmap.lift",0f)*100).roundToInt()) {
                prefs.edit().putFloat("bitmap.lift",it/100f).apply(); p.picture.apply(false)
            }
            slider("图形字幕大小",50..200,(prefs.getFloat("bitmap.scale",1f)*100).roundToInt()) {
                prefs.edit().putFloat("bitmap.scale",it/100f).apply(); p.picture.apply(false)
            }
        }
    }

    private fun <T> async(task:()->T, done:(T)->Unit) {
        val ticket = ++serial
        val wait = c.label("正在读取…",15,MUTED)
        add(wait)
        p.io.execute {
            val result = runCatching(task)
            p.ui.post {
                if (ticket != serial || p.closed) return@post
                rows.removeView(wait)
                result.fold(done) { note("无法读取，请检查网络后重试") }
            }
        }
    }
    private fun nasFiles() {
        val folder = nas.last()
        if (nas.size>1) action("上一级") { back() }
        async({ t.source.list(folder).filter { (it.directory || it.subtitle) && !it.name.startsWith('.') } }) { entries ->
            if (entries.isEmpty()) note("此目录没有可添加的字幕")
            entries.forEach { file ->
                action(file.name) {
                    if (file.directory) { nas.add(file); rebuild(false) }
                    else t.importFile { CaptionFile.decode(file.name,t.source.bytes(file)) }
                }
            }
        }
    }

    private fun online() {
        val term = EditText(c).apply {
            hint = "输入片名"
            val suggestion = p.name.substringBeforeLast('.')
            if (suggestion.any(Char::isLetter) && suggestion.none { it in "/\\@" } && suggestion != "蓝光原盘")
                setText(suggestion)
            setSingleLine()
        }
        add(term)
        action("搜索") {
            val query = term.text.toString().trim()
            if (query.isBlank()) return@action
            if (rows.childCount>3) rows.removeViews(3,rows.childCount-3)
            async({ SubtitleFeed.search(query) }) { hits ->
                if (hits.isEmpty()) note("没有找到匹配的字幕")
                hits.forEach { hit ->
                    action(hit.name) {
                        rows.removeViews(3,rows.childCount-3)
                        async({ SubtitleFeed.captions(hit.id) }) { options ->
                            if (options.isEmpty()) note("这个版本没有可添加的字幕")
                            options.forEach { track ->
                                action(track.name) { t.importFile { SubtitleFeed.download(track) } }
                            }
                        }
                    }
                }
            }
        }
        note("点击搜索后只发送片名到 Anime Tosho。请选择与影片版本和集数一致的字幕。")
    }
    private fun cast() {
        val item = p.castItem()
        if (item == null) { note("仅支持单文件"); return }
        val address = EditText(c).apply { hint = "电视的局域网 IP 地址"; setSingleLine() }
        add(address)
        action("查找设备") {
            val host = address.text.toString().trim()
            if (host.isEmpty()) return@action
            val session = Cast(p.source.session(),item)
            stopCast(); casting = session
            async({ session.find(host) }) { name ->
                rows.removeAllViews()
                note(name)
                action("从头投屏") {
                    if (p.engine.isPlaying) p.pause()
                    async({ session.play() }) { note("正在投屏") }
                }
                action("停止投屏") { stopCast(); rebuild() }
                action("更换设备") { stopCast(); rebuild() }
            }
        }
        note("电视需开启 DLNA 播放。也可输入设备描述网址。投送完整文件，请保持 Iris 在前台，关闭此面板会停止投屏。本机保留原进度。")
    }
}
