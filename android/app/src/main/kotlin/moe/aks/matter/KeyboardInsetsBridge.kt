package moe.aks.matter

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/** Observes IME completion on a separate view without replacing Flutter's inset callbacks. */
class KeyboardInsetsBridge(activity: Activity, messenger: BinaryMessenger) : EventChannel.StreamHandler {
    private val channel = EventChannel(messenger, "moe.aks.matter/keyboard_insets")
    private val parent = activity.window.decorView as ViewGroup
    private val observer = View(activity)
    private var sink: EventChannel.EventSink? = null
    private val running = mutableSetOf<WindowInsetsAnimation>()
    private var appliedInsets: WindowInsets? = null

    init {
        observer.setWindowInsetsAnimationCallback(object : WindowInsetsAnimation.Callback(DISPATCH_MODE_CONTINUE_ON_SUBTREE) {
            override fun onPrepare(animation: WindowInsetsAnimation) {
                if (animation.typeMask and WindowInsets.Type.ime() == 0) return
                running.add(animation)
                sink?.success(mapOf("animating" to true))
            }

            override fun onProgress(insets: WindowInsets, animations: MutableList<WindowInsetsAnimation>): WindowInsets = insets

            override fun onEnd(animation: WindowInsetsAnimation) {
                if (!running.remove(animation) || running.isNotEmpty()) return
                (appliedInsets ?: observer.rootWindowInsets)?.let(::settled)
            }
        })
        observer.setOnApplyWindowInsetsListener { _, insets ->
            appliedInsets = insets
            if (running.isEmpty()) settled(insets)
            insets
        }
        parent.addView(observer, ViewGroup.LayoutParams(0, 0))
        channel.setStreamHandler(this)
    }

    private fun settled(insets: WindowInsets) {
        sink?.success(mapOf("animating" to false, "height" to insets.getInsets(WindowInsets.Type.ime()).bottom))
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        if (running.isNotEmpty()) sink?.success(mapOf("animating" to true))
    }

    override fun onCancel(arguments: Any?) { sink = null }

    fun dispose() {
        channel.setStreamHandler(null)
        sink = null
        observer.setWindowInsetsAnimationCallback(null)
        observer.setOnApplyWindowInsetsListener(null)
        parent.removeView(observer)
        running.clear()
    }
}
