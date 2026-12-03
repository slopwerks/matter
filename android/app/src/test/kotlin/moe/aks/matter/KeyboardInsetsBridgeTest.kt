package moe.aks.matter

import android.app.Activity
import android.content.res.Configuration
import android.provider.Settings
import android.graphics.Insets
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import android.view.animation.LinearInterpolator
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import org.robolectric.RuntimeEnvironment
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class KeyboardInsetsBridgeTest {
    @Test fun retainedStreamKeepsReceivingAfterHostReplacement() {
        val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()
        val events = mutableListOf<Map<*, *>>()
        val messenger = Proxy.newProxyInstance(BinaryMessenger::class.java.classLoader, arrayOf(BinaryMessenger::class.java)) { _, method, args ->
            if (method.name == "send" && args!![1] != null) {
                val buffer = (args[1] as java.nio.ByteBuffer).duplicate()
                buffer.flip()
                events.add(StandardMethodCodec.INSTANCE.decodeEnvelope(buffer) as Map<*, *>)
            }
            if (method.name == "setMessageHandler") {
                val name = args!![0] as String
                val handler = args[1] as BinaryMessenger.BinaryMessageHandler?
                if (handler == null) handlers.remove(name) else handlers[name] = handler
            }
            null
        } as BinaryMessenger
        val first = Robolectric.buildActivity(Activity::class.java).setup()
        val plugin = KeyboardInsetsPlugin()
        // Unused embedding services may be null; only the real messenger is used.
        val binding = FlutterPlugin.FlutterPluginBinding::class.java.constructors.single().newInstance(
            RuntimeEnvironment.getApplication(), null, messenger, null, null, null, null,
        ) as FlutterPlugin.FlutterPluginBinding
        fun host(activity: Activity) = Proxy.newProxyInstance(
            ActivityPluginBinding::class.java.classLoader, arrayOf(ActivityPluginBinding::class.java),
        ) { _, method, _ -> if (method.name == "getActivity") activity else null } as ActivityPluginBinding
        plugin.onAttachedToEngine(binding)
        plugin.onAttachedToActivity(host(first.get()))
        val channel = "moe.aks.matter/keyboard_insets"
        val streamHandler = handlers[channel]!!
        val listen = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("listen", null))
        listen.flip()
        streamHandler.onMessage(listen) {}
        plugin.onDetachedFromActivityForConfigChanges()
        assertTrue(handlers.containsKey("moe.aks.matter/keyboard_insets"))
        assertEquals(true, events.last()["animating"])
        assertTrue("Detached events must not reuse the old settled height", !events.last().containsKey("height"))
        val second = Robolectric.buildActivity(Activity::class.java).setup()
        plugin.onReattachedToActivityForConfigChanges(host(second.get()))
        assertSame(streamHandler, handlers[channel])
        val observer = (second.get().window.decorView as ViewGroup).getChildAt((second.get().window.decorView as ViewGroup).childCount - 1)
        observer.dispatchApplyWindowInsets(WindowInsets.Builder().setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, 180)).build())
        assertEquals(false, events.last()["animating"])
        assertEquals(180, events.last()["height"])
        plugin.onDetachedFromActivity()
        assertSame(streamHandler, handlers[channel])
        plugin.onDetachedFromEngine(binding)
        assertFalse(handlers.containsKey("moe.aks.matter/keyboard_insets"))
        first.pause().stop().destroy()
        second.pause().stop().destroy()
    }

    @Test fun physicalKeyboardQueryRequiresHardwareAndDisabledSoftIme() {
        val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()
        val messenger = Proxy.newProxyInstance(BinaryMessenger::class.java.classLoader, arrayOf(BinaryMessenger::class.java)) { _, method, args ->
            if (method.name == "setMessageHandler") {
                val name = args!![0] as String
                val handler = args[1] as BinaryMessenger.BinaryMessageHandler?
                if (handler == null) handlers.remove(name) else handlers[name] = handler
            }
            null
        } as BinaryMessenger
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val bridge = KeyboardInsetsBridge(activity, messenger)
        val channel = "moe.aks.matter/keyboard_state"
        fun suppressed(): Boolean {
            val call = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall("isSoftKeyboardSuppressed", null))
            call.flip()
            var value: Boolean? = null
            handlers[channel]!!.onMessage(call) { buffer ->
                val result = buffer!!.duplicate()
                result.flip()
                value = StandardMethodCodec.INSTANCE.decodeEnvelope(result) as Boolean
            }
            return value!!
        }
        val config = Configuration(activity.resources.configuration)
        fun configure(keyboard: Int, hidden: Int) {
            config.keyboard = keyboard
            config.hardKeyboardHidden = hidden
            @Suppress("DEPRECATION")
            activity.resources.updateConfiguration(config, activity.resources.displayMetrics)
        }
        configure(Configuration.KEYBOARD_NOKEYS, Configuration.HARDKEYBOARDHIDDEN_YES)
        Settings.Secure.putInt(activity.contentResolver, "show_ime_with_hard_keyboard", 0)
        assertFalse(suppressed())
        configure(Configuration.KEYBOARD_QWERTY, Configuration.HARDKEYBOARDHIDDEN_NO)
        assertTrue(suppressed())
        Settings.Secure.putInt(activity.contentResolver, "show_ime_with_hard_keyboard", 1)
        assertFalse(suppressed())
        bridge.dispose()
        assertFalse(handlers.containsKey(channel))
        controller.pause().stop().destroy()
    }

    @Test fun onlyImeEndPublishesFinalHeightAndDisposeRemovesObserver() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        val root = activity.window.decorView as ViewGroup
        val messenger = Proxy.newProxyInstance(BinaryMessenger::class.java.classLoader, arrayOf(BinaryMessenger::class.java)) { _, _, _ -> null } as BinaryMessenger
        val count = root.childCount
        val bridge = KeyboardInsetsBridge(activity, messenger)
        val observer = root.getChildAt(count)
        val events = mutableListOf<Map<*, *>>()
        bridge.onListen(null, object : EventChannel.EventSink {
            override fun success(value: Any?) { events.add(value as Map<*, *>) }
            override fun error(code: String, message: String?, details: Any?) { fail(message) }
            override fun endOfStream() {}
        })
        events.clear() // onListen synchronizes the currently applied geometry.
        val first = WindowInsetsAnimation(WindowInsets.Type.ime(), LinearInterpolator(), 200)
        val second = WindowInsetsAnimation(WindowInsets.Type.ime(), LinearInterpolator(), 200)
        observer.dispatchWindowInsetsAnimationPrepare(first)
        observer.dispatchWindowInsetsAnimationPrepare(second)
        val insets = WindowInsets.Builder().setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, 180)).build()
        observer.dispatchApplyWindowInsets(insets)
        assertTrue(events.all { it["animating"] == true })
        observer.dispatchWindowInsetsAnimationEnd(first)
        assertTrue(events.all { it["animating"] == true })
        observer.dispatchWindowInsetsAnimationEnd(second)
        assertEquals(false, events.last()["animating"])
        assertEquals(180, events.last()["height"])
        bridge.dispose()
        assertEquals(count, root.childCount)
        controller.pause().stop().destroy()
    }
}
