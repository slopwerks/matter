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
