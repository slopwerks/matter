package moe.aks.matter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class ClipboardSourcesTest {
    @Test
    fun keepsContentAndFileUris() {
        assertEquals(
            listOf("content://media/external/images/media/42"),
            ClipboardSources.candidates("content://media/external/images/media/42", null, null),
        )
        assertEquals(
            listOf("file:///storage/emulated/0/DCIM/a.png"),
            ClipboardSources.candidates(null, "file:///storage/emulated/0/DCIM/a.png", null),
        )
    }

    @Test
    fun readsUriAndPathFromPlainText() {
        assertEquals(
            emptyList<String>(),
            ClipboardSources.candidates(null, "  /storage/emulated/0/Download/pic.jpg  ", null),
        )
        assertEquals(
            listOf("content://a/1", "content://a/2"),
            ClipboardSources.candidates(null, "content://a/1\ncontent://a/2", null),
        )
    }

    @Test
    fun slashCommandsAndCodeStayPlainText() {
        for (text in listOf("/me", "/shrug", "call /api/messages now", "/api/messages")) {
            assertTrue(text, ClipboardSources.candidates(null, text, null).isEmpty())
        }
    }

    @Test
    fun readsExistingPathWithSpacesWithoutSplittingWords() {
        val file = File.createTempFile("clipboard photo ", ".png")
        try {
            assertEquals(listOf(file.path), ClipboardSources.candidates(null, file.path, null))
            assertTrue(ClipboardSources.candidates(null, "send ${file.path}", null).isEmpty())
        } finally {
            file.delete()
        }
    }

    @Test
    fun ignoresPlainTextAndWebLinks() {
        assertTrue(ClipboardSources.candidates(null, "hello world", null).isEmpty())
        assertTrue(ClipboardSources.candidates(null, "https://example.org/a.png", null).isEmpty())
        assertTrue(ClipboardSources.candidates(null, null, "<p>hi</p>").isEmpty())
    }

    @Test
    fun acceptsBase64ImageDataUris() {
        val source = "data:image/png;base64,iVBORw0KGgo="
        assertEquals(listOf(source), ClipboardSources.candidates(null, source, null))
        assertEquals(ClipboardDataUri("image/png", "iVBORw0KGgo="), ClipboardSources.dataUri(source))
    }

    @Test
    fun rejectsNonImageOrUnencodedDataUris() {
        assertTrue(ClipboardSources.candidates(null, "data:text/plain;base64,aGk=", null).isEmpty())
        assertTrue(ClipboardSources.candidates(null, "data:image/png,iVBORw0KGgo=", null).isEmpty())
        assertNull(ClipboardSources.dataUri("data:image/png,iVBORw0KGgo="))
    }

    @Test
    fun extractsImageSourcesFromHtml() {
        val html = """
            <meta charset='utf-8'><img src="content://media/external/images/media/7" alt='x'>
            <img alt='y' src='/storage/emulated/0/Download/b.png'>
        """.trimIndent()
        assertEquals(
            listOf("content://media/external/images/media/7", "/storage/emulated/0/Download/b.png"),
            ClipboardSources.candidates(null, null, html),
        )
    }

    @Test
    fun unescapesHtmlEntitiesAndDeduplicates() {
        val html = "<img src='content://a/1?x=1&amp;y=2'><img src=\"content://a/1?x=1&y=2\">"
        assertEquals(
            listOf("content://a/1?x=1&y=2"),
            ClipboardSources.candidates("content://a/1?x=1&y=2", null, html),
        )
    }
}
