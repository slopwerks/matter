package moe.aks.matter

import java.io.File

/**
 * Turns one clipboard item's flavors into candidate file sources.
 *
 * Android apps disagree about where they put a copied image: a content URI in
 * ClipData.Item.uri, the same URI as plain text, a filesystem path, or a base64
 * data: URL embedded in HTML. Only the first shape used to be read, so images
 * copied from several apps produced an empty result and the composer silently
 * fell back to pasting text.
 *
 * Local paths are only a guess: copying prose such as /system/build.prop must
 * stay plain text, and guessed paths must never expose app-private or system
 * files that share our UID. inferredPaths therefore only reports candidates and
 * leaves the disk checks to resolveInferredFile, which runs off the UI thread.
 *
 * This object stays free of Android imports so it can be unit tested on the JVM.
 */
internal data class ClipboardDataUri(val mime: String, val base64: String)

internal object ClipboardSources {
    private val dataUriPattern = Regex(
        "^data:([^,]*),(.*)$",
        setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
    )
    private val imageTagPattern = Regex(
        "<img\\b[^>]*?\\bsrc\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))",
        RegexOption.IGNORE_CASE,
    )
    private val whitespace = Regex("\\s+")

    /** Directories a guessed path may live in: shared storage only. */
    val sharedRoots = listOf(
        "/storage/",
        "/sdcard",
        "/mnt/user",
        "/mnt/media_rw",
        "/data/media",
    )

    /** Paths that must never be read, even if they sit under a shared root. */
    private val deniedRoots = listOf(
        "/proc",
        "/sys",
        "/system",
        "/vendor",
        "/apex",
        "/root",
        "/data/data",
        "/data/user/0",
        "/data/local",
    )

    /** Media extensions worth turning a copied path into an attachment for. */
    val inferredExtensions = setOf(
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "heif", "avif",
        "mp4", "mov", "m4v", "webm", "mkv", "3gp",
        "mp3", "m4a", "ogg", "opus", "wav", "flac", "aac",
    )

    /** Sources that can be read without touching the disk, de-duplicated. */
    fun candidates(uri: String?, text: String?, html: String?): List<String> {
        val found = LinkedHashSet<String>()
        addUri(found, uri)
        if (text != null) {
            // Some apps put several URIs in one plain-text item.
            text.split(whitespace).forEach { addUri(found, it) }
        }
        if (html != null) {
            imageTagPattern.findAll(html).forEach { match ->
                val src = match.groupValues.drop(1).firstOrNull { it.isNotEmpty() }
                if (src != null) addUri(found, unescapeHtml(src))
            }
        }
        return found.toList()
    }

    /**
     * Absolute paths mentioned in copied text. Never proves the file exists;
     * pass each value to [resolveInferredFile] before reading it.
     */
    fun inferredPaths(text: String?, html: String?): List<String> {
        val found = LinkedHashSet<String>()
        fun add(value: String?) {
            val trimmed = value?.trim() ?: return
            if (trimmed.startsWith("/") && !trimmed.contains("://")) found.add(trimmed)
        }
        text?.lineSequence()?.forEach { add(it) }
        html?.let { source ->
            imageTagPattern.findAll(source).forEach { match ->
                add(match.groupValues.drop(1).firstOrNull { it.isNotEmpty() }?.let(::unescapeHtml))
            }
        }
        return found.toList()
    }

    /**
     * Canonical path of a guessed local file, or null when it is not a readable
     * media file inside shared storage. Resolving symlinks keeps a link inside
     * shared storage from pointing at app-private data.
     */
    fun resolveInferredFile(
        path: String,
        roots: List<String> = sharedRoots,
        extensions: Set<String> = inferredExtensions,
    ): String? {
        val canonical = try {
            File(path).canonicalFile
        } catch (_: java.io.IOException) {
            return null
        }
        val canonicalPath = canonical.path
        if (deniedRoots.any { canonicalPath == it || canonicalPath.startsWith("$it/") }) {
            return null
        }
        if (roots.none { canonicalPath.startsWith(it) }) return null
        val extension = canonicalPath.substringAfterLast('.', "").lowercase()
        if (extension !in extensions) return null
        return if (canonical.isFile && canonical.canRead()) canonicalPath else null
    }

    /** Parsed base64 data: URI, or null when the value is not one. */
    fun dataUri(value: String): ClipboardDataUri? {
        val match = dataUriPattern.matchEntire(value.trim()) ?: return null
        val header = match.groupValues[1]
        val payload = match.groupValues[2]
        if (payload.isBlank()) return null
        val parts = header.split(';').map { it.trim() }.filter { it.isNotEmpty() }
        val mime = parts.firstOrNull { it.contains('/') }?.lowercase() ?: return null
        if (parts.none { it.equals("base64", ignoreCase = true) }) return null
        return ClipboardDataUri(mime, payload)
    }

    private fun addUri(into: MutableSet<String>, raw: String?) {
        val value = raw?.trim() ?: return
        if (value.isEmpty()) return
        when {
            value.startsWith("content://", ignoreCase = true) -> into.add(value)
            value.startsWith("file://", ignoreCase = true) -> into.add(value)
            value.startsWith("data:", ignoreCase = true) -> {
                if (dataUri(value)?.mime?.startsWith("image/") == true) {
                    into.add(value)
                }
            }
            else -> Unit
        }
    }

    private fun unescapeHtml(value: String): String = value
        .replace("&amp;", "&")
        .replace("&#38;", "&")
        .replace("&quot;", "\"")
        .replace("&#34;", "\"")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
}
