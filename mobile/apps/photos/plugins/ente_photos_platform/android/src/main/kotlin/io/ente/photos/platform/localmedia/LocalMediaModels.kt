package io.ente.photos.platform.localmedia

import android.app.PendingIntent
import android.net.Uri
import android.provider.MediaStore

internal enum class LocalMediaMutationAction(val matchTrashed: Int) {
    // An item selected in Trash may have been restored by another app.
    DELETE(MediaStore.MATCH_ONLY),
    MOVE_TO_TRASH(MediaStore.MATCH_EXCLUDE),
    RESTORE_FROM_TRASH(MediaStore.MATCH_ONLY),
}

internal enum class LocalMediaMutationStatus {
    COMPLETED,
    CANCELLED,
}

internal data class ResolvedMediaAsset(
    val id: String,
    val uri: Uri,
)

internal data class ResolvedMediaBatch(
    val existing: List<ResolvedMediaAsset>,
    val missingIds: List<String>,
)

internal data class LocalMediaMutationResult(
    val status: LocalMediaMutationStatus,
    val affectedIds: List<String>,
    val missingIds: List<String>,
)

internal sealed interface PreparedMediaMutation {
    data class NoOp(
        val result: LocalMediaMutationResult,
    ) : PreparedMediaMutation

    data class RequiresConfirmation(
        val pendingIntent: PendingIntent,
        val affectedIds: List<String>,
        val missingIds: List<String>,
    ) : PreparedMediaMutation
}
