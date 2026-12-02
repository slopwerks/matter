package moe.aks.matter

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.os.Looper
import java.io.File
import java.util.concurrent.Executors
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ImageThumbnailBridgeTest {
    private fun withImage(width: Int, height: Int, block: (File) -> Unit) {
        val file = File.createTempFile("thumbnail-test-", ".png")
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        bitmap.eraseColor(Color.TRANSPARENT)
        bitmap.setPixel(width - 1, height - 1, Color.RED)
        try {
            file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            block(file)
        } finally {
            bitmap.recycle()
            file.delete()
        }
    }

    @Test fun workerDecodesBoundedSizeAndPreservesAlpha() = withImage(800, 400) { file ->
        val worker = Executors.newSingleThreadExecutor()
        try {
            val bytes = worker.submit<ByteArray?> {
                assertNotSame(Looper.getMainLooper().thread, Thread.currentThread())
                ImageThumbnailBridge.resize(file, 128, 128)
            }.get()!!
            val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            assertEquals(128, bitmap.width)
            assertEquals(64, bitmap.height)
            assertEquals(0, Color.alpha(bitmap.getPixel(0, 0)))
            bitmap.recycle()
        } finally {
            worker.shutdownNow()
        }
    }

    @Test fun animationFormatsAreNotFlattened() {
        val fixtures = listOf(
            "R0lGODlhEAAQAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAAEAAQAAAIHQABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFgQEBACH5BAEKAAEALAAAAAAQABAAgQD/AAAAAAAAAAAAAAgdAAEIHEiwoMGDCBMqXMiwocOHECNKnEixosWBAQEAOw==",
            "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAACGFjVEwAAAACAAAAAPONk3AAAAAaZmNUTAAAAAAAAAAQAAAAEAAAAAAAAAAAAAEACgAAY0bPJQAAACVJREFUeJxj/M/A8J+BAsBEieZRAyCAiYFCwDRqAMNoGDBQHgYAWG0CHuZTvPwAAAAaZmNUTAAAAAEAAAAQAAAAEAAAAAAAAAAAAAEACgAA+DUl8QAAAClmZEFUAAAAAnicY2T4z/CfgQLARInmUQMggImBQsA0agDDaBgwUB4GAFduAh4/QZG3AAAAAElFTkSuQmCC",
            "UklGRsoAAABXRUJQVlA4WAoAAAACAAAADwAADwAAQU5JTQYAAAAAAAAAAABBTk1GSgAAAAAAAAAAAA8AAA8AAGQAAAJWUDggMgAAADABAJ0BKhAAEAABQCYloAADcAD+8ut///mwP/bz/wR6Af//0uD//pcH//S4P/SkAAAAQU5NRkwAAAAAAAAAAAAPAAAPAABkAAAAVlA4IDQAAAA0AQCdASoQABAAAAAmJaAAA3AA/ukiH//3nz//ufP/+58/6M///yn7//I4//8jj/5QIAAA",
        )
        for ((index, encoded) in fixtures.withIndex()) {
            val file = File.createTempFile("animated-$index-", ".image")
            try {
                file.writeBytes(java.util.Base64.getDecoder().decode(encoded))
                assertEquals("animation fixture $index", "animated", ImageThumbnailBridge.resizeResult(file, 8, 8)["reason"])
                assertNull("animation fixture $index must retain original", ImageThumbnailBridge.resize(file, 8, 8))
            } finally {
                file.delete()
            }
        }
    }

    @Test fun invalidImageReportsDecodeFailure() {
        val file = File.createTempFile("invalid-thumbnail-", ".image")
        try {
            file.writeText("not an image")
            assertEquals("decode_failed", ImageThumbnailBridge.resizeResult(file, 8, 8)["reason"])
        } finally {
            file.delete()
        }
    }

    @Test fun jpegOrientationUsesDisplayedDimensions() {
        val file = File.createTempFile("rotated-", ".jpg")
        val source = Bitmap.createBitmap(80, 40, Bitmap.Config.ARGB_8888)
        try {
            file.outputStream().use { source.compress(Bitmap.CompressFormat.JPEG, 95, it) }
            val exif = android.media.ExifInterface(file.path)
            exif.setAttribute(android.media.ExifInterface.TAG_ORIENTATION, "6")
            exif.saveAttributes()
            val bytes = ImageThumbnailBridge.resize(file, 20, null)!!
            val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            assertEquals(20, bitmap.width)
            assertEquals(40, bitmap.height)
            bitmap.recycle()
        } finally {
            source.recycle()
            file.delete()
        }
    }

    @Test fun heightLimitAndNoUpscale() = withImage(40, 80) { file ->
        assertEquals("already_small", ImageThumbnailBridge.resizeResult(file, 100, 100)["reason"])
        assertNull(ImageThumbnailBridge.resize(file, 100, 100))
        val bytes = ImageThumbnailBridge.resize(file, null, 20)!!
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        assertEquals(10, bitmap.width)
        assertEquals(20, bitmap.height)
        bitmap.recycle()
    }
}
