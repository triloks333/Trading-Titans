package com.kwm.tradingtitans

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileNotFoundException
import java.security.SecureRandom

/**
 * Lets Android play the clips people cut from their own songs.
 *
 * A notification sound is played by the system, not by this app, and usually while
 * the app is closed, so the system has to be able to open the file by itself, also
 * right after a restart. That needs an exported provider: per-app grants are lost on
 * restart. It is read only, serves nothing but these clips, and each clip has a
 * random 128-bit name, so another app cannot find one.
 */
class SoundClipProvider : ContentProvider() {
    override fun onCreate() = true

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException("read only")
        val file = fileFor(context!!, uri) ?: throw FileNotFoundException("no such sound")
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri) = "audio/x-wav"
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, args: Array<out String>?, sort: String?) = null
    override fun insert(uri: Uri, values: ContentValues?) = null
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<out String>?) = 0
    override fun delete(uri: Uri, selection: String?, args: Array<out String>?) = 0

    companion object {
        private val NAME = Regex("[0-9a-f]{32}\\.wav")

        // Not backed up: the choice belongs to this phone, and ten songs would eat
        // most of the 25 MB Android allows the app's backup.
        private fun folder(context: Context) = File(context.noBackupFilesDir, "notification_sounds")

        private fun uriFor(context: Context, file: File): Uri =
            Uri.parse("content://${context.packageName}.sounds/${file.name}")

        fun fileFor(context: Context, uri: Uri): File? {
            val name = uri.lastPathSegment ?: return null
            if (!NAME.matches(name)) return null
            return File(folder(context), name).takeIf { it.isFile }
        }

        fun save(context: Context, wav: ByteArray): Uri {
            val folder = folder(context).apply { mkdirs() }
            val id = ByteArray(16).also { SecureRandom().nextBytes(it) }.joinToString("") { "%02x".format(it) }
            val part = File(folder, "$id.part")
            part.writeBytes(wav)
            val file = File(folder, "$id.wav")
            if (!part.renameTo(file)) throw FileNotFoundException("could not save the sound")
            return uriFor(context, file)
        }

        /** Deletes every clip not in [keep]. */
        fun prune(context: Context, keep: Set<String>) {
            folder(context).listFiles()?.forEach { if (uriFor(context, it).toString() !in keep) it.delete() }
        }
    }
}
