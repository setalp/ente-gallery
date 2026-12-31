package io.ente.photos

import android.app.Application
import android.content.Context
import androidx.core.content.edit
import dev.fluttercommunity.workmanager.TaskDebugInfo
import dev.fluttercommunity.workmanager.TaskResult
import dev.fluttercommunity.workmanager.WorkmanagerDebug
import dev.fluttercommunity.workmanager.pigeon.TaskStatus

class EnteApplication : Application() {
  override fun onCreate() {
    super.onCreate()
    WorkmanagerDebug.setCurrent(EnteWorkmanagerDebugHandler())
    ForegroundHeartbeat.install(this)
  }

  companion object {
    const val FLUTTER_SHARED_PREFERENCES = "FlutterSharedPreferences"
  }
}

private class EnteWorkmanagerDebugHandler : WorkmanagerDebug() {
  override fun onTaskStatusUpdate(
    context: Context,
    taskInfo: TaskDebugInfo,
    status: TaskStatus,
    result: TaskResult?,
  ) {
    if (status == TaskStatus.STARTED || status == TaskStatus.RETRYING) {
      context
        .getSharedPreferences(EnteApplication.FLUTTER_SHARED_PREFERENCES, Context.MODE_PRIVATE)
        .edit { putLong("flutter.bg_task_start_${taskInfo.taskName}", taskInfo.startTime) }
    }
  }
}
