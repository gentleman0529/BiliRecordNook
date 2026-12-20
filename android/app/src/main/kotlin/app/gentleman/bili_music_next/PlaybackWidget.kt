package app.gentleman.bili_music_next

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.BitmapShader
import android.graphics.Matrix
import android.graphics.Shader
import android.os.Handler
import android.os.Looper
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.session.MediaControllerCompat
import android.view.KeyEvent
import android.view.View
import android.widget.RemoteViews
import com.ryanheise.audioservice.AudioService
import com.ryanheise.audioservice.MediaButtonReceiver
import java.net.HttpURLConnection
import java.net.URI
import java.util.concurrent.Executors

class PlaybackWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        render(context)
        fetchCover(context)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action != CYCLE) return
        val pending = goAsync()
        val app = context.applicationContext
        val handler = Handler(Looper.getMainLooper())
        lateinit var browser: MediaBrowserCompat
        var completed = false
        fun finish() {
            if (completed) return
            completed = true
            browser.disconnect()
            pending.finish()
        }
        browser = MediaBrowserCompat(
            app, ComponentName(app, AudioService::class.java),
            object : MediaBrowserCompat.ConnectionCallback() {
                override fun onConnected() {
                    try {
                        MediaControllerCompat(app, browser.sessionToken)
                            .transportControls.sendCustomAction("cycle_mode", null)
                    } finally {
                        finish()
                    }
                }
                override fun onConnectionFailed() = finish()
                override fun onConnectionSuspended() = finish()
            }, null
        )
        handler.postDelayed({ finish() }, 3000L)
        browser.connect()
    }

    companion object {
        private data class Artwork(val url: String, val vinyl: Bitmap, val tint: Int)

        private const val PREFS = "player_widget"
        private const val CYCLE = "app.gentleman.bili_music_next.CYCLE_MODE"
        private val artworkWorker = Executors.newSingleThreadExecutor()
        @Volatile private var pendingArt = ""
        @Volatile private var artwork: Artwork? = null

        fun save(
            context: Context, title: String, author: String, url: String,
            playing: Boolean, spinning: Boolean, mode: String
        ) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            prefs.edit().putString("title", title).putString("author", author)
                .putString("url", url).putBoolean("playing", playing)
                .putBoolean("spinning", spinning)
                .putString("mode", mode).apply()
            render(context)
            fetchCover(context)
        }

        private fun fetchCover(context: Context) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val url = prefs.getString("url", "").orEmpty()
            val manager = AppWidgetManager.getInstance(context)
            val widget = ComponentName(context, PlaybackWidget::class.java)
            if (url.isEmpty() || url == artwork?.url || url == pendingArt ||
                manager.getAppWidgetIds(widget).isEmpty()) return
            pendingArt = url
            val app = context.applicationContext
            artworkWorker.execute {
                try {
                    if (prefs.getString("url", "") != url) return@execute
                    val cover = readCover(url) ?: return@execute
                    if (prefs.getString("url", "") != url) return@execute
                    artwork = Artwork(url, vinylCover(cover), coverTint(cover))
                    render(app)
                } finally {
                    if (pendingArt == url) pendingArt = ""
                }
            }
        }

        private fun readCover(address: String): Bitmap? {
            val uri = try { URI(address) } catch (_: Exception) { return null }
            val host = uri.host?.lowercase().orEmpty()
            if (uri.scheme != "https" || !host.endsWith(".hdslb.com")) return null
            val connection = uri.toURL().openConnection() as HttpURLConnection
            return try {
                connection.connectTimeout = 5000
                connection.readTimeout = 5000
                connection.instanceFollowRedirects = false
                connection.setRequestProperty("Referer", "https://www.bilibili.com/")
                if (connection.responseCode != 200) return null
                val options = BitmapFactory.Options().apply { inSampleSize = 4 }
                connection.inputStream.use { stream ->
                    BitmapFactory.decodeStream(stream, null, options)
                }
            } catch (_: Exception) {
                null
            } finally {
                connection.disconnect()
            }
        }

        private fun coverTint(cover: Bitmap): Int {
            val size = 12
            val sample = Bitmap.createScaledBitmap(cover, size, size, true)
            val pixels = IntArray(size * size)
            sample.getPixels(pixels, 0, size, 0, 0, size, size)
            if (sample !== cover) sample.recycle()
            return Color.argb(
                46,
                pixels.sumOf { Color.red(it) } / pixels.size,
                pixels.sumOf { Color.green(it) } / pixels.size,
                pixels.sumOf { Color.blue(it) } / pixels.size
            )
        }

        private fun vinylCover(cover: Bitmap): Bitmap {
            val bitmap = Bitmap.createBitmap(184, 184, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG)
            paint.shader = LinearGradient(
                12f, 6f, 174f, 178f,
                Color.rgb(54, 47, 59), Color.rgb(16, 14, 21),
                Shader.TileMode.CLAMP
            )
            canvas.drawCircle(92f, 92f, 87f, paint)
            paint.shader = null
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = 1.9f
            paint.color = Color.argb(92, 255, 245, 237)
            for (radius in listOf(86f, 76f, 66f, 59f)) {
                canvas.drawCircle(92f, 92f, radius, paint)
            }
            paint.style = Paint.Style.FILL
            paint.alpha = 255
            paint.isFilterBitmap = true
            val labelRadius = 55f
            val labelSize = 2 * labelRadius
            val scale = labelSize / minOf(cover.width, cover.height)
            paint.shader = BitmapShader(cover, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
                setLocalMatrix(Matrix().apply {
                    setScale(scale, scale)
                    postTranslate(92f - cover.width * scale / 2, 92f - cover.height * scale / 2)
                })
            }
            canvas.drawCircle(92f, 92f, labelRadius, paint)
            paint.shader = null
            paint.color = Color.rgb(28, 24, 33)
            canvas.drawCircle(92f, 92f, 5f, paint)
            return bitmap
        }

        private fun render(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, PlaybackWidget::class.java)
            if (manager.getAppWidgetIds(component).isEmpty()) return
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val playing = prefs.getBoolean("playing", false)
            val selectedUrl = prefs.getString("url", "").orEmpty()
            val views = RemoteViews(context.packageName, R.layout.now_playing_widget)
            val title = prefs.getString("title", null)
            views.setTextViewText(R.id.widget_title, if (title == "哔哩 Music" && selectedUrl.isEmpty()) "Music" else title ?: "Music")
            views.setTextViewText(R.id.widget_author, prefs.getString("author", "点此打开播放器"))
            views.setImageViewResource(R.id.widget_play, if (playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
            views.setContentDescription(R.id.widget_play, if (playing) "暂停" else "播放")
            val mode = prefs.getString("mode", "列表循环")
            views.setImageViewResource(R.id.widget_mode, when (mode) {
                "随机播放" -> R.drawable.ic_widget_shuffle
                "单曲循环" -> R.drawable.ic_widget_repeat_one
                else -> R.drawable.ic_widget_repeat
            })
            views.setContentDescription(R.id.widget_mode, mode)
            val currentArtwork = artwork?.takeIf { it.url == selectedUrl }
            views.setInt(R.id.widget_tint, "setBackgroundColor", currentArtwork?.tint ?: Color.TRANSPARENT)
            val spinning = prefs.getBoolean("spinning", false)
            views.removeAllViews(R.id.widget_rotation)
            views.setViewVisibility(R.id.widget_cover, if (spinning) View.INVISIBLE else View.VISIBLE)
            if (spinning) {
                val record = RemoteViews(context.packageName, R.layout.widget_spinning_record)
                setCover(record, R.id.widget_spinning_cover, currentArtwork)
                record.setDisplayedChild(R.id.widget_record_flipper, 0)
                views.addView(R.id.widget_rotation, record)
            } else {
                setCover(views, R.id.widget_cover, currentArtwork)
            }
            val open = Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            views.setOnClickPendingIntent(R.id.widget_open, PendingIntent.getActivity(context, 0, open, flags))
            views.setOnClickPendingIntent(R.id.widget_previous, key(context, KeyEvent.KEYCODE_MEDIA_PREVIOUS))
            views.setOnClickPendingIntent(R.id.widget_play, key(context, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE))
            views.setOnClickPendingIntent(R.id.widget_next, key(context, KeyEvent.KEYCODE_MEDIA_NEXT))
            views.setOnClickPendingIntent(R.id.widget_mode, PendingIntent.getBroadcast(
                context, 4, Intent(context, PlaybackWidget::class.java).setAction(CYCLE), flags
            ))
            manager.updateAppWidget(component, views)
        }

        private fun setCover(views: RemoteViews, viewId: Int, artwork: Artwork?) {
            if (artwork != null) {
                views.setImageViewBitmap(viewId, artwork.vinyl)
            } else {
                views.setImageViewResource(viewId, R.drawable.ic_widget_vinyl)
            }
        }

        private fun key(context: Context, code: Int): PendingIntent {
            val action = Intent(Intent.ACTION_MEDIA_BUTTON, null, context, MediaButtonReceiver::class.java)
                .putExtra(Intent.EXTRA_KEY_EVENT, KeyEvent(KeyEvent.ACTION_DOWN, code))
            return PendingIntent.getBroadcast(
                context, code, action, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }
    }
}
