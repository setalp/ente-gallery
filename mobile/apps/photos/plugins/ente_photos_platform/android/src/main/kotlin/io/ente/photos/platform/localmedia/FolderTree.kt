package io.ente.photos.platform.localmedia

import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption

/** Full inventory before a folder operation; unknown contents are never moved or removed. */
internal object FolderTree {
    fun renameFinished(source: File, target: File): Boolean =
        Files.notExists(source.toPath(), LinkOption.NOFOLLOW_LINKS) &&
            Files.isDirectory(target.toPath(), LinkOption.NOFOLLOW_LINKS)

    fun pendingRenames(keys: Set<String>, volume: String, directory: (String) -> File): Map<String, File> =
        keys.filter { it.startsWith("$volume:") }.mapNotNull { key ->
            val path = key.substringAfter(':')
            val source = runCatching { directory(path) }.getOrNull()
            if (source?.isDirectory == true) path to source else null
        }.toMap()

    fun audit(root: File, dir: File, expectedFiles: Set<String>): List<String> {
        val actual = mutableSetOf<String>()
        val directories = mutableListOf<String>()
        fun visit(current: File) {
            check(current.canonicalFile == current.absoluteFile && current.toPath().startsWith(dir.toPath())) {
                "Linked folders cannot be managed here"
            }
            val children = current.listFiles() ?: error("Cannot inspect the entire folder. No files were changed.")
            directories.add(current.relativeTo(root).invariantSeparatorsPath + "/")
            for (child in children) {
                check(!Files.isSymbolicLink(child.toPath())) { "Linked files cannot be managed here" }
                if (Files.isDirectory(child.toPath(), LinkOption.NOFOLLOW_LINKS)) visit(child)
                else actual.add(child.absolutePath)
            }
        }
        visit(dir)
        check(actual == expectedFiles) {
            "Folder contains non-media, hidden or inaccessible files. Manage it with a file manager instead."
        }
        return directories
    }

    fun removeIfEmpty(dir: File) {
        // File.delete only removes empty directories; a newly arriving file is safe too.
        if (!Files.isSymbolicLink(dir.toPath()) && dir.isDirectory && dir.listFiles()?.isEmpty() == true) dir.delete()
    }
}
