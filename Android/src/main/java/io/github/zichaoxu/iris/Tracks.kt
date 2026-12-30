package io.github.zichaoxu.iris

import org.json.JSONObject
import org.videolan.libvlc.MediaPlayer
import org.videolan.libvlc.interfaces.IMedia
import java.util.Locale

class Tracks(private val p: Player) {
    val surface = CaptionSurface(p.activity)
    val source = p.source.session()
    private val prefs get() = p.prefs
    private val engine get() = p.engine
    private var key = ""
    private var version = 0
    private var revision = 0
    private var primary: CaptionFile? = null
    private var film: CaptionFile? = null
    var choices: List<Choice> = emptyList()
        private set
    private var catalog = Catalog(null, emptyList())
    var commentary: Choice? = null
        private set
    var layout = JSONObject()
        private set
    var style = JSONObject()
        private set
    var saved: CaptionFile? = null
        private set
    var mode = "auto"
        private set
    var secondary = -1
        private set
    var offset = 0L
        set(value) {
            field = value
            if (key.isNotEmpty()) prefs.edit().putLong("$key.offset",value).apply()
        }
    var audioDelay = 0L
    var lead = -1
    var bed = -1
    var balance = 0f
    var mixedAt = 0
    val hasFilm get() = film != null
    val external get() = primary != null
    private var selectedAudio = -1
    private var explicitSpu = -1
    private val recheck = Runnable { if (!p.closed) readCatalog() }
    private val render = Runnable { compose() }

    fun switch() {
        val next = p.mediaKey
        if (key == next) return
        ++revision; ++version
        key = next
        p.ui.removeCallbacks(recheck)
        p.ui.removeCallbacks(render)
        p.disc?.mixTracks(-1,0,0,0f)
        saved = null; primary = null; film = null; commentary = null
        catalog = Catalog(null,emptyList()); choices = emptyList()
        offset = prefs.getLong("$key.offset",0L)
        secondary = prefs.getInt("$key.secondary",-1)
        audioDelay = 0; balance = 0f
        p.disc?.secondTrack(-1)
        bitmapId = -1
        p.clearSecondary()
        surface.clear()
        selectedAudio = prefs.getInt("$key.audio",-1)
        mode = prefs.getString("$key.subtitle","auto")!!
        explicitSpu = mode.toIntOrNull() ?: -1
        layout = JSONObject(prefs.getString("pair.layout","{}")!!)
        style = JSONObject(prefs.getString("caption.style","{}")!!)
        if (key.isEmpty()) return
        val ticket = version
        val current = key
        p.io.execute {
            val stored = CaptionFile.saved(p.activity,current)
            p.ui.post {
                if (p.closed || ticket != version) return@post
                saved = stored
                if (mode == "manual" && stored != null) select("manual")
            }
        }
        if (p.item.directory) readCatalog()
        apply()
    }

    private fun readCatalog() {
        val id = p.identity ?: return
        val playlist = p.state?.playlist ?: return
        val chapters = p.chapters
        val ticket = version
        p.io.execute {
            val result = runCatching { Catalog.read(source,id,playlist,chapters) }.getOrNull()
            p.ui.post {
                if (p.closed || ticket != version || result == null) return@post
                p.setDiscTitle(result.title)
                catalog = result
                choices = result.choices.filter { it.alternate }
                val stored = prefs.getString("$key.commentary",null)
                val comment = choices.firstOrNull { it.entry.name == stored }
                val other = choices.firstOrNull { "nas:" + it.entry.name == mode }
                when {
                    comment != null && commentary == null -> choose(comment,true)
                    other != null && primary == null -> choose(other,false)
                    result.main != null && mode == "auto" && primary == null -> select("auto")
                }
                p.panels.refreshTracks()
                // The optical adapter publishes newly identified titles and attachments every 20 s.
                if (result.title == null || result.main == null) p.ui.postDelayed(recheck,20_000L)
            }
        }
    }

