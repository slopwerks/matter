package moe.aks.matter

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.FlutterException
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.lang.reflect.Proxy
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
class ClipboardBridgeTest {
    private fun read(clip: ClipData): Any? {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val activity = controller.get()
            val clipboard = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clipboard.setPrimaryClip(clip)
            lateinit var handler: BinaryMessenger.BinaryMessageHandler
            val messenger = Proxy.newProxyInstance(
                BinaryMessenger::class.java.classLoader,
                arrayOf(BinaryMessenger::class.java),
            ) { _, method, args ->
                if (method.name == "setMessageHandler") handler = args!![1] as BinaryMessenger.BinaryMessageHandler
                null
            } as BinaryMessenger
            ClipboardBridge(activity, messenger)
            val reply = AtomicReference<java.nio.ByteBuffer>()
            handler.onMessage(StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("readFiles", null)).apply { flip() }) {
                reply.set(it)
            }
            val deadline = System.nanoTime() + java.util.concurrent.TimeUnit.SECONDS.toNanos(5)
            while (reply.get() == null && System.nanoTime() < deadline) {
                shadowOf(Looper.getMainLooper()).idle()
                Thread.sleep(1)
            }
            val envelope = reply.get() ?: error("readFiles never replied")
            envelope.flip()
            return StandardMethodCodec.INSTANCE.decodeEnvelope(envelope)
        } finally {
            controller.pause().stop().destroy()
        }
    }

    @Test
    fun slashTextFallsBackToPlainText() {
        for (text in listOf("/me", "/shrug", "call /api/messages now")) {
            assertEquals(emptyList<Any>(), read(ClipData.newPlainText("text", text)))
        }
    }

    @Test
    fun unreadableGuessedUrisFallBackToPlainText() {
        assertEquals(emptyList<Any>(), read(ClipData.newPlainText("text", "content://missing/image/1")))
        assertEquals(emptyList<Any>(), read(ClipData.newHtmlText("image", "caption", "<img src='content://missing/image/1'>")))
    }

    @Test
    fun privateAndSystemPathsStayPlainText() {
        for (path in listOf(
            "/data/data/moe.aks.matter/files/secret.png",
            "/system/build.prop",
            "/proc/self/maps",
        )) {
            assertEquals(path, emptyList<Any>(), read(ClipData.newPlainText("path", path)))
        }
    }

    @Test
    fun webUriDoesNotBlockThePlainTextFallback() {
        val clip = ClipData(
            "link",
            arrayOf("text/uri-list"),
            ClipData.Item(Uri.parse("https://example.org/a.png")),
        )
        clip.addItem(ClipData.Item("file:///data/data/moe.aks.matter/x.png"))
        assertEquals(emptyList<Any>(), read(clip))
    }

    @Test
    fun malformedGuessedFileUrisPreservePlainTextFallback() {
        for (text in listOf("file:///tmp/100% done.png", "file:///a%ZZ b", "FILE:///a%")) {
            assertEquals(text, emptyList<Any>(), read(ClipData.newPlainText("text", text)))
            assertEquals(text, emptyList<Any>(), read(ClipData.newHtmlText("html", "caption", "<img src='$text'>")))
        }
    }

    @Test
    fun validImageStillReadsAlongsideAMalformedGuessedPath() {
        val clip = ClipData.newPlainText("path", "file:///a%ZZ b")
        clip.addItem(ClipData.Item("data:image/png;base64,iVBORw0KGgo="))
        val files = read(clip) as List<*>
        assertEquals(1, files.size)
        assertEquals("image/png", (files.single() as Map<*, *>)["mime"])
    }

    @Test
    fun canonicalFileAliasesReadOnlyOnce() {
        val file = java.io.File.createTempFile("clipboard photo ", ".png")
        try {
            file.writeBytes(byteArrayOf(1, 2, 3))
            val original = Uri.fromFile(file)
            val alias = Uri.parse("file://" + file.parent + "/./" + file.name)
            val clip = ClipData("image", arrayOf("image/png"), ClipData.Item(original))
            clip.addItem(ClipData.Item(alias))
            val files = read(clip) as List<*>
            assertEquals(1, files.size)
            assertArrayEquals(byteArrayOf(1, 2, 3), (files.single() as Map<*, *>)["bytes"] as ByteArray)
        } finally {
            file.delete()
        }
    }

    @Test
    fun partialExplicitFailuresKeepReadableFileAndReportWarning() {
        val file = java.io.File.createTempFile("clipboard-ok", ".png")
        try {
            file.writeBytes(byteArrayOf(1, 2, 3))
            val clip = ClipData("images", arrayOf("image/png"), ClipData.Item(Uri.fromFile(file)))
            clip.addItem(ClipData.Item(Uri.parse("content://missing/denied")))
            val response = read(clip) as Map<*, *>
            assertEquals(1, (response["files"] as List<*>).size)
            assertEquals(1, (response["warnings"] as List<*>).size)
        } finally {
            file.delete()
        }
    }

    @Test
    fun combinedLimitWarningDoesNotSilentlyTruncateTheBatch() {
        val file = java.io.File.createTempFile("clipboard-small", ".png")
        val large = java.io.File.createTempFile("clipboard-large", ".png")
        try {
            file.writeBytes(byteArrayOf(1, 2, 3))
            java.io.RandomAccessFile(large, "rw").use { it.setLength(64L * 1024 * 1024) }
            val clip = ClipData("images", arrayOf("image/png"), ClipData.Item(Uri.fromFile(file)))
            clip.addItem(ClipData.Item(Uri.fromFile(large)))
            val response = read(clip) as Map<*, *>
            assertEquals(1, (response["files"] as List<*>).size)
            assertTrue((response["warnings"] as List<*>).single().toString().contains("64MB"))
        } finally {
            file.delete()
            large.delete()
        }
    }

    @Test
    fun explicitUnreadableAttachmentStillReportsFailure() {
        val clip = ClipData("file", arrayOf("image/png"), ClipData.Item(Uri.parse("content://missing/image/1")))
        val error = assertThrows(FlutterException::class.java) { read(clip) }
        assertEquals("clipboard_read_failed", error.code)
    }

    @Test
    fun readableInferredImageSurvivesOtherFailures() {
        val clip = ClipData.newPlainText("uri", "content://missing/image/1")
        clip.addItem(ClipData.Item("data:image/png;base64,iVBORw0KGgo="))
        val files = read(clip) as List<*>
        assertEquals(1, files.size)
        assertEquals("image/png", (files.single() as Map<*, *>)["mime"])
    }
}
