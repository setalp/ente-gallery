package io.ente.photos.platform.localmedia

import android.provider.MediaStore
import org.junit.Assert.assertEquals
import org.junit.Test

class LocalMediaMutationActionTest {
    @Test fun restoredPhotosAreExcludedFromStaleTrashSelections() {
        assertEquals(MediaStore.MATCH_ONLY, LocalMediaMutationAction.DELETE.matchTrashed)
        assertEquals(MediaStore.MATCH_ONLY, LocalMediaMutationAction.RESTORE_FROM_TRASH.matchTrashed)
        assertEquals(MediaStore.MATCH_EXCLUDE, LocalMediaMutationAction.MOVE_TO_TRASH.matchTrashed)
    }
}
