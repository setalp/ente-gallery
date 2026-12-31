package io.ente.photos.platform.localmedia

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class FolderTreeTest {
    @get:Rule val temporary = TemporaryFolder()
    private fun root() = temporary.root.canonicalFile
    private fun folder(): File = File(root(), "Pictures/Trips").apply { mkdirs() }
    @Test fun interruptedFinalizationNeedsAbsentSourceAndRealDestination() {
        val source = folder()
        val target = File(source.parentFile, "New").apply { mkdir() }
        assertFalse(FolderTree.renameFinished(source, target))
        FolderTree.removeIfEmpty(source)
        assertTrue(FolderTree.renameFinished(source, target))
        target.delete()
        assertFalse(FolderTree.renameFinished(source, target))
        Files.createSymbolicLink(target.toPath(), temporary.newFolder().toPath())
        assertFalse(FolderTree.renameFinished(source, target))
    }
    @Test fun interruptedRenameRemainsListedWithOnlyNestedPhotos() {
        val dir = folder()
        File(dir, "Kids").mkdir()
        File(dir, "Kids/photo.jpg").writeText("photo")
        val journal = setOf("card:Pictures/Trips/", "card:Pictures/Gone/")
        assertEquals(mapOf("Pictures/Trips/" to dir),
            FolderTree.pendingRenames(journal, "card") { File(root(), it) })
        assertTrue(FolderTree.pendingRenames(journal, "other") { File(root(), it) }.isEmpty())
    }
    @Test fun inventoriesNestedAndEmptyDirectories() {
        val dir = folder(); val nested = File(dir, "Day 1").apply { mkdirs() }
        File(dir, "Empty").mkdirs(); val photo = File(nested, "a.jpg").apply { writeText("photo") }
        assertEquals(setOf("Pictures/Trips/", "Pictures/Trips/Day 1/", "Pictures/Trips/Empty/"),
            FolderTree.audit(root(), dir, setOf(photo.absolutePath)).toSet())
    }
    @Test fun unknownFileRejectsWholeFolderWithoutChangingAnything() {
        val dir = folder(); val hidden = File(dir, ".nomedia").apply { writeText("") }
        assertThrows(IllegalStateException::class.java) { FolderTree.audit(root(), dir, emptySet()) }
        assertTrue(hidden.exists()); assertTrue(dir.exists())
    }
    @Test fun aMissingIndexedFileRejectsTheFolder() {
        val dir = folder()
        assertThrows(IllegalStateException::class.java) { FolderTree.audit(root(), dir, setOf(File(dir,"a.jpg").absolutePath)) }
    }
    @Test fun linkedDirectoryIsNotTraversed() {
        val dir = folder(); val outside = File(root(), "Outside").apply { mkdirs() }
        Files.createSymbolicLink(File(dir,"linked").toPath(), outside.toPath())
        assertThrows(IllegalStateException::class.java) { FolderTree.audit(root(), dir, emptySet()) }
        assertTrue(outside.exists())
    }
    @Test fun linkedFileIsRejectedEvenIfIndexed() {
        val dir = folder(); val outside = File(root(), "private").apply { writeText("secret") }
        val link = File(dir, "a.jpg"); Files.createSymbolicLink(link.toPath(), outside.toPath())
        assertThrows(IllegalStateException::class.java) { FolderTree.audit(root(), dir, setOf(link.absolutePath)) }
        assertEquals("secret", outside.readText())
    }
    @Test fun cleanupNeverDeletesNewOrHiddenFiles() {
        val dir = folder(); FolderTree.audit(root(), dir, emptySet())
        val incoming = File(dir, ".incoming").apply { writeText("new") }
        FolderTree.removeIfEmpty(dir); assertEquals("new", incoming.readText())
        incoming.delete(); FolderTree.removeIfEmpty(dir); assertFalse(dir.exists())
    }
    @Test fun reservedRootsAndTraversalAreRejected() {
        for (path in listOf("Pictures/", "Android/data/", "Android/media/", "../DCIM/", "/DCIM/Trips/", "DCIM/../Trips/", "DCIM//Trips/")) {
            assertThrows(path, IllegalArgumentException::class.java) { FolderPaths.mutable(path) }
        }
    }
    @Test fun namesAndSubtreesSupportUnicodeAndLiteralWildcards() {
        assertEquals("Pictures/旅行 📷%_/", FolderPaths.renamed("Pictures/Trips/", "旅行 📷%_"))
        assertEquals("Pictures/New/Day 1/", FolderPaths.destination("Pictures/Trips/Day 1/", "Pictures/Trips/", "Pictures/New/"))
        assertThrows(IllegalArgumentException::class.java) { FolderPaths.destination("Pictures/Trips-old/", "Pictures/Trips/", "Pictures/New/") }
        for (name in listOf("", "..", ".hidden", "a/b", "a\\b", "a:b")) {
            assertThrows(IllegalArgumentException::class.java) { FolderPaths.name(name) }
        }
    }
}
