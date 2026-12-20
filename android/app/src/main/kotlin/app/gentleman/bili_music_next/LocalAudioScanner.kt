package app.gentleman.bili_music_next

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.IOException
import java.util.ArrayDeque
import java.util.Locale

private val audioExtensions = setOf("mp3", "m4a", "flac", "wav", "ogg", "opus", "aac", "amr")

internal fun scanLocalAudio(resolver: ContentResolver, tree: Uri): List<Map<String, Any>> {
    val root = DocumentsContract.getTreeDocumentId(tree)
    val directories = ArrayDeque<String>().apply { add(root) }
    val visited = mutableSetOf(root)
    val results = mutableListOf<Map<String, Any>>()
    val columns = arrayOf(
        Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
        Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE
    )
    while (directories.isNotEmpty()) {
        val parent = directories.removeFirst()
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parent)
        val cursor = resolver.query(children, columns, null, null, null)
            ?: throw IOException("无法读取所选目录")
        cursor.use {
            while (it.moveToNext()) {
                val id = it.getString(0) ?: continue
                val name = it.getString(1).orEmpty()
                val mime = it.getString(2).orEmpty()
                if (mime == Document.MIME_TYPE_DIR) {
                    if (visited.add(id)) directories.add(id)
                    continue
                }
                val extension = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
                if (!mime.startsWith("audio/") && extension !in audioExtensions) continue
                val source = DocumentsContract.buildDocumentUriUsingTree(tree, id)
                results.add(mapOf(
                    "uri" to source.toString(),
                    "title" to name.substringBeforeLast('.').ifBlank { name.ifBlank { "本地音频" } },
                    "bytes" to it.getLong(3)
                ))
            }
        }
    }
    return results.sortedBy { (it["title"] as String).lowercase(Locale.ROOT) }
}
