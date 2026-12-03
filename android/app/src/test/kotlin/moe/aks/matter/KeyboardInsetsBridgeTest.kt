package moe.aks.matter

import android.app.Activity
import android.graphics.Insets
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import android.view.animation.LinearInterpolator
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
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
