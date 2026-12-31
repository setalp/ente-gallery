package io.ente.photos.platform.localmedia

import android.Manifest
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import com.bumptech.glide.Glide
import com.bumptech.glide.signature.ObjectKey
import java.io.ByteArrayOutputStream
import java.io.FileInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest

internal fun mediaIdentity(volume: String, version: String, added: Long, type: Int) =
    "generation:$volume:$version:$added:$type"

internal fun InputStream.sha256(output: OutputStream? = null): Pair<Long, String> {
    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(256 * 1024)
    var bytes = 0L
    while (true) {
        val count = read(buffer)
        if (count < 0) break
        output?.write(buffer, 0, count)
        digest.update(buffer, 0, count)
        bytes += count
    }
    return bytes to digest.digest().joinToString("") { "%02x".format(it) }
}

// A stale MediaStore row must not hide all other Favorites.
internal fun legacyAssetIdentity(forSelection: Boolean = false, open: () -> InputStream?): String? = try {
    open()?.use {
        // A short-lived selection need not read whole videos twice. Favorites
        // and providers without a regular file still use the content hash.
        if (forSelection && it is FileInputStream) {
            val stat = Os.fstat(it.fd)
            if (OsConstants.S_ISREG(stat.st_mode)) {
                val nanos = if (Build.VERSION.SDK_INT >= 27) stat.st_ctim.tv_nsec else 0
                return@use "stat:${stat.st_dev}:${stat.st_ino}:${stat.st_size}:${stat.st_ctime}:$nanos"
            }
        }
        "sha256:" + it.sha256().second
    }
} catch (_: ErrnoException) {
    null
} catch (_: IOException) {
    null
} catch (_: SecurityException) {
    null
}

internal class LocalMediaQueryService(
    private val context: Context,
) {
    fun thumbnail(
        id: String, revision: Long, cacheKey: String, video: Boolean, size: Int, quality: Int,
    ): ByteArray? {
        // Check access and the indexed revision before serving even a Glide cache hit.
        val current = mutableMapOf<String, Long>()
        assetIdentities(listOf(id), includeIdentity = false, revisions = current)
        if (current[id] != revision) return null
        val base = if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val glide = Glide.with(context)
        val target = glide.asBitmap().load(ContentUris.withAppendedId(base, id.toLong()))
            .signature(ObjectKey(cacheKey)).submit(size, size)
        try {
            val bytes = ByteArrayOutputStream()
            check(target.get().compress(Bitmap.CompressFormat.JPEG, quality, bytes))
            return bytes.toByteArray()
        } finally {
            glide.clear(target)
        }
    }

    fun assetIdentities(
        localIds: List<String>,
        includeIdentity: Boolean = true,
        forSelection: Boolean = false,
        revisions: MutableMap<String, Long>? = null,
    ): Map<String, String> {
        val result = mutableMapOf<String, String>()
        val resolver = context.contentResolver
        val modern = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
        val versions = mutableMapOf<String, String>()
        val projection = mutableListOf("_id", "media_type")
        if (modern && includeIdentity) projection.addAll(listOf("volume_name", "generation_added"))
        if (!modern && includeIdentity && revisions != null) projection.add("date_added")
        // DATE_MODIFIED has second precision and some editors preserve it.
        if (revisions != null) projection.add(if (modern) "generation_modified" else "_size")
        val ids = localIds.mapNotNull { it.toLongOrNull()?.takeIf { id -> id >= 0 } }.distinct()
        for (chunk in ids.chunked(500)) {
            val selection = "_id IN (${chunk.joinToString(",") { "?" }}) AND media_type IN (1,3)" +
                if (modern) " AND is_trashed = 0 AND is_pending = 0" else ""
            val args = chunk.map { it.toString() }.toTypedArray()
            // Default query excludes pending and trashed assets, including when
            // the caller has only Android's selected-photos permission.
            resolver.query(MediaStore.Files.getContentUri("external"), projection.toTypedArray(),
                selection, args, null)?.use { cursor ->
                while (cursor.moveToNext()) {
                    val id = cursor.getLong(0)
                    val type = cursor.getInt(1)
                    val token = if (!includeIdentity) {
                        "available"
                    } else if (modern) {
                        val volume = cursor.getString(2)
                        val version = versions.getOrPut(volume) { MediaStore.getVersion(context, volume) }
                        mediaIdentity(volume, version, cursor.getLong(3), type)
                    } else if (revisions != null) {
                        // A whole-library scan cannot afford to hash every original.
                        "added:${cursor.getLong(2)}:$type"
                    } else {
                        val base = if (type == 1) MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                            else MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                        legacyAssetIdentity(forSelection) {
                            resolver.openInputStream(ContentUris.withAppendedId(base, id))
                        } ?: continue
                    }
                    result[id.toString()] = token
                    if (revisions != null) revisions[id.toString()] = cursor.getLong(projection.lastIndex)
                }
            } ?: throw IllegalStateException("MediaStore query returned no cursor")
        }
        return result
    }

    fun assetExists(localId: String, volume: String? = null): Boolean? {
        // Android 11 cannot include unmounted volumes. Only a receipt with a
        // known, still-mounted volume can establish absence on that version.
        fun canConfirmAbsence() = context.hasFullMediaReadAccess() &&
            (volume == null || volume in MediaStore.getExternalVolumeNames(context))
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R ||
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.S && volume == null) ||
            !canConfirmAbsence()
        ) {
            return null
        }
        val parsedId = requireNotNull(localId.toLongOrNull())
        require(parsedId >= 0)
        val uri = MediaStore.Files.getContentUri("external")
        val projection = arrayOf(MediaStore.Files.FileColumns._ID)
        val selection = "${MediaStore.Files.FileColumns._ID} = ?"
        val selectionArgs = arrayOf(parsedId.toString())
        val queryArgs = Bundle().apply {
            putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
            putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, selectionArgs)
            putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
            putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                putBoolean(MediaStore.QUERY_ARG_INCLUDE_RECENTLY_UNMOUNTED_VOLUMES, true)
            }
        }
        val cursor = context.contentResolver.query(uri, projection, queryArgs, null)
            ?: throw IllegalStateException("MediaStore query returned no cursor")
        if (cursor.use { it.moveToFirst() }) return true
        return if (canConfirmAbsence()) false else null
    }
}

fun Context.hasFullMediaReadAccess(): Boolean {
    val permissions =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
            )
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    return permissions.all {
        checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
    }
}
