package io.ente.photos.platform.localmedia

import android.Manifest
import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.storage.StorageManager
import android.provider.MediaStore
import androidx.annotation.RequiresApi
import java.io.File
import java.io.InputStream
import java.security.MessageDigest
import java.util.UUID

internal data class FolderTransferRequest(
    val ids: List<String>,
    val volume: String,
    val path: String,
    val copy: Boolean,
)

internal data class FolderTransferPlan(
    val request: FolderTransferRequest,
    val sources: Map<String, MoveSource>,
    val writeUris: List<Uri>,
    val needsOriginalPermission: Boolean,
)

internal data class FolderMutationPlan(
    val token: String,
    val action: FolderMutationAction,
    val volume: String,
    val path: String,
    val target: String?,
    val merge: Boolean,
    val sources: Map<String, MoveSource>,
    val directories: List<String>,
    val writeUris: List<Uri>,
    val needsOriginalPermission: Boolean,
)

internal enum class FolderMutationAction(val channelValue: String) {
    RENAME("rename"),
    TRASH("trash"),
}

/** Android owns media permissions; this service never falls back to broad storage access. */
@RequiresApi(Build.VERSION_CODES.R)
internal class FolderMediaService(
    private val context: Context,
    private val queryService: LocalMediaQueryService,
) {
    private val resolver get() = context.contentResolver
    private val files get() = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
    private val visible = "media_type IN (1,3) AND is_pending = 0 AND is_trashed = 0"
    private val columns = arrayOf(
        "_id", "volume_name", "relative_path", "_display_name", "mime_type",
        "media_type", "_size", "date_modified", "owner_package_name", "generation_added",
        "generation_modified", "_data", "is_trashed", "is_pending", "date_added",
    )
    private val journal = MoveReceiptStore(context)
    private val renameJournal = context.getSharedPreferences("gallery_folder_renames", Context.MODE_PRIVATE)
    private var preview: FolderMutationPlan? = null
    private val volumes get() = context.getSystemService(StorageManager::class.java).storageVolumes
    private data class Asset(
        val id: String,
        val volume: String,
        val path: String,
        val name: String,
        val mime: String,
        val type: Int,
        val size: Long,
        val modified: Long,
        val owner: String?,
        val added: Long,
        val generation: Long,
        val dataPath: String,
        val trashed: Boolean,
        val pending: Boolean,
        val dateAdded: Long,
    ) {
        val uri: Uri get() = ContentUris.withAppendedId(
            if (type == 1) MediaStore.Images.Media.getContentUri(volume)
            else MediaStore.Video.Media.getContentUri(volume),
            id.toLong(),
        )
    }

    private fun query(
        selection: String,
        args: Array<String>,
        includeHidden: Boolean = false,
    ): List<Asset> {
        val result = mutableListOf<Asset>()
        val options = Bundle().apply {
            putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
            putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, args)
            if (includeHidden) {
                putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
                putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
            }
        }
        resolver.query(files, columns, options, null)?.use { c ->
            val positions = columns.associateWith(c::getColumnIndexOrThrow)
            fun text(column: String): String? = c.getString(positions.getValue(column))
            fun number(column: String): Long = c.getLong(positions.getValue(column))
            while (c.moveToNext()) {
                result.add(Asset(
                    id = number("_id").toString(),
                    volume = requireNotNull(text("volume_name")),
                    path = text("relative_path") ?: "",
                    name = requireNotNull(text("_display_name")),
                    mime = requireNotNull(text("mime_type")),
                    type = number("media_type").toInt(),
                    size = number("_size"),
                    modified = number("date_modified"),
                    owner = text("owner_package_name"),
                    added = number("generation_added"),
                    generation = number("generation_modified"),
                    dataPath = requireNotNull(text("_data")),
                    trashed = number("is_trashed") != 0L,
                    pending = number("is_pending") != 0L,
                    dateAdded = number("date_added"),
                ))
            }
        } ?: error("Could not read device folders")
        return result
    }

    private fun asset(id: String, hidden: Boolean = false): Asset? {
        require(id.toLongOrNull()?.let { it >= 0 } == true) { "Invalid media ID" }
        return query((if (hidden) "media_type IN (1,3)" else visible) + " AND _id = ?", arrayOf(id), hidden).firstOrNull()
    }

    private fun <T> queryIds(ids: List<String>, read: (String, Array<String>) -> List<T>): Sequence<List<T>> =
        FolderTransferPolicy.queryBatches(ids).map { chunk ->
            val placeholders = chunk.joinToString(",") { "?" }
            read("$visible AND _id IN ($placeholders)", chunk.toTypedArray())
        }
    private fun requiredAssets(ids: List<String>): Sequence<List<Asset>> {
        require(ids.isNotEmpty()) { "Select at least one item" }
        return queryIds(ids) { selection, args ->
            query(selection, args).also {
                check(it.size == args.size) { "Photo is unavailable; check photo access" }
            }
        }
    }

    private fun stamp(a: Asset): MoveSource = stamp(a, MediaStore.getVersion(context, a.volume))
    private fun stamp(a: Asset, volumeVersion: String) = MoveSource(a.id,
        mediaIdentity(a.volume, volumeVersion, a.added, a.type),
        "${a.generation}:${a.size}:${a.modified}:${a.path}:${a.name}:${a.trashed}:${a.pending}", a.volume)
    private fun stamps(assets: List<Asset>): Map<String, MoveSource> {
        val versions = mutableMapOf<String, String>()
        return assets.associate { a ->
            a.id to stamp(a, versions.getOrPut(a.volume) { MediaStore.getVersion(context, a.volume) })
        }
    }
    private fun openMedia(uri: Uri): InputStream {
        // Copy and Move both preserve original bytes, including location metadata.
        // Permission denial must not silently fall back to a redacted stream.
        val mediaUri = MediaStore.setRequireOriginal(uri)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // setRequireOriginal prevents EXIF redaction; this separate option
            // also prevents video transcoding during a byte-preserving transfer.
            val descriptor = resolver.openTypedAssetFileDescriptor(mediaUri, "*/*", Bundle().apply {
                putBoolean(MediaStore.EXTRA_ACCEPT_ORIGINAL_MEDIA_FORMAT, true)
            }) ?: error("Original file unavailable")
            try {
                // AssetFileDescriptor's stream owns and closes its descriptor.
                return descriptor.createInputStream()
            } catch (e: Exception) {
                descriptor.close()
                throw e
            }
        }
        return resolver.openInputStream(mediaUri) ?: error("Original file unavailable")
    }
    private fun hash(uri: Uri): String = openMedia(uri).use { it.sha256().second }
    private fun root(volume: String): File {
        require(volume in MediaStore.getExternalVolumeNames(context)) { "Storage is disconnected or read-only" }
        return volumes.firstOrNull { it.mediaStoreVolumeName == volume }?.directory?.canonicalFile
            ?: error("Storage is disconnected")
    }
    private fun directory(volume: String, path: String): File {
        val root = root(volume)
        val candidate = File(root, FolderPaths.normalized(path)).absoluteFile
        require(candidate.canonicalFile == candidate && candidate.toPath().startsWith(root.toPath())) { "Unsafe folder path" }
        return candidate
    }
    private fun folder(volume: String, path: String, count: Int = 0, modified: Long = 0): Map<String, Any> =
        mapOf("volume" to volume, "path" to path, "count" to count, "modifiedAt" to modified)
    fun storageVolumes(): List<Map<String, String>> = volumes.mapNotNull { v ->
        val name = v.mediaStoreVolumeName
        if (name == null || name !in MediaStore.getExternalVolumeNames(context)) null
        else mapOf("id" to name, "name" to v.getDescription(context))
    }
    private var summaries = emptyList<Map<String, Any>>()

    private fun mediaFolders(knownRevision: String?): List<Map<String, Any>> {
        // Generation only tracks MediaStore changes, not changes to partial photo access.
        val revision = if (context.hasFullMediaReadAccess()) {
            MediaStore.getExternalVolumeNames(context).sorted().joinToString { volume ->
                "$volume:${MediaStore.getVersion(context, volume)}:${MediaStore.getGeneration(context, volume)}"
            }
        } else ""
        if (revision.isNotEmpty() && revision == knownRevision && summaries.firstOrNull()?.get("revision") == revision) {
            return summaries
        }
        val grouped = mutableMapOf<Pair<String, String>, MutableList<Map<String, Any>>>()
        val projection = dateColumns + arrayOf("volume_name", "relative_path")
        resolver.query(files, projection, visible, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val key = cursor.getString(5) to (cursor.getString(6) ?: "")
                grouped.getOrPut(key) { mutableListOf() }.add(cursor.assetDate())
            }
        } ?: error("Could not read device folders")
        val folders = grouped.map { (key, items) ->
            val modified = items.maxOf { it.getValue("modifiedSeconds") as Long }
            folder(key.first, key.second, items.size, modified * 1000000L) +
                mapOf("assetDates" to items, "revision" to revision)
        }
        summaries = if (revision.isEmpty()) emptyList() else folders.map { it - "assetDates" }
        return folders
    }
    fun folders(knownRevision: String?): List<Map<String, Any>> {
        val result = mediaFolders(knownRevision).toMutableList()
        val pending = renameJournal.all.keys
        for (storage in storageVolumes()) {
            val volume = storage.getValue("id")
            val parent = directory(volume, "Pictures/EnteGallery/")
            fun addDirectory(path: String, dir: File) {
                if (result.none { it["volume"] == volume && it["path"] == path })
                    result.add(folder(volume, path, modified = dir.lastModified() * 1000))
            }
            parent.listFiles()?.filter { it.isDirectory && !it.name.startsWith('.') && it.listFiles()?.isEmpty() == true }
                ?.forEach { dir -> addDirectory("Pictures/EnteGallery/${dir.name}/", dir) }
            // Moving the last direct photo can leave only nested media under the source.
            FolderTree.pendingRenames(pending, volume) { directory(volume, it) }
                .forEach { (path, dir) -> addDirectory(path, dir) }
        }
        return result
    }
    private val dateColumns = arrayOf("_id", "_display_name", "datetaken", "date_added", "date_modified")
    private fun Cursor.assetDate(): Map<String, Any> = mapOf(
        "id" to getLong(0).toString(),
        "title" to getString(1),
        // Match photo_manager's inputs; Dart reuses Ente's date resolver.
        "createdSeconds" to (getLong(2) / 1000).let { if (it == 0L) getLong(3) else it },
        "modifiedSeconds" to getLong(4),
    )
    private fun dates(selection: String, args: Array<String>): List<Map<String, Any>> = buildList {
        resolver.query(files, dateColumns, selection, args, null)?.use { cursor ->
            while (cursor.moveToNext()) add(cursor.assetDate())
        } ?: error("Could not read media dates")
    }
    fun folderAssetDates(volume: String, path: String): List<Map<String, Any>> =
        dates("$visible AND volume_name = ? AND relative_path = ?", arrayOf(volume, path))
    fun assetDates(ids: List<String>): List<Map<String, Any>> = queryIds(ids, ::dates).flatten().toList()
    fun folderForAsset(id: String): Map<String, Any>? = asset(id)?.let { folder(it.volume, it.path) }
    fun createFolder(name: String, volume: String): Map<String, Any> {
        check(writableVolume(volume)) { "Storage is disconnected or read-only" }
        val valid = FolderPaths.name(name)
        val parent = directory(volume, "Pictures/EnteGallery/")
        require(parent.listFiles()?.none { it.name.equals(valid, ignoreCase = true) } != false) { "A folder with this name already exists" }
        check(File(parent, valid).mkdirs()) { "Could not create the folder on this storage" }
        return folder(volume, "Pictures/EnteGallery/$valid/", modified = System.currentTimeMillis() * 1000)
    }
    fun prepareTransfer(request: FolderTransferRequest, expected: Map<*, *>): FolderTransferPlan {
        root(request.volume)
        require(FolderPaths.normalized(request.path) == request.path) { "Invalid destination folder" }
        check(writableVolume(request.volume)) { "Storage is disconnected or read-only" }
        val sources = mutableMapOf<String, MoveSource>()
        val writeUris = mutableListOf<Uri>()
        var needsOriginal = false
        // The 2,000-item limit applies to each write grant, not the selection.
        for (batch in requiredAssets(request.ids)) {
            FolderTransferPolicy.destinationProblem(batch.map { it.type }, request.path)?.let { error(it) }
            sources.putAll(stamps(batch))
            for (asset in batch) {
                FolderTransferPolicy.checkSelection(sources.getValue(asset.id).identity, asset.generation, expected[asset.id])
                if (!request.copy && asset.volume == request.volume && asset.path == request.path) continue
                if (!request.copy && needsWrite(asset)) writeUris.add(asset.uri)
                needsOriginal = needsOriginal || needsOriginalPermission(asset,
                    request.copy || requiresCopyForMove(asset, request.volume, request.path))
            }
        }
        return FolderTransferPlan(request, sources, writeUris, needsOriginal)
    }
    private fun writableVolume(volume: String) = volumes.any {
        it.mediaStoreVolumeName == volume && it.state == Environment.MEDIA_MOUNTED
    }
    fun destinations(ids: List<String>, knownRevision: String?): List<Map<String, Any>> {
        val types = requiredAssets(ids).flatten().map { it.type }.toSet()
        return folders(knownRevision).map { f ->
            f.toMutableMap().apply {
                val reason = if (!writableVolume(f.getValue("volume") as String)) "Storage is disconnected or read-only"
                    else FolderTransferPolicy.destinationProblem(types, f.getValue("path") as String)
                if (reason != null) put("transferProblem", reason)
            }
        }
    }
    private fun requiresCopyForMove(a: Asset, volume: String, path: String): Boolean =
        FolderTransferPolicy.requiresCopyForMove(a.volume, volume,
            requireNotNull(FolderTransferPolicy.collection(a.type, path)), a.owner == context.packageName)
    private fun needsOriginalPermission(a: Asset, readsOriginal: Boolean): Boolean =
        FolderTransferPolicy.needsOriginalPermission(readsOriginal, a.owner == context.packageName,
            context.checkSelfPermission(Manifest.permission.ACCESS_MEDIA_LOCATION) == PackageManager.PERMISSION_GRANTED)
    private fun needsWrite(a: Asset): Boolean = a.owner != context.packageName &&
        context.checkUriPermission(a.uri, Process.myPid(), Process.myUid(), Intent.FLAG_GRANT_WRITE_URI_PERMISSION) != PackageManager.PERMISSION_GRANTED
    fun transfer(plan: FolderTransferPlan): Map<String, Any> {
        val request = plan.request
        root(request.volume)
        check(writableVolume(request.volume)) { "Storage is disconnected or read-only" }
        val affected = linkedMapOf<String, String>()
        val revisions = mutableMapOf<String, List<Long>>()
        val failed = linkedMapOf<String, String>()
        val retained = linkedMapOf<String, String>()
        val skipped = mutableListOf<String>()
        for (id in request.ids.distinct()) {
            try {
                val a = asset(id) ?: error("Photo is unavailable; check photo access")
                check(plan.sources[id] == stamp(a)) { "Photo changed while waiting for permission. Retry the operation." }
                if (!request.copy && a.volume == request.volume && a.path == request.path) {
                    skipped.add(id)
                    continue
                }
                if (request.copy) affected[id] = copy(a, request).id
                else affected[id] = move(a, request, revisions)
            } catch (e: Exception) {
                failed[id] = e.message ?: "Could not transfer this item"
                if (e is RetainedCopyException) retained[id] = e.copyID
            }
        }
        return mapOf("cancelled" to false, "transferred" to affected, "failed" to failed,
            "skipped" to skipped, "retainedCopies" to retained, "movedRevisions" to revisions)
    }
    private fun move(a: Asset, request: FolderTransferRequest, revisions: MutableMap<String, List<Long>>): String {
        if (!requiresCopyForMove(a, request.volume, request.path)) {
            val moved = moveSameVolume(a, request.path)
            if (moved.volume == a.volume && moved.added == a.added && moved.type == a.type &&
                moved.size == a.size && moved.modified == a.modified) {
                revisions[a.id] = listOf(a.generation, moved.generation)
            }
            return a.id
        }
        // A typed media write grant does not authorize MediaStore.Files updates.
        // Reuse verified copy/delete for unowned Files destinations as well as
        // cross-volume moves, with the same receipt-based Favorites recovery.
        val source = stamp(a)
        val key = moveKey(source, request.volume, request.path)
        val previous = journal.find(key)
        if (previous != null && queryService.assetExists(previous.destination.id, request.volume) == false) {
            journal.remove(listOf(key))
        }
        return VerifiedMove(moveIO(request, source.volume), journal)
            .move(key, source, request.volume, request.path).destination.id
    }
    private fun moveKey(source: MoveSource, volume: String, path: String): String =
        MessageDigest.getInstance("SHA-256").digest("${source.id}|${source.identity}|$volume|$path".toByteArray())
            .joinToString("") { "%02x".format(it) }
    private fun moveIO(request: FolderTransferRequest, sourceVolume: String): MoveIO = object : MoveIO {
        override fun sourceExists(id: String): Boolean? = queryService.assetExists(id, sourceVolume)

        override fun currentSource(id: String): MoveSource? {
            root(sourceVolume) // An unmounted source must never be mistaken for a deleted source.
            return asset(id, hidden = true)?.let(::stamp)
        }
        override fun copyOriginal(source: MoveSource): VerifiedCopy {
            val a = asset(source.id) ?: error("Original unavailable")
            check(stamp(a) == source) { "Original changed" }
            return copy(a, request, source)
        }
        override fun verifyCopy(copy: VerifiedCopy): Boolean {
            val a = asset(copy.id, hidden = true) ?: return false
            val stamp = stamp(a)
            if (a.trashed || stamp.identity != copy.identity || a.volume != request.volume ||
                a.path != request.path || hash(a.uri) != copy.sha256) return false
            // A crash after the receipt was saved can leave a verified pending copy.
            if (a.pending) check(resolver.update(a.uri, ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
            }, null, null) == 1) { "Could not publish recovered copy" }
            return true
        }
        override fun sourceHash(source: MoveSource): String = hash((asset(source.id) ?: error("Original unavailable")).uri)
        override fun deleteOriginal(source: MoveSource): Boolean {
            val a = asset(source.id) ?: return false
            if (stamp(a) != source) return false
            return resolver.delete(a.uri, "generation_added = ? AND generation_modified = ?",
                arrayOf(a.added.toString(), a.generation.toString())) == 1
        }
    }
    fun completedMoves(): List<Map<String, String>> = journal.all().mapNotNull { receipt ->
        try {
            val destination = asset(receipt.destination.id) ?: return@mapNotNull null
            val destStamp = stamp(destination)
            if (destStamp.identity != receipt.destination.identity) return@mapNotNull null
            if (!receipt.completed) {
                // Recover the crash window after deletion, without ever deleting a surviving source.
                val io = moveIO(FolderTransferRequest(emptyList(), receipt.volume, receipt.path, false), receipt.source.volume)
                if (!io.canRecover(receipt)) return@mapNotNull null
                journal.save(receipt.copy(completed = true))
            }
            mapOf("key" to receipt.key, "sourceID" to receipt.source.id, "sourceIdentity" to receipt.source.identity,
                "destinationID" to destination.id, "destinationIdentity" to destStamp.identity)
        } catch (_: Exception) { null } // Disconnected storage is not evidence of deletion.
    }
    private fun finishFolderChange(key: String, target: String?, at: Long) {
        val edit = renameJournal.edit().remove(key).remove("final:$key")
        if (target != null) edit.putString("done:$at:$key", target)
        check(edit.commit()) { "Could not save completed folder change" }
    }
    fun completedFolderChanges(): List<Map<String, String>> {
        val pending = renameJournal.all
        for ((key, target) in pending) {
            val at = pending["final:$key"] as? Long ?: continue
            if (target !is String) continue
            val volume = key.substringBefore(':')
            val path = key.substringAfter(':')
            // Disconnected or inaccessible storage cannot prove that the source is gone.
            val finished = runCatching {
                writableVolume(volume) && context.hasFullMediaReadAccess() &&
                    FolderTree.renameFinished(directory(volume, path), directory(volume, target)) &&
                    folderMedia(volume, path).isEmpty()
            }.getOrDefault(false)
            if (finished) finishFolderChange(key, target, at)
        }
        return renameJournal.all.toSortedMap().mapNotNull { (key, target) ->
            if (!key.startsWith("done:") || target !is String) return@mapNotNull null
            val source = key.split(':', limit = 3).last()
            mapOf("key" to key, "volume" to source.substringBefore(':'), "path" to source.substringAfter(':'),
                "target" to target)
        }
    }
    fun acknowledgeMoves(keys: List<String>) {
        val (changes, moves) = keys.partition { it.startsWith("done:") }
        if (moves.isNotEmpty()) journal.remove(moves)
        if (changes.isNotEmpty()) {
            val edit = renameJournal.edit()
            changes.forEach(edit::remove)
            check(edit.commit()) { "Could not acknowledge folder changes" }
        }
    }
    private fun moveSameVolume(a: Asset, target: String): Asset {
        val current = asset(a.id) ?: error("Original unavailable")
        check(stamp(current) == stamp(a)) { "Original changed" }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.RELATIVE_PATH, target)
            put(MediaStore.MediaColumns.DISPLAY_NAME, availableName(a.name, a.volume, target))
        }
        check(resolver.update(writeUri(a, target), values, "generation_added = ? AND generation_modified = ?",
            arrayOf(a.added.toString(), a.generation.toString())) == 1) { "Move was not completed" }
        val moved = asset(a.id)
        check(moved != null && moved.path == target) { "Could not verify the destination" }
        return moved
    }
    private fun availableName(name: String, volume: String, path: String): String {
        val exists = resolver.query(files, arrayOf("_id"), "volume_name = ? AND relative_path = ? AND _display_name = ?",
            arrayOf(volume, path, name), null)?.use { it.moveToFirst() } ?: true
        if (!exists) return name
        val extension = name.substringAfterLast('.', "")
        val stem = if (extension.isEmpty()) name else name.dropLast(extension.length + 1)
        return "$stem-${UUID.randomUUID()}" + if (extension.isEmpty()) "" else ".$extension"
    }
    private fun writeCollection(type: Int, volume: String, path: String): Uri =
        when (FolderTransferPolicy.collection(type, path) ?: error("Unsupported media destination")) {
            FolderTransferPolicy.Collection.IMAGES -> MediaStore.Images.Media.getContentUri(volume)
            FolderTransferPolicy.Collection.VIDEOS -> MediaStore.Video.Media.getContentUri(volume)
            FolderTransferPolicy.Collection.FILES -> MediaStore.Files.getContentUri(volume)
        }
    private fun writeUri(a: Asset, path: String): Uri = ContentUris.withAppendedId(
        writeCollection(a.type, a.volume, path), a.id.toLong())
    private fun copy(a: Asset, request: FolderTransferRequest, source: MoveSource? = null): VerifiedCopy {
        val key = source?.let { moveKey(it, request.volume, request.path) }
        val collection = writeCollection(a.type, request.volume, request.path)
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, availableName(a.name, request.volume, request.path))
            put(MediaStore.MediaColumns.MIME_TYPE, a.mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, request.path)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val destination = resolver.insert(collection, values) ?: error("Could not create copy")
        var published = false
        try {
            val (bytes, checksum) = openMedia(a.uri).use { input ->
                val fd = resolver.openFileDescriptor(destination, "w") ?: error("Could not write copy")
                ParcelFileDescriptor.AutoCloseOutputStream(fd).use { output ->
                    input.sha256(output).also {
                        output.flush()
                        output.fd.sync()
                    }
                }
            }
            check(bytes > 0 && (a.size <= 0 || bytes == a.size)) { "Copy was incomplete" }
            check(hash(destination) == checksum) { "Copied bytes did not match the original" }
            val pending = asset(ContentUris.parseId(destination).toString(), hidden = true) ?: error("Could not verify pending copy")
            // Publishing re-scans embedded dates and replaces DATE_TAKEN. Preserve
            // filesystem mtime instead, so Ente's existing fallback still dates
            // screenshots/downloads correctly without rewriting their bytes.
            val modified = File(a.dataPath).lastModified().takeIf { it > 0 }
                ?: (a.modified.takeIf { it > 0 } ?: a.dateAdded) * 1000
            check(File(pending.dataPath).setLastModified(modified)) { "Could not preserve the original file date" }
            if (source != null && key != null) {
                val verified = VerifiedCopy(pending.id, stamp(pending).identity, checksum)
                journal.save(MoveReceipt(key, source, verified, request.volume, request.path))
            }
            check(resolver.update(destination, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null) == 1) { "Could not publish copy" }
            published = true
            val copied = asset(ContentUris.parseId(destination).toString()) ?: error("Could not verify published copy")
            return VerifiedCopy(copied.id, stamp(copied).identity, checksum)
        } catch (e: Exception) {
            // Once published, preserve the visible copy and its recovery receipt.
            // Only our unpublished temporary file can be discarded on failure.
            if (published) throw RetainedCopyException(ContentUris.parseId(destination).toString(),
                "Copy published but verification could not finish. Original kept; check storage and retry.", e)
            val removed = try { resolver.delete(destination, null, null) == 1 } catch (_: Exception) { false }
            if (removed && key != null) journal.discardRolledBackCopy(key, ContentUris.parseId(destination).toString())
            throw e
        }
    }
    private fun folderMedia(volume: String, path: String, hidden: Boolean = false): List<Asset> {
        // Avoid LIKE: percent and underscore are valid literal folder-name characters.
        val predicate = if (hidden) "media_type IN (1,3)" else visible
        return query("$predicate AND volume_name = ? AND substr(relative_path, 1, ?) = ?",
            arrayOf(volume, path.codePointCount(0, path.length).toString(), path), hidden)
    }
    private fun auditTree(volume: String, path: String, action: FolderMutationAction): Pair<List<Asset>, List<String>> {
        check(context.hasFullMediaReadAccess()) {
            "Folder rename/delete needs access to all photos and videos. Allow full photo access in Android Settings."
        }
        val dir = directory(volume, path)
        check(dir.isDirectory) { "Folder no longer exists" }
        val all = folderMedia(volume, path, hidden = true)
        check(all.none { it.pending } && (action != FolderMutationAction.RENAME || all.none { it.trashed })) {
            "Folder contains pending or trashed media. Finish saving, or restore/empty its trash before renaming."
        }
        val expected = all.map { File(it.dataPath).absolutePath }.toSet()
        val directories = FolderTree.audit(root(volume), dir, expected)
        return all.filter { !it.trashed && !it.pending } to directories
    }
    fun prepareMutation(rawAction: String, volume: String, rawPath: String, name: String?): Map<String, Any> {
        val action = requireNotNull(FolderMutationAction.entries.firstOrNull { it.channelValue == rawAction }) {
            "Unknown folder action"
        }
        val path = FolderPaths.mutable(rawPath)
        val (assets, directories) = auditTree(volume, path, action)
        val target = if (action == FolderMutationAction.RENAME) FolderPaths.renamed(path, requireNotNull(name)) else null
        var merge = false
        if (target != null) {
            assets.forEach { writeCollection(it.type, volume, FolderPaths.destination(it.path, path, target)) }
            require(!path.equals(target, ignoreCase = true)) { "Choose a different folder name" }
            val dest = directory(volume, target)
            val previous = renameJournal.getString("$volume:$path", null)
            // A journal entry alone cannot prove that a path was not reused.
            // Only offer a retry with an explicit merge confirmation.
            merge = dest.exists() || dest.parentFile?.listFiles()?.any { it.name.equals(dest.name, ignoreCase = true) } == true
            require(!merge || (previous == target && dest.isDirectory)) { "A folder with this name already exists" }
        }
        val token = UUID.randomUUID().toString()
        preview = FolderMutationPlan(token, action, volume, path, target, merge, stamps(assets), directories,
            assets.filter(::needsWrite).map { it.uri },
            target != null && assets.any {
                needsOriginalPermission(it, requiresCopyForMove(it, volume, FolderPaths.destination(it.path, path, target)))
            })
        return mutableMapOf<String, Any>("token" to token, "count" to assets.size,
            "nestedFolders" to (directories.size - 1), "action" to action.channelValue, "merge" to merge).apply {
            if (target != null) put("destination", folder(volume, target))
        }
    }
    fun takeMutation(token: String): FolderMutationPlan =
        preview?.takeIf { it.token == token }?.also { preview = null } ?: error("Folder preview expired; try again")
    fun mutate(plan: FolderMutationPlan): Map<String, Any> {
        val (assets, directories) = auditTree(plan.volume, plan.path, plan.action)
        check(stamps(assets) == plan.sources && directories.toSet() == plan.directories.toSet()) {
            "Folder changed while waiting for permission. No files were changed; try again."
        }
        val key = "${plan.volume}:${plan.path}"
        if (renameJournal.contains("final:$key")) check(renameJournal.edit().remove("final:$key").commit())
        if (plan.target != null) {
            val dest = directory(plan.volume, plan.target)
            check(if (plan.merge) dest.isDirectory else !dest.exists()) { "Destination changed while waiting. No files were changed." }
            check(renameJournal.edit().putString(key, plan.target).commit()) { "Could not save rename recovery information" }
            if (!plan.merge) check(dest.mkdir()) { "Could not create destination folder" }
            for (path in directories) {
                val dest = directory(plan.volume, FolderPaths.destination(path, plan.path, plan.target))
                check(dest.isDirectory || dest.mkdirs()) { "Could not create destination folder" }
            }
        }
        val affected = mutableListOf<String>()
        val revisions = mutableMapOf<String, List<Long>>()
        val failed = linkedMapOf<String, String>()
        for (a in assets) {
            try {
                check(asset(a.id)?.let(::stamp) == plan.sources[a.id]) { "File changed during the operation" }
                if (plan.target != null) move(a, FolderTransferRequest(listOf(a.id), plan.volume,
                    FolderPaths.destination(a.path, plan.path, plan.target), false), revisions)
                else {
                    check(resolver.update(a.uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_TRASHED, 1) },
                        "generation_added = ? AND generation_modified = ?", arrayOf(a.added.toString(), a.generation.toString())) == 1) { "Could not move file to trash" }
                }
                affected.add(a.id)
            } catch (e: Exception) { failed[a.id] = e.message ?: "Could not change this item" }
        }
        // Never delete a directory containing anything, including hidden files.
        var removed = false
        var completed = false
        var finalizationError: String? = null
        val at = System.currentTimeMillis()
        try {
            // A crash after removing the source must still leave a receipt for Rituals.
            if (plan.target != null && failed.isEmpty()) {
                check(renameJournal.edit().putLong("final:$key", at).commit()) { "Could not save rename state" }
            }
            for (path in directories.sortedByDescending { it.length })
                FolderTree.removeIfEmpty(directory(plan.volume, path))
            removed = !directory(plan.volume, plan.path).exists()
            val remaining = folderMedia(plan.volume, plan.path).isNotEmpty()
            // Reinspect remaining directories so newly arrived non-media files
            // cannot turn an incomplete deletion into a reported success.
            if (!removed) auditTree(plan.volume, plan.path, plan.action)
            completed = failed.isEmpty() && !remaining && (plan.target == null || removed)
        } catch (e: Exception) {
            finalizationError = e.message ?: "Storage became unavailable"
        }
        if (completed) finishFolderChange(key, if (removed) plan.target.orEmpty() else null, at)
        val warning = when {
            finalizationError != null -> "Completed changes were kept, but the folder could not be checked: $finalizationError"
            !completed -> "Some contents remain in the original folder. Retry to finish; completed changes were kept."
            !removed -> "Photos are in Android trash. The directory stays on disk until its trash is cleared."
            else -> ""
        }
        return mutableMapOf<String, Any>("cancelled" to false, "completed" to completed,
            "affectedIDs" to affected, "failed" to failed, "movedRevisions" to revisions,
            "directoryRemoved" to removed, "message" to warning).apply {
            if (plan.target != null) put("destination", folder(plan.volume, plan.target))
        }
    }
}
