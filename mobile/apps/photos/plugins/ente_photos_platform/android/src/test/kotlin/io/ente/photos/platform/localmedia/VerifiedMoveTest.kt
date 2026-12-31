package io.ente.photos.platform.localmedia

import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream

class VerifiedMoveTest {
    @Test fun selectionFallsBackToContentForNonFileStreams() {
        val bytes = byteArrayOf(1, 2, 3)
        assertEquals("sha256:" + bytes.inputStream().sha256().second,
            legacyAssetIdentity(forSelection = true) { bytes.inputStream() })
    }

    @Test fun unreadableLegacyAssetsAreSkippedIndividually() {
        val tokens = (1..6).mapNotNull { id ->
            legacyAssetIdentity {
                when (id) {
                    2 -> throw FileNotFoundException()
                    3 -> throw SecurityException()
                    4 -> null
                    5 -> object : InputStream() {
                        override fun read(): Int = throw IOException()
                    }
                    else -> byteArrayOf(id.toByte()).inputStream()
                }
            }
        }
        assertEquals(listOf(1, 6).map { "sha256:" + byteArrayOf(it.toByte()).inputStream().sha256().second }, tokens)
    }

    @Test fun hashingAndCopyingReadTheSameOriginalBytes() {
        val source = ByteArray(256 * 1024 + 3) { it.toByte() }
        val copy = ByteArrayOutputStream()
        val (bytes, checksum) = source.inputStream().sha256(copy)
        assertEquals(source.size.toLong(), bytes)
        assertArrayEquals(source, copy.toByteArray())
        assertEquals(checksum, copy.toByteArray().inputStream().sha256().second)
    }

