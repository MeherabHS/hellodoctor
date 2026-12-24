package app.afyamkononi.patient

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** See lib/core/device/device_settings.dart. */
object DeviceSettings {
    /** Android's own name for its colour correction page; not every phone has it. */
    private const val COLOUR_CORRECTION = "com.android.settings.ACCESSIBILITY_COLOR_SPACE_SETTINGS"

    fun register(engine: FlutterEngine, activity: Activity) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "hellodoctor/device_settings")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "lowMemory" -> result.success(lowMemory(activity))
                    "openAccessibility" ->
                        result.success(openAccessibility(activity, call.argument<Boolean>("colours") == true))
                    else -> result.notImplemented()
                }
            }
    }

    private fun lowMemory(activity: Activity): Boolean = try {
        val manager = activity.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memory = ActivityManager.MemoryInfo()
        manager.getMemoryInfo(memory)
        manager.isLowRamDevice || memory.totalMem < 3L * 1024 * 1024 * 1024
    } catch (_: Exception) {
        false
    }

    private fun openAccessibility(activity: Activity, colours: Boolean): Boolean {
        val pages = listOfNotNull(
            if (colours) COLOUR_CORRECTION else null,
            Settings.ACTION_ACCESSIBILITY_SETTINGS,
            Settings.ACTION_SETTINGS,
        )
        return pages.any { page ->
            try {
                activity.startActivity(Intent(page))
                true
            } catch (_: Exception) {
                false
            }
        }
    }
}
