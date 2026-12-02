package moe.aks.matter

import java.io.File

/**
 * Turns one clipboard item's flavors into candidate file sources.
 *
 * Android apps disagree about where they put a copied image: a content URI in
 * [android.content.ClipData.Item.uri], the same URI as plain text, a filesystem
 * path, or a base64 `data:` URL embedded in HTML. Only the first shape used to
 * be read, so images copied from several apps produced an empty result and the
 * composer silently fell back to pasting text.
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

    /** Candidate sources in clipboard order, de-duplicated. */
    fun candidates(uri: String?, text: String?, html: String?): List<String> {
        val found = LinkedHashSet<String>()
        addSource(found, uri)
        if (text != null) {
            // Paths may contain spaces. Only infer whole, readable local files;
            // slash commands and path fragments in prose are ordinary text.
            text.lineSequence().map { it.trim() }.filter { it.startsWith("/") }
                .filter { File(it).isFile && File(it).canRead() }
                .forEach { found.add(it) }
            // Some apps put several URIs in one plain-text item.
            text.split(whitespace).filterNot { it.startsWith("/") }
                .forEach { addSource(found, it) }
        }
        if (html != null) {
            imageTagPattern.findAll(html).forEach { match ->
                val src = match.groupValues.drop(1).firstOrNull { it.isNotEmpty() }
                if (src != null) addSource(found, unescapeHtml(src))
            }
        }
        return found.toList()
    }

    /** Parsed base64 `data:` URI, or null when the value is not one. */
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

    private fun addSource(into: MutableSet<String>, raw: String?) {
        val value = raw?.trim() ?: return
        if (value.isEmpty()) return
        when {
            value.startsWith("content://", ignoreCase = true) -> into.add(value)
            value.startsWith("file://", ignoreCase = true) -> into.add(value)
            value.startsWith("/") -> into.add(value)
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
