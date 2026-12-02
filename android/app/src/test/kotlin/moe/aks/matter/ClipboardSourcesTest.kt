package moe.aks.matter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class ClipboardSourcesTest {
    @Test
    fun keepsContentUrisAndItemFileUris() {
        assertEquals(
            listOf("content://media/external/images/media/42"),
            ClipboardSources.candidates("content://media/external/images/media/42", null, null),
        )
        assertEquals(
            listOf("file:///storage/emulated/0/DCIM/a.png"),
            ClipboardSources.candidates("file:///storage/emulated/0/DCIM/a.png", null, null),
        )
        // Text-borne file URIs are guesses, never direct reads.
        assertTrue(
            ClipboardSources.candidates(null, "file:///storage/emulated/0/DCIM/a.png", null)
                .isEmpty(),
        )
        assertEquals(
            listOf("/storage/emulated/0/DCIM/a.png"),
            ClipboardSources.inferredPaths("file:///storage/emulated/0/DCIM/a.png", null),
        )
    }

    @Test
    fun readsUriAndPathFromPlainText() {
        assertEquals(
            emptyList<String>(),
            ClipboardSources.candidates(null, "  /storage/emulated/0/Download/pic.jpg  ", null),
        )
        assertEquals(
            listOf("/storage/emulated/0/Download/pic.jpg"),
            ClipboardSources.inferredPaths("  /storage/emulated/0/Download/pic.jpg  ", null),
        )
        assertEquals(
            listOf("content://a/1", "content://a/2"),
            ClipboardSources.candidates(null, "content://a/1\ncontent://a/2", null),
        )
    }

    @Test
    fun fileUrisInTextAndHtmlNeedThePathWhitelist() {
        // Item URIs stay direct: ClipData already scoped them to us.
        assertEquals(
            listOf("file:///data/data/moe.aks.matter/files/a.png"),
            ClipboardSources.candidates("file:///data/data/moe.aks.matter/files/a.png", null, null),
        )
        // The same value in text or HTML is only a guess.
        assertTrue(
            ClipboardSources.candidates(null, "file:///data/data/moe.aks.matter/files/a.png", null)
                .isEmpty(),
        )
        val html = "<img src='file:///data/data/moe.aks.matter/files/a.png'>"
        assertTrue(ClipboardSources.candidates(null, null, html).isEmpty())
        assertEquals(
            listOf("/data/data/moe.aks.matter/files/a.png"),
            ClipboardSources.inferredPaths(null, html),
        )
        assertNull(
            ClipboardSources.resolveInferredFile("/data/data/moe.aks.matter/files/a.png"),
        )
    }

    @Test
    fun guessedFileUriInsideSharedStorageResolves() {
        val file = File.createTempFile("clipboard shot ", ".png")
        try {
            val roots = listOf(file.parentFile!!.canonicalPath)
            val uri = "file://" + file.canonicalPath
            assertEquals(listOf(file.canonicalPath), ClipboardSources.inferredPaths(uri, null))
            assertEquals(
                file.canonicalPath,
                ClipboardSources.resolveInferredFile(ClipboardSources.localPathOf(uri)!!, roots),
            )
        } finally {
            file.delete()
        }
    }

    @Test
    fun directFileUriAndValidatedGuessedPathShareIdentity() {
        val file = File.createTempFile("clipboard photo ", ".png")
        try {
            val uri = file.toURI().toString().replace("file:/", "file:///")
            val direct = ClipboardSources.candidates(uri, uri, null)
            val guessed = ClipboardSources.inferredPaths(uri, null).mapNotNull {
                ClipboardSources.resolveInferredFile(it, listOf(file.parentFile!!.canonicalPath))
            }
            assertEquals(1, direct.size)
            assertEquals(1, guessed.size)
            assertEquals(1, (direct + guessed).distinctBy { ClipboardSources.sourceIdentity(it) }.size)
            assertEquals(
                "content://provider/1", ClipboardSources.sourceIdentity("content://provider/1"),
            )
        } finally {
            file.delete()
        }
    }

    @Test
    fun sharedRootsMatchWholeSegments() {
        val dir = File.createTempFile("clipboard-root", "").apply { delete(); mkdirs() }
        val sibling = File(dir.parentFile, dir.name + "-evil").apply { mkdirs() }
        val file = File(sibling, "a.png").apply { writeBytes(byteArrayOf(1)) }
        try {
            assertNull(
                ClipboardSources.resolveInferredFile(
                    file.canonicalPath,
                    listOf(dir.canonicalPath),
                ),
            )
        } finally {
            file.delete()
            sibling.delete()
            dir.delete()
        }
    }

    @Test
    fun deniedSubdirectoriesStayBlockedWithBroadRoots() {
        // An actual readable file ensures the shared-root check is not masking
        // a broken denied-root prefix check.
        val file = File("/proc/version")
        assertTrue(file.isFile && file.canRead())
        assertNull(ClipboardSources.resolveInferredFile(file.path, listOf("/proc"), setOf("")))
    }

    @Test
    fun fileUriParsingPreservesPathCharacters() {
        assertEquals("/storage/emulated/0/a b.png", ClipboardSources.localPathOf("FILE:///storage/emulated/0/a b.png"))
        assertEquals("/storage/emulated/0/a+b c.png", ClipboardSources.localPathOf("file:///storage/emulated/0/a+b c.png"))
        assertEquals("/storage/emulated/0/a+b.png", ClipboardSources.localPathOf("file:///storage/emulated/0/a%2Bb.png"))
        assertEquals("/storage/emulated/0/100% done.png", ClipboardSources.localPathOf("file:///storage/emulated/0/100%25%20done.png"))
    }

    @Test
    fun malformedOrNonlocalFileUrisReturnNullWithoutThrowing() {
        for (uri in listOf("file:///tmp/100% done.png", "file:///a%ZZ b", "FILE:///a%", "file://host/a.png", "file:///a.png?other", "file:///a.png#other")) {
            assertNull(uri, ClipboardSources.localPathOf(uri))
        }
    }

    @Test
    fun slashCommandsAndCodeStayPlainText() {
        for (text in listOf("/me", "/shrug", "call /api/messages now", "/api/messages")) {
            assertTrue(text, ClipboardSources.candidates(null, text, null).isEmpty())
            assertNull(text, ClipboardSources.resolveInferredFile(text))
        }
    }

    @Test
    fun readsExistingPathWithSpacesWithoutSplittingWords() {
        val file = File.createTempFile("clipboard photo ", ".png")
        try {
            val roots = listOf(file.parentFile!!.canonicalPath)
            assertEquals(listOf(file.path), ClipboardSources.inferredPaths(file.path, null))
            assertEquals(file.canonicalPath, ClipboardSources.resolveInferredFile(file.path, roots))
            assertNull(ClipboardSources.resolveInferredFile("send ${file.path}", roots))
        } finally {
            file.delete()
        }
    }

    @Test
    fun guessedPathsNeverExposePrivateOrSystemFiles() {
        for (path in listOf(
            "/data/data/moe.aks.matter/files/secret.png",
            "/data/user/0/moe.aks.matter/cache/a.jpg",
            "/proc/self/maps",
            "/system/build.prop",
            "/sys/kernel/notes.mp4",
        )) {
            assertNull(path, ClipboardSources.resolveInferredFile(path))
        }
    }

    @Test
    fun guessedPathsMustLookLikeMedia() {
        val file = File.createTempFile("notes", ".txt")
        try {
            val roots = listOf(file.parentFile!!.canonicalPath)
            assertNull(ClipboardSources.resolveInferredFile(file.path, roots))
        } finally {
            file.delete()
        }
    }

    @Test
    fun symlinkCannotEscapeIntoSandbox() {
        val dir = File.createTempFile("clipboard-root", "").apply { delete(); mkdirs() }
        val outside = File.createTempFile("clipboard-secret", ".png")
        val link = File(dir, "looks-shared.png")
        try {
            java.nio.file.Files.createSymbolicLink(link.toPath(), outside.toPath())
            assertNull(
                ClipboardSources.resolveInferredFile(
                    link.path,
                    listOf(dir.canonicalPath),
                ),
            )
        } finally {
            link.delete()
            outside.delete()
            dir.delete()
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
            listOf("content://media/external/images/media/7"),
            ClipboardSources.candidates(null, null, html),
        )
        assertEquals(
            listOf("/storage/emulated/0/Download/b.png"),
            ClipboardSources.inferredPaths(null, html),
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
