package com.kwm.tradingtitans

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var sounds: NotificationSounds? = null

    // Android 14+ tells the app a screenshot was taken (no image access);
    // forwarded to Dart, which counts it and offers to share the screen.
    private val screenCapture: Any? =
        if (Build.VERSION.SDK_INT >= 34) Activity.ScreenCaptureCallback { channel?.invokeMethod("screenshot", null) } else null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tt/screen_capture").also {
            it.setMethodCallHandler { call, result ->
                if (call.method == "capture") captureScreen(result) else result.notImplemented()
            }
        }
        sounds = NotificationSounds(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    /**
     * A PNG of what the app is showing, for screens with a web page in them, which
     * Flutter cannot draw itself. It only ever sees this app's own window.
     */
    private fun captureScreen(result: MethodChannel.Result) {
        val view = window.decorView
        if (Build.VERSION.SDK_INT < 26 || view.width == 0 || view.height == 0) {
            result.success(null)
            return
        }
        val main = Handler(Looper.getMainLooper())
        // Flutter normally draws on a surface of its own, which a copy of the window leaves out.
        val surface = surfaceIn(view)
        val bitmap = Bitmap.createBitmap(surface?.width ?: view.width, surface?.height ?: view.height, Bitmap.Config.ARGB_8888)
        val finished = PixelCopy.OnPixelCopyFinishedListener { outcome ->
            if (outcome != PixelCopy.SUCCESS) {
                result.success(null)
            } else {
                thread {
                    val png = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
                    main.post { result.success(png) }
                }
            }
        }
        try {
            if (surface != null) PixelCopy.request(surface, bitmap, finished, main)
            else PixelCopy.request(window, bitmap, finished, main)
        } catch (e: IllegalArgumentException) {
            result.success(null) // The surface is gone, such as while the app is closing.
        }
    }

    private fun surfaceIn(view: View): SurfaceView? = when {
        view.visibility != View.VISIBLE -> null
        view is SurfaceView -> view.takeIf { it.width > 0 && it.height > 0 && it.holder.surface.isValid }
        view is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { surfaceIn(view.getChildAt(it)) }
        else -> null
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        sounds?.dispose()
        sounds = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (sounds?.onActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onStart() {
        super.onStart()
        if (Build.VERSION.SDK_INT >= 34) {
            registerScreenCaptureCallback(mainExecutor, screenCapture as Activity.ScreenCaptureCallback)
        }
    }

    override fun onStop() {
        sounds?.stop()
        if (Build.VERSION.SDK_INT >= 34) {
            unregisterScreenCaptureCallback(screenCapture as Activity.ScreenCaptureCallback)
        }
        super.onStop()
    }
}