    private fun file(choice: Choice) = CaptionFile.decode(choice.entry.name,source.bytes(choice.entry),choice.start)
    fun choose(choice: Choice, withCommentary: Boolean) {
        val serial = ++revision
        val main = if (withCommentary) catalog.main else null
        p.io.execute {
            val data = runCatching { file(choice) }
            val companion = main?.let { runCatching { file(it) }.getOrNull() }
            p.ui.post {
                if (p.closed || serial != revision) return@post
                val leadFile = data.getOrNull()
                if (leadFile == null) { p.announce("无法读取这份字幕，请重新打开字幕列表"); return@post }
                primary = leadFile
                film = companion
                commentary = if (withCommentary) choice else null
                if (withCommentary) {
                    prefs.edit().putString("$key.commentary",choice.entry.name).apply()
                    lead = prefs.getInt("$key.lead." + choice.entry.name,-1)
                    bed = -1; balance = 0f
                    layout.remove("leadDelay"); layout.remove("filmDelay")
                } else {
                    mode = if (choice.alternate) "nas:" + choice.entry.name else "auto"
                    prefs.edit().putString("$key.subtitle",mode).remove("$key.commentary").apply()
                }
                apply()
                compose()
                p.panels.refreshTracks()
            }
        }
    }

    fun select(value: String) {
        ++revision
        mode = value
        commentary = null
        film = null
        primary = if (value == "manual") saved else null
        p.disc?.mixTracks(-1,0,0,0f)
        explicitSpu = value.toIntOrNull() ?: -1
        if (value == "off" || explicitSpu == secondary) selectSecondary(-1)
        if (key.isNotEmpty()) prefs.edit().putString("$key.subtitle", value).remove("$key.commentary").apply()
        surface.clear()
        if (value == "auto") catalog.main?.let { choose(it,false) }
        if (primary != null) compose()
        apply()
    }
    fun importFile(job: () -> CaptionFile) {
        val serial = ++revision
        val current = key
        p.io.execute {
            val file = runCatching { job().also { if (current.isNotEmpty()) it.save(p.activity,current) } }
            p.ui.post {
                if (p.closed || serial != revision) return@post
                saved = file.getOrNull() ?: run {
                    p.announce("无法导入，请选择 5 MiB 以内的 SRT、ASS 或 SSA 字幕。"); return@post
                }
                select("manual")
                p.panels.show(Page.SUBS)
            }
        }
    }
    fun deleteCopy() {
        if (key.isNotEmpty()) android.util.AtomicFile(CaptionFile.location(p.activity,key)).delete()
        saved = null
        select("auto")
    }

    fun recompose() {
        prefs.edit().putString("pair.layout",layout.toString()).putString("caption.style",style.toString()).apply()
        p.ui.removeCallbacks(render)
        p.ui.post(render)
    }
    fun compose() {
        val file = primary ?: return
        val options = if (commentary != null) layout else style
        val output = JSONObject(options.toString())
        val original = JSONObject("""{"font":"","size":100,"bold":-1,"color":"","opacity":100,"outline":100,"edge":"","background":0,"lift":0}""")
        for (lane in listOf("lead","film")) {
            val values = output.optJSONObject(lane) ?: JSONObject()
            if (lane == "film") {
                if (!values.has("size")) values.put("size",80)
                if (!values.has("opacity")) values.put("opacity",75)
            }
            original.keys().forEach { if (!values.has(it)) values.put(it,original.get(it)) }
            output.put(lane,values)
        }
        output.put("gap", output.optInt("gap",2)).put("show", output.optBoolean("show",true))
            .put("upper",output.optBoolean("upper",false))
        val useLayout = (commentary != null || style.length() > 0) && "[V4+ Styles]" in file.text
        surface.show(file,film,if (useLayout) output else null,p.videoRatio()) {
            if (useLayout) surface.show(file,null,null,p.videoRatio()) { p.announce("无法加载字幕") }
            p.announce(if (useLayout) "无法应用字幕布局，已改用原字幕" else "无法加载字幕")
        }
    }

