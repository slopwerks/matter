package moe.aks.matter

import android.app.Activity
import android.content.res.Configuration
import android.provider.Settings
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/** The engine owns the stream; replacing an Activity only replaces its observer. */
class KeyboardInsetsPlugin : FlutterPlugin, ActivityAware {
    private var bridge: KeyboardInsetsBridge? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        bridge = KeyboardInsetsBridge(binding.binaryMessenger)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        bridge?.dispose()
        bridge = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) { bridge?.attachHost(binding.activity) }
    override fun onDetachedFromActivity() { bridge?.detachHost() }
    override fun onDetachedFromActivityForConfigChanges() { onDetachedFromActivity() }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) { onAttachedToActivity(binding) }
}

/** Observes IME completion without replacing Flutter's inset callbacks. */
class KeyboardInsetsBridge(messenger: BinaryMessenger) : EventChannel.StreamHandler {
    private val channel = EventChannel(messenger, "moe.aks.matter/keyboard_insets")
    private val stateChannel = MethodChannel(messenger, "moe.aks.matter/keyboard_state")
    private var parent: ViewGroup? = null
    private var observer: View? = null
    private var sink: EventChannel.EventSink? = null
    private val running = mutableSetOf<WindowInsetsAnimation>()
    private var appliedInsets: WindowInsets? = null

    constructor(activity: Activity, messenger: BinaryMessenger) : this(messenger) { attachHost(activity) }

    init {
        channel.setStreamHandler(this)
        stateChannel.setMethodCallHandler { call, result ->
            if (call.method == "isSoftKeyboardSuppressed") {
                val context = observer?.context
                val config = context?.resources?.configuration
                result.success(config != null &&
                    config.keyboard != Configuration.KEYBOARD_NOKEYS &&
                    config.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO &&
                    Settings.Secure.getInt(context.contentResolver, "show_ime_with_hard_keyboard", 0) == 0)
            } else {
                result.notImplemented()
            }
        }
    }

    fun attachHost(activity: Activity) {
        detachHost()
        val view = View(activity)
        observer = view
        parent = activity.window.decorView as ViewGroup
        view.setWindowInsetsAnimationCallback(object : WindowInsetsAnimation.Callback(DISPATCH_MODE_CONTINUE_ON_SUBTREE) {
            override fun onPrepare(animation: WindowInsetsAnimation) {
                if (observer !== view || animation.typeMask and WindowInsets.Type.ime() == 0) return
                running.add(animation)
                sink?.success(mapOf("animating" to true))
            }

            override fun onProgress(insets: WindowInsets, animations: MutableList<WindowInsetsAnimation>): WindowInsets = insets

            override fun onEnd(animation: WindowInsetsAnimation) {
                if (observer !== view || !running.remove(animation) || running.isNotEmpty()) return
                (appliedInsets ?: view.rootWindowInsets)?.let(::settled)
            }
        })
        view.setOnApplyWindowInsetsListener { _, insets ->
            if (observer === view) {
                appliedInsets = insets
                if (running.isEmpty()) settled(insets)
            }
            insets
        }
        parent!!.addView(view, ViewGroup.LayoutParams(0, 0))
        view.requestApplyInsets()
    }

    fun detachHost() {
        observer?.setWindowInsetsAnimationCallback(null)
        observer?.setOnApplyWindowInsetsListener(null)
        observer?.let { parent?.removeView(it) }
        observer = null
        parent = null
        appliedInsets = null
        running.clear()
        // Invalidate the previous host's final height without closing the stream.
        sink?.success(mapOf("animating" to true))
    }

    private fun settled(insets: WindowInsets) {
        sink?.success(mapOf("animating" to false, "height" to insets.getInsets(WindowInsets.Type.ime()).bottom))
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        val insets = appliedInsets ?: observer?.rootWindowInsets
        if (observer == null || running.isNotEmpty() || insets == null) {
            sink?.success(mapOf("animating" to true))
        } else {
            settled(insets)
        }
    }

    override fun onCancel(arguments: Any?) { sink = null }

    fun dispose() {
        channel.setStreamHandler(null)
        stateChannel.setMethodCallHandler(null)
        sink = null
        detachHost()
    }
}