    private class Fixture : MoveIO, MoveJournal {
        val source = MoveSource("10", "original", "v1", "primary")
        val copy = VerifiedCopy("20", "copy", "sha256")
        var current: MoveSource? = source
        var receipt: MoveReceipt? = null
        var copies = 0
        var deletions = 0
        var saves = 0
        var validCopy = true
        var sourceChecksum = "sha256"
        var copyError = false
        var deleteAllowed = true
        var sourceOffline = false
        var fullAccess = true
        var failSaveAt = 0
        var afterCopy: (() -> Unit)? = null
        var afterSourceHash: (() -> Unit)? = null
        var secondVerificationFails = false
        var verifications = 0
        val events = mutableListOf<String>()
        override fun currentSource(id: String): MoveSource? {
            check(!sourceOffline) { "Source disconnected" }
            return current.takeIf { fullAccess }
        }
        override fun sourceExists(id: String): Boolean? = if (fullAccess) current != null else null
        override fun copyOriginal(source: MoveSource): VerifiedCopy {
            copies++; events.add("copy")
            check(!copyError) { "No space or copy verification failed" }
            afterCopy?.invoke(); return copy
        }
        override fun verifyCopy(copy: VerifiedCopy): Boolean {
            events.add("verify"); verifications++
            return validCopy && !(secondVerificationFails && verifications == 2)
        }
        override fun sourceHash(source: MoveSource): String {
            events.add("sourceHash"); afterSourceHash?.invoke(); return sourceChecksum
        }
        override fun deleteOriginal(source: MoveSource): Boolean {
            deletions++; events.add("delete")
            if (!deleteAllowed) return false
            current = null; return true
        }
        override fun find(key: String) = receipt
        override fun save(receipt: MoveReceipt) {
            saves++; events.add("save")
            check(saves != failSaveAt) { "Journal full" }; this.receipt = receipt
        }
        override fun all() = listOfNotNull(receipt)
        override fun remove(keys: List<String>) { receipt = null }
        fun run() = VerifiedMove(this, this).move("key", source, "sdcard", "Pictures/Trips/")
        fun retained(): RetainedCopyException = assertThrows(RetainedCopyException::class.java) { run() }
    }
    @Test fun verifiesAndJournalsBeforeDeleting() {
        val f = Fixture(); assertTrue(f.run().completed)
        assertEquals(listOf("copy", "save", "verify", "sourceHash", "verify", "delete", "save"), f.events)
        assertNull(f.current)
    }
    @Test fun noDeletionAfterIncompleteCopy() {
        val f = Fixture(); f.copyError = true
        assertThrows(IllegalStateException::class.java) { f.run() }
        assertEquals(0, f.deletions); assertNull(f.receipt)
    }
    @Test fun successfulRollbackOnlyForgetsTheDeletedPendingCopy() {
        val f = Fixture()
        f.receipt = MoveReceipt("key", f.source, f.copy, "sdcard", "Pictures/Trips/")
        f.discardRolledBackCopy("key", "other")
        assertNotNull(f.receipt)
        f.discardRolledBackCopy("key", f.copy.id)
        assertTrue(f.run().completed)
        assertEquals(1, f.copies)
    }
    @Test fun durableReceiptRequiredBeforeDeleting() {
        val f = Fixture(); f.failSaveAt = 1
        assertEquals("20", f.retained().copyID); assertEquals(0, f.deletions)
    }
    @Test fun checksumMismatchPreservesOriginal() {
        val f = Fixture(); f.sourceChecksum = "different"
        f.retained(); assertEquals(0, f.deletions); assertNotNull(f.current)
    }
    @Test fun changedSourceDuringCopyIsNotDeleted() {
        val f = Fixture(); f.afterCopy = { f.current = f.source.copy(version = "edited") }
        f.retained(); assertEquals(0, f.deletions)
    }
    @Test fun changedSourceDuringVerificationIsNotDeleted() {
        val f = Fixture(); f.afterSourceHash = { f.current = f.source.copy(version = "edited") }
        f.retained(); assertEquals(0, f.deletions)
    }
    @Test fun missingDestinationPreservesOriginal() {
        val f = Fixture(); f.validCopy = false
        f.retained(); assertEquals(0, f.deletions)
    }
    @Test fun destinationMustStillMatchImmediatelyBeforeDeletion() {
        val f = Fixture(); f.secondVerificationFails = true
        f.retained(); assertEquals(0, f.deletions)
    }
    @Test fun deniedDeleteCanResumeWithoutAnotherCopy() {
        val f = Fixture(); f.deleteAllowed = false
        f.retained(); assertNotNull(f.current); assertFalse(f.receipt!!.completed)
        f.deleteAllowed = true; assertTrue(f.run().completed)
        assertEquals(1, f.copies); assertEquals(2, f.deletions)
    }
    @Test fun earlierReceiptCannotDeleteAnEditedOriginal() {
        val f = Fixture(); f.deleteAllowed = false; f.retained()
        f.current = f.source.copy(version = "edited")
        f.retained(); assertEquals(1, f.copies); assertEquals(1, f.deletions)
    }
    @Test fun completionWriteFailureRemainsRecoverable() {
        val f = Fixture(); f.failSaveAt = 2
        assertTrue(f.run().completed); assertFalse(f.receipt!!.completed)
        assertTrue(f.run().completed); assertTrue(f.receipt!!.completed)
        assertEquals(1, f.copies); assertEquals(1, f.deletions)
    }
    @Test fun disconnectedSourceIsNotTreatedAsDeleted() {
        val f = Fixture(); f.deleteAllowed = false; f.retained()
        f.sourceOffline = true; f.retained()
        assertFalse(f.receipt!!.completed); assertEquals(1, f.deletions)
    }
    @Test fun losingPhotoAccessDoesNotCompleteAnUnfinishedMove() {
        val f = Fixture()
        f.deleteAllowed = false
        f.retained()
        f.fullAccess = false
        assertFalse(f.canRecover(f.receipt!!))
        f.retained()
        assertFalse(f.receipt!!.completed)
        assertEquals(f.source, f.current)

        f.fullAccess = true
        f.deleteAllowed = true
        assertTrue(f.run().completed)
        assertEquals(1, f.copies)
    }
    @Test fun aCrashAfterDeletingCanRecoverEvenIfCompletionSaveFails() {
        val f = Fixture(); f.receipt = MoveReceipt("key", f.source, f.copy, "sdcard", "Pictures/Trips/")
        f.current = null; f.failSaveAt = 1
        assertTrue(f.run().completed); assertEquals(0, f.copies); assertEquals(0, f.deletions)
    }
}
