package io.ente.photos.platform.localmedia

internal data class MoveSource(val id: String, val identity: String, val version: String, val volume: String)
internal data class VerifiedCopy(val id: String, val identity: String, val sha256: String)
internal data class MoveReceipt(
    val key: String, val source: MoveSource, val destination: VerifiedCopy,
    val volume: String, val path: String, val completed: Boolean = false,
)
internal interface MoveJournal {
    fun find(key: String): MoveReceipt?
    fun save(receipt: MoveReceipt)
    fun all(): List<MoveReceipt>
    fun remove(keys: List<String>)

    // Under selected-photo access, a future lookup cannot confirm absence.
    fun discardRolledBackCopy(key: String, id: String) {
        if (find(key)?.destination?.id == id) remove(listOf(key))
    }
}
internal interface MoveIO {
    fun currentSource(id: String): MoveSource?
    fun sourceExists(id: String): Boolean?
    fun copyOriginal(source: MoveSource): VerifiedCopy
    fun verifyCopy(copy: VerifiedCopy): Boolean
    fun sourceHash(source: MoveSource): String
    fun deleteOriginal(source: MoveSource): Boolean
}

// A filtered-out original can be invisible while the app-owned copy is still readable.
internal fun MoveIO.canRecover(receipt: MoveReceipt): Boolean =
    sourceExists(receipt.source.id) == false && verifyCopy(receipt.destination)

internal class RetainedCopyException(val copyID: String, message: String, cause: Exception? = null) :
    Exception(message, cause)

/** No source deletion before a durable receipt and a second byte/identity check.
 * Recovery never deletes media automatically: a surviving source needs a user retry.
 */
internal class VerifiedMove(private val io: MoveIO, private val journal: MoveJournal) {
    fun move(key: String, source: MoveSource, volume: String, path: String): MoveReceipt {
        var receipt = journal.find(key)
        if (receipt == null) {
            check(io.currentSource(source.id) == source) { "Original changed before copying; retry the move" }
            val copy = io.copyOriginal(source)
            receipt = MoveReceipt(key, source, copy, volume, path)
            try { journal.save(receipt) } catch (e: Exception) {
                throw RetainedCopyException(copy.id, "Copy saved, but the move could not be recorded. Original kept.", e)
            }
        }
        try {
            check(receipt.source == source) { "Original changed since the earlier copy. Both files were kept." }
            val current = io.currentSource(source.id)
            if (current == null) {
                // A previous process may have stopped just after deletion.
                check(io.canRecover(receipt)) { "Could not confirm the move. Check photo access and retry." }
                val completed = receipt.copy(completed = true)
                try { journal.save(completed) } catch (_: Exception) {}
                return completed
            }
            check(current == source) { "Original changed during the move. Both files were kept." }
            check(io.verifyCopy(receipt.destination)) { "Saved copy changed or is unavailable. Original kept." }
            check(io.sourceHash(source) == receipt.destination.sha256) { "Original contents changed. Both files were kept." }
            check(io.currentSource(source.id) == source) { "Original changed during verification. Both files were kept." }
            check(io.verifyCopy(receipt.destination)) { "Destination disconnected or changed. Original kept." }
            check(io.deleteOriginal(source)) { "Could not remove the original. Verified copy kept; retry to finish the move." }
            val completed = receipt.copy(completed = true)
            // The earlier receipt is already durable and can recover this exact
            // outcome if the completed-state write fails after source deletion.
            try { journal.save(completed) } catch (_: Exception) {}
            return completed
        } catch (e: Exception) {
            throw RetainedCopyException(receipt.destination.id, e.message ?: "Move unfinished; both files kept", e)
        }
    }
}

internal object FolderPaths {
    fun name(value: String): String {
        val name = value.trim()
        require(name.isNotEmpty() && name.length <= 100 && !name.startsWith('.') &&
            name.none { it.code < 32 || it in "<>:\"/\\|?*" }) { "Use a folder name without slashes or special characters" }
        return name
    }
    fun normalized(path: String): String {
        val segments = path.trimEnd('/').split('/')
        require(segments.isNotEmpty() && segments.all {
            it.isNotBlank() && it != "." && it != ".." && !it.contains('\\') && it.none { c -> c.code < 32 }
        }) { "Invalid folder path" }
        return segments.joinToString("/") + "/"
    }
    fun mutable(path: String): String {
        val normalized = normalized(path)
        require(normalized.trimEnd('/').contains('/')) { "Storage roots and top-level system folders cannot be renamed or deleted" }
        require(!normalized.startsWith("Android/", ignoreCase = true)) { "App-managed Android folders cannot be renamed or deleted here" }
        return normalized
    }
    fun renamed(path: String, name: String): String =
        mutable(path).trimEnd('/').substringBeforeLast('/') + "/" + FolderPaths.name(name) + "/"
    fun destination(child: String, source: String, target: String): String {
        require(child.startsWith(source)) { "File is outside the selected folder" }
        return target + child.removePrefix(source)
    }
}
