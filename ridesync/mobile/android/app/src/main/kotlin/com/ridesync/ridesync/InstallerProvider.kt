// Lets other apps read RideSync's own install file, only after the user shares it.
// AppInstaller finds the file. InstallerProvider hands it out. The Dart side is
// lib/features/app_share/app_installer.dart.

package com.ridesync.ridesync

import android.content.ClipData
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException

private const val APK_TYPE = "application/vnd.android.package-archive"

internal class AppInstaller private constructor(
    val file: File,
    val version: String,
    authority: String,
) {
    val name = "RideSync-$version.apk"
    val uri: Uri = Uri.Builder().scheme("content").authority(authority).appendPath(name).build()

    fun chooser(): Intent {
        val send = Intent(Intent.ACTION_SEND).apply {
            type = APK_TYPE
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_TITLE, name)
            clipData = ClipData(name, arrayOf(APK_TYPE), ClipData.Item(uri))
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return Intent.createChooser(send, "Share RideSync")
    }

    companion object {
        @Suppress("DEPRECATION")
        fun find(context: Context): AppInstaller? {
            val info = context.applicationInfo
            // A split app's base.apk cannot install the whole app on another phone.
            if (!info.splitSourceDirs.isNullOrEmpty()) return null
            val apk = File(info.sourceDir ?: return null)
            if (!apk.isFile || !apk.canRead() || apk.length() == 0L) return null
            val version = try {
                context.packageManager.getPackageInfo(context.packageName, 0).versionName
            } catch (_: PackageManager.NameNotFoundException) {
                null
            } ?: return null
            return AppInstaller(apk, version, "${context.packageName}.installer")
        }
    }
}

// Only an exact URI granted by the Android chooser can read the installed app.
// Never interpret the incoming path as a filesystem location.
class InstallerProvider : ContentProvider() {
    override fun onCreate() = true

    private fun resolve(uri: Uri): AppInstaller? =
        context?.let { AppInstaller.find(it) }?.takeIf { it.uri == uri }

    override fun getType(uri: Uri): String? = if (resolve(uri) != null) APK_TYPE else null

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException("Read only")
        val apk = resolve(uri) ?: throw FileNotFoundException("No matching installer")
        return ParcelFileDescriptor.open(apk.file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        val apk = resolve(uri) ?: return null
        val metadata = mapOf(OpenableColumns.DISPLAY_NAME to apk.name, OpenableColumns.SIZE to apk.file.length())
        val columns = projection?.filter { it in metadata } ?: metadata.keys.toList()
        return MatrixCursor(columns.toTypedArray(), 1).apply {
            addRow(columns.map { metadata[it] })
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri = throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException()
}
