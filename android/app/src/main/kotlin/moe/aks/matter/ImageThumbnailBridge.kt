package moe.aks.matter

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.min
import kotlin.math.roundToInt

/** Engine-scoped: replacing an Activity must not unregister the shared channel. */
class ImageThumbnailPlugin : FlutterPlugin {
    private var bridge: ImageThumbnailBridge? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        bridge = ImageThumbnailBridge(binding.binaryMessenger)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        bridge?.dispose()
        bridge = null
    }
}

/** A serial platform task queue keeps image work off both UI and Flutter raster threads. */
class ImageThumbnailBridge(messenger: BinaryMessenger) {
    private val channel = MethodChannel(
        messenger, "moe.aks.matter/image_thumbnail",
        io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    )

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "resize") {
                result.notImplemented()
            } else {
                try {
                    val path = requireNotNull(call.argument<String>("path"))
                    result.success(resizeResult(File(path), call.argument<Int>("width"), call.argument<Int>("height")))
                } catch (_: Exception) {
                    // Keep using the original file on unsupported/corrupt images.
                    result.success(mapOf("reason" to "decode_failed"))
                }
            }
        }
    }

    fun dispose() = channel.setMethodCallHandler(null)

    companion object {
        private class Unchanged(val reason: String) : RuntimeException()

        private fun isAnimatedPng(file: File): Boolean = java.io.RandomAccessFile(file, "r").use { input ->
            if (input.length() < 8 || input.readLong() != 0x89504e470d0a1a0aUL.toLong()) return@use false
            while (input.filePointer + 12 <= input.length()) {
                val length = input.readInt().toLong() and 0xffffffffL
                val type = input.readInt()
                if (type == 0x6163544c) return@use true // acTL precedes IDAT
                if (type == 0x49444154 || type == 0x49454e44) return@use false
                val next = input.filePointer + length + 4
                if (next > input.length()) return@use false
                input.seek(next)
            }
            false
        }

        fun resize(file: File, width: Int?, height: Int?): ByteArray? =
            resizeResult(file, width, height)["bytes"] as? ByteArray

        fun resizeResult(file: File, width: Int?, height: Int?): Map<String, Any> = try {
            resizeChecked(file, width?.takeIf { it > 0 }, height?.takeIf { it > 0 })
        } catch (_: Exception) {
            mapOf("reason" to "decode_failed")
        }

        private fun resizeChecked(file: File, width: Int?, height: Int?): Map<String, Any> {
            // Android exposes APNG as a still PNG, so inspect its animation
            // control chunk before decoding rather than trusting isAnimated.
            if (isAnimatedPng(file)) return mapOf("reason" to "animated")
            val bitmap = try {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { decoder, info, _ ->
                    if (info.isAnimated) throw Unchanged("animated")
                    val scale = min(1.0, min(
                        width?.let { it.toDouble() / info.size.width } ?: 1.0,
                        height?.let { it.toDouble() / info.size.height } ?: 1.0,
                    ))
                    if (scale >= 1.0) throw Unchanged("already_small")
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    decoder.setTargetSize(
                        (info.size.width * scale).roundToInt().coerceAtLeast(1),
                        (info.size.height * scale).roundToInt().coerceAtLeast(1),
                    )
                }
            } catch (unchanged: Unchanged) {
                return mapOf("reason" to unchanged.reason)
            }
            return try {
                ByteArrayOutputStream().use { output ->
                    check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, output))
                    mapOf("reason" to "generated", "bytes" to output.toByteArray())
                }
            } finally {
                bitmap.recycle()
            }
        }
    }
}
