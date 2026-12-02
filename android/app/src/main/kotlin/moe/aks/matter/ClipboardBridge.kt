package moe.aks.matter

import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors

class ClipboardBridge(activity: Activity, messenger: BinaryMessenger) {
    init {
        MethodChannel(messenger, "moe.aks.matter/clipboard").setMethodCallHandler { call, result ->
            if (call.method != "readFiles") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                val manager = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                val clip = manager.primaryClip
                val items = (0 until (clip?.itemCount ?: 0))
                    .mapNotNull { clip?.getItemAt(it) }
                // Web links are text, not attachments: only local schemes can
                // legitimately fail and therefore block the plain-text fallback.
                val hasExplicitAttachment = items.any {
                    val scheme = it.uri?.scheme?.lowercase()
                    scheme == "content" || scheme == "file"
                }
                val direct = items.flatMap {
                    ClipboardSources.candidates(
                        it.uri?.toString(),
                        it.text?.toString(),
                        it.htmlText,
                    )
                }.distinct()
                // Guessed paths need disk checks, so they are resolved inside the
                // executor: never block the UI thread on FUSE or StrictMode I/O.
                val guessed = items.flatMap {
                    ClipboardSources.inferredPaths(it.text?.toString(), it.htmlText)
                }.distinct()
                if (direct.isEmpty() && guessed.isEmpty()) {
                    result.success(emptyList<Map<String, Any?>>())
                    return@setMethodCallHandler
                }
                executor.execute {
                    try {
                        val resolver = activity.contentResolver
                        val explicitSources = items.mapNotNull { it.uri?.toString() }
                            .filter { it.startsWith("content://", true) || it.startsWith("file://", true) }
                            .map { ClipboardSources.sourceIdentity(it) }.toSet()
                        val warnings = mutableListOf<String>()
                        val sources = (direct + guessed.mapNotNull {
                            ClipboardSources.resolveInferredFile(it)
                        }).distinctBy { ClipboardSources.sourceIdentity(it) }
                        var total = 0
                        val failures = mutableListOf<String>()
                        val files = mutableListOf<Map<String, Any?>>()
                        for (source in sources) {
                            try {
                                val remaining = maxBytes - total
                                require(remaining > 0) { "剪贴板附件超过 64MB 限制" }
                                val file = readSource(resolver, source, remaining)
                                total += file.bytes.size
                                require(total <= maxBytes) { "剪贴板附件超过 64MB 限制" }
                                files.add(
                                    mapOf(
                                        "name" to file.name,
                                        "mime" to file.mime,
                                        "bytes" to file.bytes,
                                    ),
                                )
                            } catch (error: Exception) {
                                // A single unreadable item must not discard the rest.
                                val message = error.message ?: "无法读取剪贴板文件"
                                failures.add(message)
                                if (ClipboardSources.sourceIdentity(source) in explicitSources) {
                                    warnings.add(message)
                                }
                            }
                        }
                        // Guesses from text/HTML must not block plain-text paste.
                        // Explicit file attachments still report permission/read failures.
                        require(files.isNotEmpty() || !hasExplicitAttachment) { failures.first() }
                        activity.runOnUiThread {
                            result.success(if (files.isNotEmpty() && warnings.isNotEmpty()) {
                                mapOf("files" to files, "warnings" to warnings)
                            } else files)
                        }
                    } catch (error: Exception) {
                        activity.runOnUiThread { result.error("clipboard_read_failed", error.message, null) }
                    }
                }
            } catch (error: Exception) {
                result.error("clipboard_read_failed", error.message, null)
            }
        }
    }

    private class ClipboardFile(val name: String, val mime: String?, val bytes: ByteArray)

    private fun readSource(
        resolver: android.content.ContentResolver,
        source: String,
        remaining: Int,
    ): ClipboardFile {
        ClipboardSources.dataUri(source)?.let { data ->
            val payload = data.base64.replace(whitespace, "")
            require(payload.length / 4 * 3 <= remaining) { "剪贴板附件超过 64MB 限制" }
            val bytes = Base64.decode(payload, Base64.DEFAULT)
            require(bytes.isNotEmpty()) { "无法读取剪贴板图片" }
            return ClipboardFile("clipboard_image", data.mime, bytes)
        }
        if (source.startsWith("content://", ignoreCase = true)) {
            val uri = Uri.parse(source)
            var name: String? = uri.lastPathSegment
            resolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex >= 0 && !cursor.isNull(nameIndex)) {
                        name = cursor.getString(nameIndex)
                    }
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                        require(cursor.getLong(sizeIndex) <= remaining) { "剪贴板附件超过 64MB 限制" }
                    }
                }
            }
            val file = readStreamBytes(resolver.openInputStream(uri), remaining)
            return ClipboardFile(
                name?.substringAfterLast('/')?.substringAfterLast('\\')
                    ?.takeIf { it.isNotBlank() } ?: "clipboard_attachment",
                resolver.getType(uri),
                file,
            )
        }
        val uri = if (source.startsWith("file://", ignoreCase = true)) {
            Uri.parse(source)
        } else {
            Uri.fromFile(File(source))
        }
        val path = uri.path ?: error("无法读取剪贴板文件")
        val file = File(path)
        require(file.length() <= remaining) { "剪贴板附件超过 64MB 限制" }
        val bytes = readStreamBytes(file.inputStream(), remaining)
        return ClipboardFile(file.name.takeIf { it.isNotBlank() } ?: "clipboard_attachment", null, bytes)
    }

    private fun readStreamBytes(
        input: java.io.InputStream?,
        remaining: Int,
    ): ByteArray {
        requireNotNull(input) { "无法读取剪贴板文件" }
        return input.use {
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = it.read(buffer)
                if (count < 0) break
                require(output.size() + count <= remaining) { "剪贴板附件超过 64MB 限制" }
                output.write(buffer, 0, count)
            }
            output.toByteArray()
        }
    }

    companion object {
        private const val maxBytes = 64 * 1024 * 1024
        private val whitespace = Regex("\\s+")
        private val executor = Executors.newSingleThreadExecutor()
    }
}
