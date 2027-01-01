package com.kwm.tradingtitans

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** The phone side of Settings > Notification sounds: choose, hear, cut and keep. */
class NotificationSounds(private val activity: Activity, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "tt/notification_sounds").also { it.setMethodCallHandler(this) }
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var picking: MethodChannel.Result? = null
    private var player: MediaPlayer? = null
    private val stopLater = Runnable { stop() }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // Before Android 8 a push has no channel, so there is nothing to set.
            "supported" -> result.success(Build.VERSION.SDK_INT >= 26)
            "pick" -> pick(call.argument<Boolean>("tones") == true, result)
            "play" -> play(call, result)
            "stop" -> { stop(); result.success(null) }
            "saveClip" -> inBackground(result) {
                val wav = SoundClip.cut(activity, Uri.parse(call.argument("uri")!!),
                    call.argument<Number>("startMs")!!.toLong(), call.argument<Number>("lengthMs")!!.toLong())
                SoundClipProvider.save(activity, wav).toString()
            }
            "clipExists" -> result.success(SoundClipProvider.fileFor(activity, Uri.parse(call.argument("uri")!!)) != null)
            "prune" -> inBackground(result) { SoundClipProvider.prune(activity, call.argument<List<String>>("keep")!!.toSet()) ; null }
            "openSettings" -> openSettings(result)
            else -> result.notImplemented()
        }
    }

    private fun inBackground(result: MethodChannel.Result, work: () -> Any?) {
        worker.execute {
            val outcome = runCatching(work)
            main.post {
                outcome.fold({ result.success(it) }, { result.error("failed", it.message, null) })
            }
        }
    }

    // Both pickers hand back one item the person chose, so no storage permission.
    private fun pick(tones: Boolean, result: MethodChannel.Result) {
        picking?.success(null)
        picking = result
        val intent = if (tones) {
            Intent(RingtoneManager.ACTION_RINGTONE_PICKER)
                .putExtra(RingtoneManager.EXTRA_RINGTONE_TYPE, RingtoneManager.TYPE_ALL)
                .putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, false)
                .putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
        } else {
            Intent(Intent.ACTION_GET_CONTENT).addCategory(Intent.CATEGORY_OPENABLE).setType("audio/*")
        }
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, PICK)
        } catch (e: ActivityNotFoundException) {
            picking = null
            result.error("no_picker", e.message, null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK) return false
        val result = picking ?: return true
        picking = null
        @Suppress("DEPRECATION")
        val uri = data?.data ?: data?.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return true
        }
        inBackground(result) {
            val info = MediaMetadataRetriever()
            try {
                info.setDataSource(activity, uri)
                mapOf(
                    "uri" to uri.toString(),
                    "title" to (info.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)?.takeIf { it.isNotBlank() } ?: nameOf(uri)),
                    "durationMs" to (info.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L),
                )
            } finally {
                info.release()
            }
        }
        return true
    }

    private fun nameOf(uri: Uri): String? = runCatching {
        activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0)?.substringBeforeLast('.') else null
        }
    }.getOrNull()

    /** Plays through the media volume, so it is heard with the phone on silent. */
    private fun play(call: MethodCall, result: MethodChannel.Result) {
        stop()
        val uri = when {
            call.argument<String>("raw") != null -> Uri.parse("android.resource://${activity.packageName}/raw/${call.argument<String>("raw")}")
            call.argument<String>("uri") != null -> Uri.parse(call.argument("uri")!!)
            else -> RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        }
        val startMs = call.argument<Number>("startMs")?.toInt() ?: 0
        val lengthMs = call.argument<Number>("lengthMs")?.toLong() ?: SoundClip.MAX_MS
        val p = MediaPlayer()
        player = p
        fun begin() {
            if (player !== p) return
            p.start()
            main.postDelayed(stopLater, lengthMs)
        }
        try {
            p.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
            p.setDataSource(activity, uri)
            p.setOnCompletionListener { if (player === p) stop() }
            p.setOnErrorListener { _, _, _ -> if (player === p) stop(); true }
            p.setOnSeekCompleteListener { begin() }
            p.setOnPreparedListener {
                if (player !== p) return@setOnPreparedListener
                if (startMs == 0) begin()
                else if (Build.VERSION.SDK_INT >= 26) p.seekTo(startMs.toLong(), MediaPlayer.SEEK_CLOSEST)
                else p.seekTo(startMs)
            }
            p.prepareAsync()
            result.success(null)
        } catch (e: Exception) {
            stop()
            result.error("failed", e.message, null)
        }
    }

    fun stop() {
        main.removeCallbacks(stopLater)
        val p = player ?: return
        player = null
        p.release()
        channel.invokeMethod("stopped", null)
    }

    private fun openSettings(result: MethodChannel.Result) {
        val intent = if (Build.VERSION.SDK_INT >= 26) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", activity.packageName, null))
        }
        runCatching { activity.startActivity(intent) }
        result.success(null)
    }

    fun dispose() {
        stop()
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }

    private companion object {
        const val PICK = 4711
    }
}
