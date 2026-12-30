package io.github.zichaoxu.iris

import android.app.*
import android.content.*
import android.media.*
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder

/** Media controls and audio interruptions use the currently open player. */
class SystemPlayback(private val p: Player) : MediaSession.Callback() {
    private val context = p.activity
    private val session = MediaSession(context,"Iris")
    private val audio = context.getSystemService(AudioManager::class.java)
    private val service = Intent(context, AudioService::class.java)
    private var active = false
    private var requested = false
    private var interrupted = false
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
        .setAudioAttributes(AudioAttributes.Builder().setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
            .setUsage(AudioAttributes.USAGE_MEDIA).build())
        .setOnAudioFocusChangeListener { value ->
            if (p.closed) return@setOnAudioFocusChangeListener
            when (value) {
                AudioManager.AUDIOFOCUS_GAIN -> {
                    if (interrupted && p.paused) p.togglePlay()
                    interrupted = false
                }
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                    interrupted = p.engine.isPlaying
                    if (interrupted) p.pause()
                }
                AudioManager.AUDIOFOCUS_LOSS -> {
                    requested = false; interrupted = false
                    if (p.engine.isPlaying) p.pause()
                }
            }
        }.build()
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(c: Context, intent: Intent) {
            if (!p.closed && p.engine.isPlaying) { interrupted = false; p.pause() }
        }
    }
    init {
        session.setCallback(this)
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(noisy,filter,Context.RECEIVER_NOT_EXPORTED)
        else context.registerReceiver(noisy,filter)
    }

    fun update() {
        if (p.closed) return
        if (!p.paused && !requested) requested = audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        session.isActive = true
        session.setMetadata(MediaMetadata.Builder().putString(MediaMetadata.METADATA_KEY_TITLE,p.name)
            .putLong(MediaMetadata.METADATA_KEY_DURATION,p.duration()).build())
        session.setPlaybackState(PlaybackState.Builder()
            .setActions(PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PLAY_PAUSE or
                PlaybackState.ACTION_SEEK_TO or PlaybackState.ACTION_FAST_FORWARD or PlaybackState.ACTION_REWIND)
            .setState(if (p.paused) PlaybackState.STATE_PAUSED else PlaybackState.STATE_PLAYING,p.position(),p.speed).build())
        val needed = p.prefs.getBoolean("player.backgroundAudio",false) && !p.ended
        if (needed && !active) {
            service.putExtra("session",session.sessionToken)
            active = runCatching { context.startForegroundService(service) != null }.getOrDefault(false)
            if (!active) p.announce("暂时无法启用后台播放")
        } else if (!needed && active) {
            context.stopService(service); active = false
        }
    }
    override fun onPlay() { if (!p.closed && p.paused) p.togglePlay() }
    override fun onPause() { if (!p.closed) p.pause() }
    override fun onSeekTo(pos: Long) { if (!p.closed) p.jump(pos) }
    override fun onFastForward() { if (!p.closed) p.skip(1) }
    override fun onRewind() { if (!p.closed) p.skip(-1) }
    fun close() {
        context.unregisterReceiver(noisy)
        if (active) context.stopService(service)
        audio.abandonAudioFocusRequest(focus)
        session.release()
    }
}

class AudioService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null
    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val token = intent?.getParcelableExtra<MediaSession.Token>("session")
        val id = "iris.playback"
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(id,"后台播放音频",NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this,0,Intent(this,MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this,id).setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle("Iris").setContentText("后台播放音频").setOngoing(true).setContentIntent(open)
            .setStyle(Notification.MediaStyle().setMediaSession(token)).build()
        startForeground(1,notification)
        return START_NOT_STICKY
    }
}
