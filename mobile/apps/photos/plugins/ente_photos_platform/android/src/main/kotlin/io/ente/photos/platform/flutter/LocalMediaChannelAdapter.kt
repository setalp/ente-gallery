package io.ente.photos.platform.flutter

import android.app.Activity
import android.Manifest
import android.content.pm.PackageManager
import android.net.Uri
import io.ente.photos.platform.localmedia.FolderTransferPlan
import io.ente.photos.platform.localmedia.FolderMutationPlan
import android.content.Intent
import android.provider.MediaStore
import io.ente.photos.platform.localmedia.FolderMediaService
import io.ente.photos.platform.localmedia.FolderTransferRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.ente.photos.platform.localmedia.LocalMediaMutationAction
import io.ente.photos.platform.localmedia.LocalMediaMutationResult
import io.ente.photos.platform.localmedia.LocalMediaMutationService
import io.ente.photos.platform.localmedia.LocalMediaMutationStatus
import io.ente.photos.platform.localmedia.LocalMediaQueryService
import io.ente.photos.platform.localmedia.PreparedMediaMutation
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.util.concurrent.Executors

internal class LocalMediaChannelAdapter :
    MethodChannel.MethodCallHandler,
    PluginRegistry.ActivityResultListener, PluginRegistry.RequestPermissionsResultListener {
    private data class PendingMutation(
        val result: MethodChannel.Result,
        var affectedIds: List<String>? = null,
        var missingIds: List<String>? = null,
        var launched: Boolean = false,
        var transfer: FolderTransferPlan? = null,
        var folderMutation: FolderMutationPlan? = null,
        val writeBatches: java.util.ArrayDeque<List<Uri>> = java.util.ArrayDeque(),
    )

    private lateinit var methodChannel: MethodChannel
    private lateinit var queryService: LocalMediaQueryService
    private lateinit var folderService: FolderMediaService
    private lateinit var mutationService: LocalMediaMutationService
    private val executor = Executors.newSingleThreadExecutor()
    private val thumbnails = Executors.newFixedThreadPool(4)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var activity: Activity? = null
    private var pendingMutation: PendingMutation? = null

    @Volatile
    private var isClosed = false

    fun attach(binding: FlutterPlugin.FlutterPluginBinding) {
        isClosed = false
        val appContext = binding.applicationContext
        queryService = LocalMediaQueryService(appContext)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            folderService = FolderMediaService(appContext, queryService)
        }
        mutationService = LocalMediaMutationService(appContext.contentResolver)
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)
    }

    fun attachActivity(activity: Activity) {
        this.activity = activity
    }

    fun detachActivity(forConfigChanges: Boolean) {
        activity = null
        if (!forConfigChanges) {
            failPendingMutation(
                code = "local_media_activity_detached",
                message = "Activity detached before media mutation completed",
            )
        }
    }

    override fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (call.method.startsWith("localMedia.folder")) {
            handleFolderCall(call, result)
            return
        }
        when (call.method) {
            "localMedia.thumbnail" -> thumbnails.execute {
                try {
                    val bytes = queryService.thumbnail(
                        requireNotNull(call.argument<String>("localID")),
                        requireNotNull(call.argument<Number>("revision")).toLong(),
                        requireNotNull(call.argument<String>("cacheKey")),
                        call.argument<Boolean>("video") == true,
                        requireNotNull(call.argument<Int>("size")),
                        requireNotNull(call.argument<Int>("quality")),
                    )
                    if (!isClosed) result.success(bytes)
                } catch (error: Exception) {
                    if (!isClosed) result.error("local_media_thumbnail_failed", error.message, null)
                }
            }
            "localMedia.assetIdentities" -> handleAssetIdentities(call, result)
            "localMedia.assetExists" -> handleAssetExists(call, result)
            "localMedia.deleteAssets" ->
                handleMutation(LocalMediaMutationAction.DELETE, call, result)

            "localMedia.moveToTrash" ->
                handleMutation(LocalMediaMutationAction.MOVE_TO_TRASH, call, result)

            "localMedia.restoreFromTrash" ->
                handleMutation(LocalMediaMutationAction.RESTORE_FROM_TRASH, call, result)

            else -> result.notImplemented()
        }
    }

    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ): Boolean {
        if (requestCode != MEDIA_MUTATION_REQUEST_CODE) {
            return false
        }
        val pending = pendingMutation ?: return false
        if (!pending.launched) {
            return false
        }
        if (pending.transfer != null || pending.folderMutation != null) {
            pending.launched = false
            if (resultCode == Activity.RESULT_OK) requestNextFolderPermission(pending)
            else cancelFolderOperation(pending)
            return true
        }
        pendingMutation = null
        val mutationResult = if (resultCode == Activity.RESULT_OK) {
            LocalMediaMutationResult(
                status = LocalMediaMutationStatus.COMPLETED,
                affectedIds = pending.affectedIds.orEmpty(),
                missingIds = pending.missingIds.orEmpty(),
            )
        } else {
            LocalMediaMutationResult(
                status = LocalMediaMutationStatus.CANCELLED,
                affectedIds = emptyList(),
                missingIds = pending.missingIds.orEmpty(),
            )
        }
        pending.result.success(mutationResult.toChannelMap())
        return true
    }

    fun detach() {
        isClosed = true
        methodChannel.setMethodCallHandler(null)
        failPendingMutation(
            code = "local_media_activity_detached",
            message = "Plugin detached before media mutation completed",
        )
        activity = null
        executor.shutdownNow()
        thumbnails.shutdownNow()
        mainHandler.removeCallbacksAndMessages(null)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean {
        if (requestCode != ORIGINAL_MEDIA_REQUEST_CODE) return false
        val pending = pendingMutation ?: return false
        if (grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }) {
            requestNextFolderPermission(pending)
        } else {
            pendingMutation = null
            pending.result.error("local_media_original_access",
                "Allow photo location access to copy or move original files without losing embedded metadata. No files were changed.", null)
        }
        return true
    }

    private fun handleFolderCall(call: MethodCall, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            result.error("local_media_unsupported", "Folder operations require Android 11 or newer", null)
            return
        }
        if (call.method == "localMedia.folderTransfer" || call.method == "localMedia.folderMutate") {
            if (pendingMutation != null || activity == null) {
                result.error("local_media_busy", "Another operation is pending, or the app is not active", null)
                return
            }
            val pending = PendingMutation(result)
            pendingMutation = pending
            executor.execute {
                try {
                    val uris: List<Uri>
                    val needsLocation: Boolean
                    if (call.method == "localMedia.folderTransfer") {
                        val raw = requireNotNull(call.argument<List<*>>("localIDs"))
                        require(raw.all { it is String }) { "Invalid media IDs" }
                        val request = FolderTransferRequest(raw.map { it as String },
                            requireNotNull(call.argument<String>("volume")), requireNotNull(call.argument<String>("path")),
                            requireNotNull(call.argument<Boolean>("copy")))
                        val expected = requireNotNull(call.argument<Map<*, *>>("identities"))
                        val plan = folderService.prepareTransfer(request, expected)
                        pending.transfer = plan
                        uris = plan.writeUris
                        needsLocation = plan.needsOriginalPermission
                    } else {
                        val plan = folderService.takeMutation(requireNotNull(call.argument<String>("token")))
                        pending.folderMutation = plan
                        uris = plan.writeUris
                        needsLocation = plan.needsOriginalPermission
                    }
                    uris.chunked(2000).forEach(pending.writeBatches::add)
                    mainHandler.post {
                        if (isClosed || pendingMutation !== pending) return@post
                        try {
                            if (needsLocation) requireNotNull(activity).requestPermissions(
                                arrayOf(Manifest.permission.ACCESS_MEDIA_LOCATION), ORIGINAL_MEDIA_REQUEST_CODE)
                            else requestNextFolderPermission(pending)
                        } catch (e: Exception) { failFolderOperation(pending, e) }
                    }
                } catch (e: Exception) { mainHandler.post { failFolderOperation(pending, e) } }
            }
            return
        }
        executor.execute {
            try {
                val value: Any? = when (call.method) {
                    "localMedia.folders" -> folderService.folders(call.argument("revision"))
                    "localMedia.folderDestinations" -> folderService.destinations(
                        requireNotNull(call.argument<List<String>>("localIDs")), call.argument("revision"))
                    "localMedia.folderVolumes" -> folderService.storageVolumes()
                    "localMedia.folderCompletedMoves" -> folderService.completedMoves()
                    "localMedia.folderCompletedChanges" -> folderService.completedFolderChanges()
                    "localMedia.folderAcknowledgeMoves" -> {
                        folderService.acknowledgeMoves(requireNotNull(call.argument<List<String>>("keys"))); null
                    }
                    "localMedia.folderPrepareMutation" -> folderService.prepareMutation(
                        requireNotNull(call.argument<String>("action")), requireNotNull(call.argument<String>("volume")),
                        requireNotNull(call.argument<String>("path")), call.argument<String>("name"))
                    "localMedia.folderAssetDates" -> {
                        val ids = call.argument<List<String>>("localIDs")
                        if (ids != null) folderService.assetDates(ids)
                        else folderService.folderAssetDates(
                            requireNotNull(call.argument<String>("volume")),
                            requireNotNull(call.argument<String>("path")))
                    }
                    "localMedia.folderForAsset" -> folderService.folderForAsset(requireNotNull(call.argument<String>("localID")))
                    "localMedia.folderCreate" -> folderService.createFolder(requireNotNull(call.argument<String>("name")),
                        call.argument<String>("volume") ?: MediaStore.VOLUME_EXTERNAL_PRIMARY)
                    else -> error("Unknown folder method")
                }
                mainHandler.post { if (!isClosed) result.success(value) }
            } catch (e: Exception) {
                mainHandler.post { if (!isClosed) result.error("local_media_folder_failed", e.message, null) }
            }
        }
    }

    private fun cancelFolderOperation(pending: PendingMutation) {
        pendingMutation = null
        pending.result.success(if (pending.transfer != null)
            mapOf("cancelled" to true, "transferred" to emptyMap<String, String>(), "failed" to emptyMap<String, String>(),
                "skipped" to emptyList<String>(), "retainedCopies" to emptyMap<String, String>())
        else mapOf("cancelled" to true, "completed" to false, "affectedIDs" to emptyList<String>(),
            "failed" to emptyMap<String, String>(), "directoryRemoved" to false, "message" to "Cancelled. No files were changed."))
    }

    private fun failFolderOperation(pending: PendingMutation, error: Exception) {
        if (isClosed || pendingMutation !== pending) return
        pendingMutation = null
        pending.result.error("local_media_folder_failed", error.message, null)
    }

    private fun requestNextFolderPermission(pending: PendingMutation) {
        if (isClosed || pendingMutation !== pending) return
        try {
            val currentActivity = requireNotNull(activity) { "App is no longer active" }
            val batch = pending.writeBatches.poll()
            if (batch != null) {
                val intent = MediaStore.createWriteRequest(currentActivity.contentResolver, batch)
                pending.launched = true
                currentActivity.startIntentSenderForResult(intent.intentSender, MEDIA_MUTATION_REQUEST_CODE, null, 0, 0, 0)
                return
            }
            executor.execute {
                try {
                    val value = pending.transfer?.let(folderService::transfer)
                        ?: folderService.mutate(requireNotNull(pending.folderMutation))
                    mainHandler.post {
                        if (!isClosed && pendingMutation === pending) {
                            pendingMutation = null
                            pending.result.success(value)
                        }
                    }
                } catch (e: Exception) { mainHandler.post { failFolderOperation(pending, e) } }
            }
        } catch (e: Exception) { failFolderOperation(pending, e) }
    }

    private fun handleAssetExists(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val localId = call.argument<String>("localID")
        if (localId == null) {
            result.error("local_media_query_failed", "Missing localID", null)
            return
        }
        executor.execute {
            try {
                val exists = queryService.assetExists(localId)
                mainHandler.post {
                    if (!isClosed) result.success(exists)
                }
            } catch (error: Exception) {
                mainHandler.post {
                    if (!isClosed) {
                        result.error("local_media_query_failed", error.message, null)
                    }
                }
            }
        }
    }

    private fun handleAssetIdentities(call: MethodCall, result: MethodChannel.Result) {
        val rawIds = call.argument<List<*>>("localIDs")
        val ids = rawIds?.mapNotNull { it as? String }
        if (ids == null || ids.size != rawIds.size) {
            result.error("local_media_invalid_args", "localIDs must be strings", null)
            return
        }
        executor.execute {
            try {
                val revisions = if (call.argument<Boolean>("revisions") == true)
                    mutableMapOf<String, Long>() else null
                val identities = queryService.assetIdentities(
                    ids,
                    includeIdentity = call.argument<Boolean>("includeIdentity") != false,
                    forSelection = call.argument<Boolean>("forSelection") == true,
                    revisions = revisions,
                )
                val response = if (revisions == null) identities else listOf(identities, revisions)
                mainHandler.post { if (!isClosed) result.success(response) }
            } catch (error: Exception) {
                mainHandler.post {
                    if (!isClosed) result.error("local_media_query_failed", error.message, null)
                }
            }
        }
    }

    private fun handleMutation(
        action: LocalMediaMutationAction,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            result.error("local_media_unsupported", null, null)
            return
        }
        val rawIds = call.argument<List<*>>("localIDs")
        val localIds = rawIds?.mapNotNull { it as? String }
        if (rawIds == null || localIds == null || localIds.size != rawIds.size) {
            result.error("local_media_invalid_args", "localIDs must be a list of strings", null)
            return
        }
        if (pendingMutation != null) {
            result.error(
                "local_media_operation_in_progress",
                "Another local media mutation is already in progress",
                null,
            )
            return
        }
        if (activity == null) {
            result.error(
                "local_media_activity_unavailable",
                "No active Activity available for media mutation",
                null,
            )
            return
        }

        val reserved = PendingMutation(result = result)
        pendingMutation = reserved

        executor.execute {
            try {
                val prepared = mutationService.prepareMutation(action, localIds)
                mainHandler.post {
                    if (isClosed || pendingMutation !== reserved) {
                        return@post
                    }
                    when (prepared) {
                        is PreparedMediaMutation.NoOp -> {
                            pendingMutation = null
                            result.success(prepared.result.toChannelMap())
                        }

                        is PreparedMediaMutation.RequiresConfirmation -> {
                            val currentActivity = activity
                            if (currentActivity == null) {
                                pendingMutation = null
                                result.error(
                                    "local_media_activity_unavailable",
                                    "No active Activity available for media mutation",
                                    null,
                                )
                                return@post
                            }
                            reserved.affectedIds = prepared.affectedIds
                            reserved.missingIds = prepared.missingIds
                            reserved.launched = true
                            try {
                                currentActivity.startIntentSenderForResult(
                                    prepared.pendingIntent.intentSender,
                                    MEDIA_MUTATION_REQUEST_CODE,
                                    null,
                                    0,
                                    0,
                                    0,
                                )
                            } catch (error: Exception) {
                                pendingMutation = null
                                result.error("local_media_mutation_failed", error.message, null)
                            }
                        }
                    }
                }
            } catch (error: Exception) {
                mainHandler.post {
                    if (isClosed || pendingMutation !== reserved) {
                        return@post
                    }
                    pendingMutation = null
                    result.error("local_media_mutation_failed", error.message, null)
                }
            }
        }
    }

    private fun failPendingMutation(
        code: String,
        message: String,
    ) {
        val pending = pendingMutation ?: return
        pendingMutation = null
        pending.result.error(code, message, null)
    }

    private fun LocalMediaMutationResult.toChannelMap(): Map<String, Any> =
        mapOf(
            "status" to when (status) {
                LocalMediaMutationStatus.COMPLETED -> "completed"
                LocalMediaMutationStatus.CANCELLED -> "cancelled"
            },
            "affectedIDs" to affectedIds,
            "missingIDs" to missingIds,
        )

    private companion object {
        const val METHOD_CHANNEL = "io.ente.photos.platform/local_media"
        const val MEDIA_MUTATION_REQUEST_CODE = 40169
        const val ORIGINAL_MEDIA_REQUEST_CODE = 40170
    }
}
