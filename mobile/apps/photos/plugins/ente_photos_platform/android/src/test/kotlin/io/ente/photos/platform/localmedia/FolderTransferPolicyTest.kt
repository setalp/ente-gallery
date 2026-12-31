package io.ente.photos.platform.localmedia

import org.junit.Assert.*
import org.junit.Test

class FolderTransferPolicyTest {
    @Test fun largeSelectionsAreValidatedAndBatchedOncePerId() {
        val ids = (1..2001).map { it.toString() }
        val batches = FolderTransferPolicy.queryBatches(ids + "1").toList()
        assertEquals(listOf(500, 500, 500, 500, 1), batches.map { it.size })
        assertEquals(ids, batches.flatten())
        assertThrows(IllegalArgumentException::class.java) { FolderTransferPolicy.queryBatches(ids + "invalid") }
    }

    @Test fun editedReusedOrUnverifiedIdBlocksEntireTransferBeforeGrants() {
        val token = mediaIdentity("primary", "v1", 20, 1)
        FolderTransferPolicy.checkSelection(token, 22, "$token:22")
        for (old in listOf(null, token, "$token:21",
            mediaIdentity("primary", "v1", 10, 1) + ":22", mediaIdentity("primary", "v2", 20, 1) + ":22")) {
            assertThrows(IllegalStateException::class.java) {
                FolderTransferPolicy.checkSelection(token, 22, old)
            }
        }
    }

    @Test fun routesMediaByDestinationAndType() {
        for (path in listOf("DCIM/Camera/", "Pictures/Trips/", "pictures/Trips/")) {
            assertEquals(FolderTransferPolicy.Collection.IMAGES, FolderTransferPolicy.collection(1, path))
            assertEquals(FolderTransferPolicy.Collection.VIDEOS, FolderTransferPolicy.collection(3, path))
        }
        for (path in listOf("Download/Trips/", "Documents/Scans/")) {
            for (type in listOf(1, 3))
                assertEquals(FolderTransferPolicy.Collection.FILES, FolderTransferPolicy.collection(type, path))
        }
        assertEquals(FolderTransferPolicy.Collection.VIDEOS, FolderTransferPolicy.collection(3, "Movies/Trips/"))
        assertNull(FolderTransferPolicy.collection(1, "Movies/Trips/"))
    }

    @Test fun mixedSelectionCannotPartiallyStartAtVideoOnlyDestination() {
        assertNotNull(FolderTransferPolicy.destinationProblem(listOf(3, 1), "Movies/Trips/"))
        assertNull(FolderTransferPolicy.destinationProblem(listOf(3, 1), "Download/Trips/"))
        assertNull(FolderTransferPolicy.destinationProblem(listOf(3), "Movies/Trips/"))
    }

    @Test fun unsupportedOrUnsafeDestinationsAreRejected() {
        for (path in listOf("Android/media/chat/", "Music/", "Other/", "Pictures/../Music/", "", "/Pictures/"))
            assertNotNull(path, FolderTransferPolicy.destinationProblem(listOf(1, 3), path))
        assertNull(FolderTransferPolicy.collection(2, "Download/"))
    }

    @Test fun movesToFilesReuseVerifiedCopyWhenTypedPermissionIsInsufficient() {
        val files = FolderTransferPolicy.Collection.FILES
        val images = FolderTransferPolicy.Collection.IMAGES
        assertTrue(FolderTransferPolicy.requiresCopyForMove("primary", "primary", files, false))
        assertFalse(FolderTransferPolicy.requiresCopyForMove("primary", "primary", files, true))
        assertFalse(FolderTransferPolicy.requiresCopyForMove("primary", "primary", images, false))
        assertTrue(FolderTransferPolicy.requiresCopyForMove("primary", "sd", images, true))
    }

    @Test fun copyingMovesAndCopiesRequireOriginalAccess() {
        assertTrue(FolderTransferPolicy.needsOriginalPermission(true, false, false))
        assertFalse(FolderTransferPolicy.needsOriginalPermission(false, false, false))
    }

    @Test fun ownedFilesAndExistingPermissionNeedNoNewPrompt() {
        for (copy in listOf(true, false)) {
            assertFalse(FolderTransferPolicy.needsOriginalPermission(copy, true, false))
            assertFalse(FolderTransferPolicy.needsOriginalPermission(copy, false, true))
        }
    }
}
