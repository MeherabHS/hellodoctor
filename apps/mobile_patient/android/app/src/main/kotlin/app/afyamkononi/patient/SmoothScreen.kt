package app.afyamkononi.patient

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.os.Build

/**
 * Asks for the screen's fast mode (90 or 120 pictures a second). Many phones
 * keep an app that does not ask at 60. Android still decides: battery saver
 * and the phone's own screen setting come first.
 */
object SmoothScreen {
    /** Above this the eye gains little and every frame has less time. */
    private const val MOST = 121f

    fun request(activity: Activity) {
        try {
            // Weak phones hold a steady 60 better than an uneven 90 or 120.
            val manager = activity.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            val memory = ActivityManager.MemoryInfo()
            manager.getMemoryInfo(memory)
            if (manager.isLowRamDevice || memory.totalMem < 3L * 1024 * 1024 * 1024) return
            @Suppress("DEPRECATION")
            val display = (if (Build.VERSION.SDK_INT >= 30) activity.display
                else activity.windowManager.defaultDisplay) ?: return
            val now = display.mode
            // Only rates the screen has at the resolution it is using now.
            val best = display.supportedModes
                .filter {
                    it.physicalWidth == now.physicalWidth &&
                        it.physicalHeight == now.physicalHeight && it.refreshRate <= MOST
                }
                .maxOfOrNull { it.refreshRate } ?: return
            if (best < 61f) return
            val window = activity.window
            window.attributes = window.attributes.apply { preferredRefreshRate = best }
        } catch (_: Exception) {
            // The phone keeps its own choice.
        }
    }
}