    fun audio() = engine.audioTracks.orEmpty().filter { it.id >= 0 }
    fun subtitles() = engine.spuTracks.orEmpty().filter { it.id >= 0 }
    private fun metadata(): List<IMedia.Track> {
        val media = engine.media ?: return emptyList()
        return try { (0 until media.trackCount).mapNotNull(media::getTrack) } finally { media.release() }
    }
    fun trackName(t: MediaPlayer.TrackDescription, index: Int, sound: Boolean): String {
        val meta = metadata().firstOrNull { it.id == t.id }
        val language = meta?.language?.takeUnless { it == "und" }?.let { Locale.forLanguageTag(it).getDisplayLanguage(Locale.CHINESE) }
        val text = listOfNotNull(language,meta?.codec?.uppercase(),(meta as? IMedia.AudioTrack)?.let { it.channels.toString()+" 声道" })
            .filter { it.isNotBlank() }.joinToString(" · ")
        val description = text.ifBlank { t.name.orEmpty().replace(Regex("(?i)^track [0-9]+\\s*[-–]?\\s*"),"") }
        return (if (sound) "音轨 " else "字幕 ") + (index+1) + if (description.isBlank()) "" else " · $description"
    }
    private var bitmapId = -1
    fun allowSecondary(id: Int) = if (external) id >= 0 else
        p.disc != null && id in 0x1200..0x121f && id != engine.spuTrack
    fun selectSecondary(id: Int) {
        secondary = id
        if (key.isNotEmpty()) prefs.edit().putInt("$key.secondary",id).apply()
        apply()
        p.picture.reset()
    }
    fun selectAudio(id: Int) {
        selectedAudio = id
        if (key.isNotEmpty()) prefs.edit().putInt("$key.audio",id).apply()
        apply()
    }
    fun mixable(id: Int) = metadata().filterIsInstance<IMedia.AudioTrack>().any {
        it.id == id && it.channels == 2 && it.codec.lowercase().trim() in listOf("lpcm","bpcm","s24b","s16b")
    }
    fun updateMix() {
        val peer = p.disc ?: return
        val on = commentary != null && balance > 0f && lead != bed && mixable(lead) && mixable(bed)
        peer.mixTracks(p.state?.playlist ?: -1, if (on) lead else 0, if (on) bed else 0,balance)
        mixedAt = peer.mixed()
    }
    fun switchLead(value: Int) {
        if (value == bed) bed = lead
        lead = value
        prefs.edit().putInt("$key.lead." + commentary?.entry?.name,value).apply()
        apply()
    }
    fun apply() {
        if (p.closed || !engine.hasMedia()) return
        val info = p.state
        val sound = audio()
        val languages = prefs.getString("player.language","").orEmpty().split(',').filter { it.isNotBlank() }
        val preferred = if (languages.isEmpty()) null else metadata().filterIsInstance<IMedia.AudioTrack>()
            .firstOrNull { it.language in languages }?.id
        val pid = when {
            commentary != null -> {
                if (sound.none { it.id == lead }) lead = (sound.getOrNull(1) ?: sound.firstOrNull())?.id ?: -1
                if (sound.none { it.id == bed } || lead == bed) bed = sound.firstOrNull { it.id != lead }?.id ?: -1
                updateMix()
                lead
            }
            selectedAudio >= 0 -> selectedAudio
            preferred != null -> preferred
            else -> info?.audio ?: -1
        }
        if (pid >= 0 && engine.audioTrack != pid) engine.setAudioTrack(pid)
        val target = when {
            commentary != null || mode == "off" -> -1
            primary != null -> secondary
            explicitSpu >= 0 -> explicitSpu
            mode == "auto" && (info?.chinese ?: -1) >= 0 -> info!!.chinese
            mode == "auto" && info == null -> metadata().firstOrNull { t ->
                t.language in listOf("zho","chi","zh","cmn") && subtitles().any { it.id == t.id }
            }?.id ?: engine.spuTrack
            else -> info?.subtitle ?: -1
        }
        if (target != engine.spuTrack && engine.setSpuTrack(target)) p.picture.reset()
        // VLC handles one embedded track. Decode a second HDMV PG plane on the existing disc reader.
        val second = if (!external && target >= 0 && secondary != target && allowSecondary(secondary)) secondary else -1
        if (second != bitmapId) {
            p.disc?.secondTrack(second)
            p.clearSecondary()
            bitmapId = second
        }
        engine.setAudioDelay(audioDelay * 1000)
        engine.setSpuDelay(offset * 1000)
    }
    fun close() {
        ++version; ++revision
        source.cancel()
        p.ui.removeCallbacks(recheck)
        p.ui.removeCallbacks(render)
        surface.close()
    }
}
