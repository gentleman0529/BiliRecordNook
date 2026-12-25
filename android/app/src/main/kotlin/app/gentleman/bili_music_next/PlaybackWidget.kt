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
import android.graphics.SweepGradient
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.session.MediaControllerCompat
import android.util.SizeF
import android.util.TypedValue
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
        private data class Artwork(val url: String, val vinyl: Bitmap, val tint: Bitmap)

        private const val PREFS = "player_widget"
        private const val CYCLE = "app.gentleman.bili_music_next.CYCLE_MODE"
        private val artworkWorker = Executors.newSingleThreadExecutor()
        @Volatile private var pendingArt = ""
        @Volatile private var artwork: Artwork? = null

        fun save(
            context: Context, title: String, author: String, url: String,
            playing: Boolean, spinning: Boolean, mode: String,
            idle: Boolean
        ) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            prefs.edit().putString("title", title).putString("author", author)
                .putString("url", url).putBoolean("playing", playing)
                .putBoolean("spinning", spinning)
                .putBoolean("idle", idle)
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

        private fun coverTint(cover: Bitmap): Bitmap {
            // Use only a sampled hue. No image detail reaches the glass layer.
            val sample = Bitmap.createScaledBitmap(cover, 12, 12, true)
            val pixels = IntArray(144)
            sample.getPixels(pixels, 0, 12, 0, 0, 12, 12)
            if (sample !== cover) sample.recycle()
            val hsv = FloatArray(3)
            var red = 0f
            var green = 0f
            var blue = 0f
            var total = 0f
            for (pixel in pixels) {
                Color.colorToHSV(pixel, hsv)
                val weight = (0.1f + hsv[1] * hsv[2]) * Color.alpha(pixel) / 255f
                red += Color.red(pixel) * weight
                green += Color.green(pixel) * weight
                blue += Color.blue(pixel) * weight
                total += weight
            }
            val divisor = total.coerceAtLeast(1f)
            Color.RGBToHSV((red / divisor).toInt(), (green / divisor).toInt(),
                (blue / divisor).toInt(), hsv)
            if (hsv[1] < 0.1f) hsv[0] = 16f
            val saturation = hsv[1].coerceIn(0.16f, 0.55f)
            val light = Color.HSVToColor(161, floatArrayOf(hsv[0], saturation, 0.57f))
            val dark = Color.HSVToColor(118, floatArrayOf(hsv[0], saturation * 0.68f, 0.24f))
            val tint = Bitmap.createBitmap(128, 64, Bitmap.Config.ARGB_8888)
            val paint = Paint(Paint.DITHER_FLAG).apply {
                shader = LinearGradient(0f, 0f, 116f, 48f, light, dark, Shader.TileMode.CLAMP)
            }
            Canvas(tint).drawPaint(paint)
            return tint
        }

        private fun vinylCover(cover: Bitmap): Bitmap {
            val bitmap = Bitmap.createBitmap(360, 360, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            val center = 180f
            val labelRadius = 129f
            val shadow = Color.rgb(20, 19, 22)
            val sheen = Color.rgb(69, 65, 65)
            paint.shader = SweepGradient(center, center,
                intArrayOf(shadow, sheen, shadow, shadow, sheen, shadow, shadow),
                floatArrayOf(0f, 0.1f, 0.2f, 0.5f, 0.6f, 0.7f, 1f))
            canvas.drawCircle(center, center, 175f, paint)
            paint.shader = null
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = 1.5f
            paint.color = Color.argb(80, 255, 249, 241)
            canvas.drawCircle(center, center, 175f, paint)
            paint.strokeWidth = 1f
            paint.color = Color.argb(30, 255, 249, 241)
            for (radius in 135..170 step 5) {
                canvas.drawCircle(center, center, radius.toFloat(), paint)
            }
            paint.style = Paint.Style.FILL
            paint.alpha = 255
            val scale = 2 * labelRadius / minOf(cover.width, cover.height)
            paint.shader = BitmapShader(cover, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
                setLocalMatrix(Matrix().apply {
                    setScale(scale, scale)
                    postTranslate(center - cover.width * scale / 2, center - cover.height * scale / 2)
                })
            }
            canvas.drawCircle(center, center, labelRadius, paint)
            return bitmap
        }

        private fun render(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, PlaybackWidget::class.java)
            if (manager.getAppWidgetIds(component).isEmpty()) return
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val playing = prefs.getBoolean("playing", false)
            val selectedUrl = prefs.getString("url", "").orEmpty()
            val title = prefs.getString("title", null)
            val open = Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val openPlayer = PendingIntent.getActivity(context, 0, open, flags)
            val legacyIdle = title == null || (!playing && selectedUrl.isEmpty() &&
                prefs.getString("author", "") == "点此打开播放器")
            if (prefs.getBoolean("idle", legacyIdle)) {
                val idle = RemoteViews(context.packageName, R.layout.widget_idle)
                idle.setOnClickPendingIntent(R.id.idle_open, openPlayer)
                fun bind(view: Int, destination: String) {
                    val tap = Intent(open).putExtra("widgetDestination", destination)
                    idle.setOnClickPendingIntent(view, PendingIntent.getActivity(context, view, tap, flags))
                }
                bind(R.id.idle_search, "search")
                bind(R.id.idle_roam, "roam")
                bind(R.id.idle_likes, "favorites")
                bind(R.id.idle_recent, "history")
                manager.updateAppWidget(component, idle)
                return
            }
            val views = RemoteViews(context.packageName, R.layout.now_playing_widget)
            views.setTextViewText(R.id.widget_title, title)
            views.setTextViewText(R.id.widget_author, prefs.getString("author", ""))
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
            views.setImageViewBitmap(R.id.widget_tint, currentArtwork?.tint)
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
            views.setOnClickPendingIntent(R.id.widget_open, openPlayer)
            views.setOnClickPendingIntent(R.id.widget_record, openPlayer)
            views.setOnClickPendingIntent(R.id.widget_previous, key(context, KeyEvent.KEYCODE_MEDIA_PREVIOUS))
            views.setOnClickPendingIntent(R.id.widget_play, key(context, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE))
            views.setOnClickPendingIntent(R.id.widget_next, key(context, KeyEvent.KEYCODE_MEDIA_NEXT))
            views.setOnClickPendingIntent(R.id.widget_mode, PendingIntent.getBroadcast(
                context, 4, Intent(context, PlaybackWidget::class.java).setAction(CYCLE), flags
            ))
            val responsive = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                // The launcher chooses a fitting layout each time the widget is resized.
                fun scaled(scale: Float) = RemoteViews(views).apply {
                    fun pixels(dp: Int) = (dp * scale * context.resources.displayMetrics.density + 0.5f).toInt()
                    setViewPadding(R.id.widget_content, pixels(12), 0, pixels(12), 0)
                    val textScale = scale.coerceAtMost(1.2f)
                    setTextViewTextSize(R.id.widget_title, TypedValue.COMPLEX_UNIT_SP, 15f * textScale)
                    setTextViewTextSize(R.id.widget_author, TypedValue.COMPLEX_UNIT_SP, 11f * textScale)
                    setViewLayoutHeight(R.id.widget_controls, 42f * scale, TypedValue.COMPLEX_UNIT_DIP)
                    setViewLayoutMargin(R.id.widget_controls, RemoteViews.MARGIN_TOP, 5f * scale, TypedValue.COMPLEX_UNIT_DIP)
                    // The previous icon has a 3.5/24 inset before its first visible stroke.
                    setViewPadding(R.id.widget_open, pixels(10), 0, pixels(4), 0)
                    setViewPadding(R.id.widget_previous, pixels(8), pixels(12), 0, pixels(12))
                    setViewPadding(R.id.widget_play, 0, pixels(12), 0, pixels(12))
                    setViewPadding(R.id.widget_next, 0, pixels(12), 0, pixels(12))
                    setViewPadding(R.id.widget_mode, 0, pixels(13), 0, pixels(13))
                }
                RemoteViews(mapOf(
                    SizeF(210f, 96f) to views,
                    SizeF(275f, 112f) to scaled(1.1f),
                    SizeF(300f, 122f) to scaled(1.2f),
                    SizeF(325f, 132f) to scaled(1.3f),
                    SizeF(345f, 142f) to scaled(1.38f)
                ))
            } else views
            manager.updateAppWidget(component, responsive)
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
