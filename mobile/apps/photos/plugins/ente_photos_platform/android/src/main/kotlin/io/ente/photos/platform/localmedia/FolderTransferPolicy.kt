package io.ente.photos.platform.localmedia

/** MediaStore collection/path rules for our scoped-storage gallery. */
internal object FolderTransferPolicy {
    enum class Collection { IMAGES, VIDEOS, FILES }

    fun checkSelection(identity: String, generation: Long, expected: Any?) {
        check(expected == "$identity:$generation") {
            "Photo selection changed. Select the photos again."
        }
    }

    fun queryBatches(ids: List<String>): Sequence<List<String>> {
        val uniqueIds = ids.distinct()
        require(uniqueIds.all { it.toLongOrNull()?.let { value -> value >= 0 } == true }) { "Invalid media ID" }
        return uniqueIds.asSequence().chunked(500)
    }

    fun collection(mediaType: Int, path: String): Collection? {
        if (mediaType != 1 && mediaType != 3) return null
        val normalized = try { FolderPaths.normalized(path) } catch (_: IllegalArgumentException) { return null }
        return when (normalized.substringBefore('/').lowercase(java.util.Locale.ROOT)) {
            "dcim", "pictures" -> if (mediaType == 1) Collection.IMAGES else Collection.VIDEOS
            "movies" -> if (mediaType == 3) Collection.VIDEOS else null
            "download", "documents" -> Collection.FILES
            else -> null
        }
    }

    fun destinationProblem(mediaTypes: Iterable<Int>, path: String): String? =
        if (mediaTypes.all { collection(it, path) != null }) null
        else "This folder cannot receive all selected items. Choose Pictures, DCIM, Download or Documents; Movies supports videos only."

    fun requiresCopyForMove(
        sourceVolume: String,
        destinationVolume: String,
        collection: Collection,
        ownedByApp: Boolean,
    ): Boolean = sourceVolume != destinationVolume ||
        (collection == Collection.FILES && !ownedByApp)

    fun needsOriginalPermission(
        readsOriginal: Boolean,
        ownedByApp: Boolean,
        permissionGranted: Boolean,
    ): Boolean = readsOriginal && !ownedByApp && !permissionGranted
}
