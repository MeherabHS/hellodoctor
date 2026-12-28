// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

package app.afyamkononi.patient;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.IBinder;
import android.os.Process;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;

/**
 * Tells Android that a call is running while the person looks at another app
 * (product owner, 2026-12-28). Without it, Android may silence the microphone
 * or stop the app after a short time. Shows a quiet "Call in progress"
 * notification that leads back to the call and names nobody.
 *
 * <p>Runs only from the moment a call connects until it is left
 * (lib/core/video/call_service.dart). The camera rests while the app is away,
 * so only the microphone type is used (docs/PLAY_STORE_SUBMISSION.md).
 */
public final class CallService extends Service {
    private static final String CHANNEL = "CALL_IN_PROGRESS";
    private static final int ID = 7201;

    static void register(FlutterEngine engine, Activity activity) {
        final Context app = activity.getApplicationContext();
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), "hellodoctor/call_service")
                .setMethodCallHandler((call, result) -> {
                    if (call.method.equals("start")) {
                        result.success(start(app, call.argument("title"), call.argument("text")));
                    } else if (call.method.equals("stop")) {
                        stop(app);
                        result.success(null);
                    } else {
                        result.notImplemented();
                    }
                });
        // The call lives in this engine: without it there is none to announce.
        engine.addEngineLifecycleListener(new FlutterEngine.EngineLifecycleListener() {
            @Override
            public void onPreEngineRestart() {
                stop(app);
            }

            @Override
            public void onEngineWillDestroy() {
                stop(app);
            }
        });
    }

    /**
     * Only while the app is on screen: Android refuses it otherwise, and the
     * app asks again when it is back. A plain start, not
     * startForegroundService: leaving a call at once must not crash the app.
     */
    static boolean start(Context app, String title, String text) {
        try {
            app.startService(new Intent(app, CallService.class)
                    .putExtra("title", title)
                    .putExtra("text", text));
            return true;
        } catch (RuntimeException refused) {
            return false;
        }
    }

    static void stop(Context app) {
        app.stopService(new Intent(app, CallService.class));
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        try {
            Notification notification =
                    notification(intent.getStringExtra("title"), intent.getStringExtra("text"));
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE);
            } else {
                startForeground(ID, notification);
            }
        } catch (RuntimeException refused) {
            // The call itself goes on, only without this protection.
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    private Notification notification(String title, String text) {
        Notification.Builder builder;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel =
                    new NotificationChannel(CHANNEL, title, NotificationManager.IMPORTANCE_LOW);
            channel.setShowBadge(false);
            getSystemService(NotificationManager.class).createNotificationChannel(channel);
            builder = new Notification.Builder(this, CHANNEL);
        } else {
            builder = new Notification.Builder(this).setPriority(Notification.PRIORITY_LOW);
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        }
        Intent back = getPackageManager().getLaunchIntentForPackage(getPackageName());
        return builder
                .setSmallIcon(android.R.drawable.stat_sys_phone_call)
                .setContentTitle(title)
                .setContentText(text)
                .setCategory(Notification.CATEGORY_CALL)
                .setContentIntent(
                        PendingIntent.getActivity(this, 0, back, PendingIntent.FLAG_IMMUTABLE))
                .setOngoing(true)
                .build();
    }

    /**
     * The person swiped the app away: the call ends, as it did before this
     * service existed. Android keeps an app with a running service alive, and
     * its microphone with it, so the app closes itself.
     */
    @Override
    public void onTaskRemoved(Intent rootIntent) {
        stopSelf();
        Process.killProcess(Process.myPid());
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
