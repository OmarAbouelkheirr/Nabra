package com.minqari.app.min_qari

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import java.io.File
import java.io.FileOutputStream

class MediaReadException(val code: String, message: String) : Exception(message)

class DecodeCancelled : Exception()

object IncomingShare {
    const val EXTRA_HANDLED = "nabra_share_handled"
    const val MAX_BYTES = 180L * 1024L * 1024L
    private const val PREFIX = "nabra-share-"

    fun sweep(context: Context) {
        context.cacheDir.listFiles()?.forEach { file ->
            if (file.isFile && file.name.startsWith(PREFIX)) {
                file.delete()
            }
        }
    }

    fun take(context: Context, intent: Intent?): Map<String, Any?>? {
        if (intent == null) return null
        val action = intent.action ?: return null
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return null
        if (intent.getBooleanExtra(EXTRA_HANDLED, false)) return null
        intent.putExtra(EXTRA_HANDLED, true)
        return payload(context, intent)
    }

    fun displayName(context: Context, uri: Uri): String? {
        if (uri.scheme == "file") return uri.lastPathSegment
        return try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return null
                val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (index < 0 || cursor.isNull(index)) null else cursor.getString(index)
            }
        } catch (_: Exception) {
            uri.lastPathSegment
        }
    }

    fun copyToCache(context: Context, uriString: String, active: () -> Boolean): Map<String, Any?> {
        if (!active()) throw DecodeCancelled()
        val uri = Uri.parse(uriString)
        val scheme = uri.scheme?.lowercase()
        if (scheme == "http" || scheme == "https") {
            throw MediaReadException("url", "مشاركة الروابط غير مدعومة. شارك ملف الصوت أو الفيديو نفسه.")
        }
        if (scheme != "content" && scheme != "file") {
            throw MediaReadException("unsupported", "صيغة الملف غير مدعومة. شارك ملف صوت أو فيديو مثل mp3 أو m4a أو mp4.")
        }
        val name = displayName(context, uri)
        val knownSize = sizeOf(context, uri)
        if (knownSize > MAX_BYTES) {
            throw MediaReadException("too_large", "الملف كبير جدًا. جرّب مقطعًا أقصر.")
        }
        val destination = File(context.cacheDir, PREFIX + System.nanoTime() + extensionSuffix(name))
        try {
            val input = try {
                context.contentResolver.openInputStream(uri)
            } catch (_: SecurityException) {
                null
            } ?: throw MediaReadException("inaccessible", "تعذّر الوصول إلى الملف. أعد المشاركة من التطبيق الأصلي.")
            input.use { stream ->
                FileOutputStream(destination).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        if (!active()) throw DecodeCancelled()
                        val read = stream.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > MAX_BYTES) {
                            throw MediaReadException("too_large", "الملف كبير جدًا. جرّب مقطعًا أقصر.")
                        }
                        output.write(buffer, 0, read)
                    }
                    if (total == 0L) {
                        throw MediaReadException("empty", "الملف فارغ.")
                    }
                }
            }
        } catch (error: DecodeCancelled) {
            destination.delete()
            throw error
        } catch (error: MediaReadException) {
            destination.delete()
            throw error
        } catch (_: Exception) {
            destination.delete()
            throw MediaReadException("inaccessible", "تعذّر الوصول إلى الملف. أعد المشاركة من التطبيق الأصلي.")
        }
        return mapOf(
            "path" to destination.absolutePath,
            "name" to name,
            "size" to destination.length(),
        )
    }

    fun deleteIfTemp(context: Context, path: String) {
        try {
            val cache = context.cacheDir.canonicalFile
            val target = File(path).canonicalFile
            val insideCache = target.path.startsWith(cache.path + File.separator)
            if (insideCache && target.isFile && target.name.startsWith(PREFIX)) {
                target.delete()
            }
        } catch (_: Exception) {
        }
    }

    private fun payload(context: Context, intent: Intent): Map<String, Any?> {
        val uris = linkedSetOf<Uri>()
        streamUri(intent)?.let { uris.add(it) }
        streamList(intent)?.let { uris.addAll(it) }
        val clip = intent.clipData
        if (clip != null) {
            for (index in 0 until clip.itemCount) {
                clip.getItemAt(index)?.uri?.let { uris.add(it) }
            }
        }
        val readFlags = intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION
        if (readFlags != 0) {
            for (uri in uris) {
                try {
                    context.contentResolver.takePersistableUriPermission(uri, readFlags)
                } catch (_: Exception) {
                }
            }
        }
        val fallbackMime = intent.type
        val files = uris.map { uri ->
            mapOf(
                "uri" to uri.toString(),
                "name" to displayName(context, uri),
                "mime" to (mimeOf(context, uri) ?: fallbackMime),
                "size" to sizeOf(context, uri),
            )
        }
        return mapOf(
            "multiple" to (intent.action == Intent.ACTION_SEND_MULTIPLE || uris.size > 1),
            "mime" to fallbackMime,
            "text" to intent.getStringExtra(Intent.EXTRA_TEXT),
            "files" to files,
        )
    }

    private fun sizeOf(context: Context, uri: Uri): Long {
        if (uri.scheme == "file") {
            val path = uri.path ?: return -1L
            val file = File(path)
            return if (file.isFile) file.length() else -1L
        }
        try {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (index >= 0 && !cursor.isNull(index)) {
                        val size = cursor.getLong(index)
                        if (size >= 0L) return size
                    }
                }
            }
        } catch (_: Exception) {
        }
        return try {
            context.contentResolver.openFileDescriptor(uri, "r")?.use { descriptor ->
                val size = descriptor.statSize
                if (size >= 0L) size else -1L
            } ?: -1L
        } catch (_: Exception) {
            -1L
        }
    }

    private fun mimeOf(context: Context, uri: Uri): String? {
        return try {
            context.contentResolver.getType(uri)
        } catch (_: Exception) {
            null
        }
    }

    private fun extensionSuffix(name: String?): String {
        if (name.isNullOrBlank()) return ""
        val base = name.substringAfterLast('/').substringAfterLast('\\')
        val dot = base.lastIndexOf('.')
        if (dot <= 0 || dot == base.length - 1) return ""
        val extension = base.substring(dot + 1).lowercase()
        if (!extension.matches(Regex("^[a-z0-9]{1,5}$"))) return ""
        return ".$extension"
    }

    private fun streamUri(intent: Intent): Uri? {
        return if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }
    }

    @Suppress("DEPRECATION")
    private fun streamList(intent: Intent): ArrayList<Uri>? {
        return if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
        }
    }
}
