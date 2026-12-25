package app.gentleman.bili_music_next

import android.app.Activity
import android.content.Intent
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.concurrent.Executors

class MainActivity : AudioServiceActivity() {
    private var pendingFile: MethodChannel.Result? = null
    private var exportData: String? = null
    private val files = Executors.newSingleThreadExecutor()

    private var deviceChannel: MethodChannel? = null

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.hasExtra("widgetDestination")) {
            deviceChannel?.invokeMethod("widgetTap", null)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        deviceChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.gentleman.bili_music_next/device")
        deviceChannel?.setMethodCallHandler { method, result ->
                when (method.method) {
                    "takeWidgetDestination" -> {
                        val target = intent.getStringExtra("widgetDestination")
                        intent.removeExtra("widgetDestination")
                        result.success(target)
                    }
                    "widget" -> {
                        PlaybackWidget.save(
                            applicationContext,
                            method.argument<String>("title").orEmpty(),
                            method.argument<String>("author").orEmpty(),
                            method.argument<String>("art").orEmpty(),
                            method.argument<Boolean>("playing") ?: false,
                            method.argument<Boolean>("spinning") ?: false,
                            method.argument<String>("mode").orEmpty(),
                            method.argument<Boolean>("idle") ?: false
                        )
                        result.success(null)
                    }
                    "importLibrary" -> openFile(false, null, result)
                    "exportLibrary" -> openFile(true, method.arguments as? String, result)
                    "scanLocalAudio" -> openAudioFolder(result)
                    else -> result.notImplemented()
                }
            }
    }

    @Suppress("DEPRECATION")
    private fun openAudioFolder(result: MethodChannel.Result) {
        if (pendingFile != null) {
            result.error("busy", "已有一个文件窗口打开", null)
            return
        }
        pendingFile = result
        try {
            val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                .putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            startActivityForResult(picker, SCAN_AUDIO)
        } catch (error: Exception) {
            pendingFile = null
            result.error("file", error.localizedMessage ?: "无法打开目录选择器", null)
        }
    }

    @Suppress("DEPRECATION")
    private fun openFile(save: Boolean, data: String?, result: MethodChannel.Result) {
        if (pendingFile != null) {
            result.error("busy", "已有一个文件窗口打开", null)
            return
        }
        pendingFile = result
        exportData = data
        val action = if (save) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT
        val picker = Intent(action).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = if (save) "application/json" else "*/*"
            if (save) putExtra(Intent.EXTRA_TITLE, "bili-music-library.json")
        }
        try {
            startActivityForResult(picker, if (save) EXPORT else IMPORT)
        } catch (error: Exception) {
            pendingFile = null
            exportData = null
            result.error("file", error.localizedMessage ?: "无法打开文件窗口", null)
        }
    }

    @Deprecated("Used by the Storage Access Framework callback")
    override fun onActivityResult(request: Int, status: Int, intent: Intent?) {
        super.onActivityResult(request, status, intent)
        if (request != IMPORT && request != EXPORT && request != SCAN_AUDIO) return
        val result = pendingFile ?: return
        val text = exportData
        pendingFile = null
        exportData = null
        val uri = intent?.data
        if (status != Activity.RESULT_OK || uri == null) {
            result.success(if (request == EXPORT) false else null)
            return
        }
        files.execute {
            try {
                val value: Any = if (request == SCAN_AUDIO) {
                    contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    scanLocalAudio(contentResolver, uri)
                } else if (request == EXPORT) {
                    val output = contentResolver.openOutputStream(uri, "wt")
                        ?: throw IOException("无法写入所选位置")
                    output.bufferedWriter(Charsets.UTF_8).use { it.write(text.orEmpty()) }
                    true
                } else {
                    val input = contentResolver.openInputStream(uri)
                        ?: throw IOException("无法读取所选文件")
                    input.use { stream ->
                        val bytes = ByteArrayOutputStream()
                        val buffer = ByteArray(8192)
                        while (true) {
                            val read = stream.read(buffer)
                            if (read < 0) break
                            if (bytes.size() + read > 24 * 1024 * 1024) {
                                throw IOException("音乐库备份超过 24 MiB")
                            }
                            bytes.write(buffer, 0, read)
                        }
                        bytes.toString("UTF-8").removePrefix("\uFEFF")
                    }
                }
                runOnUiThread { result.success(value) }
            } catch (error: Exception) {
                runOnUiThread { result.error("file", error.localizedMessage, null) }
            }
        }
    }

    override fun onDestroy() {
        files.shutdown()
        super.onDestroy()
    }

    companion object {
        private const val IMPORT = 381
        private const val EXPORT = 382
        private const val SCAN_AUDIO = 383
    }
}
