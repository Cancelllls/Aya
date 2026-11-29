package com.quran.aya

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Build
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.media.VolumeProviderCompat
import android.util.Log

class AdhanBroadcastReceiver : BroadcastReceiver(), SensorEventListener {

    @SuppressLint("MissingPermission")
    override fun onReceive(context: Context, intent: Intent) {
        val alarmId = intent.getIntExtra("ALARM_ID", 0)
        val mp3ResName = intent.getStringExtra("MP3_RES_NAME") ?: ""
        val rawPrayerName = intent.getStringExtra("PRAYER_NAME") ?: "Prayer"
        val enableVibration = intent.getBooleanExtra("ENABLE_VIBRATION", true)
        val scheduledTimestamp = intent.getLongExtra("SCHEDULED_TIMESTAMP", 0L)
        val maxDurationMs = intent.getIntExtra("MAX_DURATION_MS", 0)

        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val notifLang = prefs.getString("flutter.notification_lang", "follow_app") ?: "follow_app"
        val isAr = when (notifLang) {
            "ar" -> true
            "en" -> false
            else -> if (prefs.contains("flutter.lang_code")) {
                prefs.getString("flutter.lang_code", "ar") == "ar"
            } else {
                prefs.getBoolean("flutter.widget_is_arabic", true)
            }
        }

        val pKey = when {
            rawPrayerName.contains("fajr", ignoreCase = true) || rawPrayerName.contains("فجر") -> "fajr"
            rawPrayerName.contains("dhuhr", ignoreCase = true) || rawPrayerName.contains("ظهر") -> "dhuhr"
            rawPrayerName.contains("asr", ignoreCase = true) || rawPrayerName.contains("عصر") -> "asr"
            rawPrayerName.contains("maghrib", ignoreCase = true) || rawPrayerName.contains("مغرب") -> "maghrib"
            rawPrayerName.contains("isha", ignoreCase = true) || rawPrayerName.contains("عشاء") -> "isha"
            else -> rawPrayerName.lowercase().trim()
        }

        val prayerName = when (pKey) {
            "fajr" -> if (isAr) "الفجر" else "Fajr"
            "dhuhr" -> if (isAr) "الظهر" else "Dhuhr"
            "asr" -> if (isAr) "العصر" else "Asr"
            "maghrib" -> if (isAr) "المغرب" else "Maghrib"
            "isha" -> if (isAr) "العشاء" else "Isha"
            else -> rawPrayerName
        }

        // ── Check live user preferences (strictly respect vibration/silent mode) ──
        val storedPrayerMode = prefs.getString("flutter.adhan_mode_$pKey", null)
            ?: prefs.getString("flutter.adhan_alert_mode", null)

        val isSoundWanted = when (storedPrayerMode) {
            "vibrate", "silent", "off" -> false
            else -> mp3ResName.isNotEmpty() &&
                mp3ResName != "none" &&
                mp3ResName != "silent" &&
                mp3ResName != "vibrate" &&
                mp3ResName != "off"
        }

        val isVibrationWanted = when (storedPrayerMode) {
            "silent", "off" -> false
            else -> enableVibration
        }

        val channelId = "adhan_alert_v5"
        val notifManager = NotificationManagerCompat.from(context)

        // Ensure notification channel exists before Missed Prayer check or main notification
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId, "Adhan Alert",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Adhan playback notification"
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            }
            notifManager.createNotificationChannel(channel)
        }

        // ── Missed Prayer Check (If delayed by >5 minutes in deep sleep) ─────
        val now = System.currentTimeMillis()
        if (scheduledTimestamp > 0 && now - scheduledTimestamp > 5 * 60 * 1000) {
            val iconRes = context.resources.getIdentifier("ic_notification", "drawable", context.packageName)
            val missedTitle = if (isAr) "⚠️ فاتك وقت صلاة $prayerName" else "⚠️ Missed $prayerName prayer time"
            val missedText = if (isAr) "تأخر التنبيه بسبب وضع توفير الطاقة" else "Alert delayed due to battery saver"
            val missedNotif = NotificationCompat.Builder(context, channelId)
                .setSmallIcon(if (iconRes != 0) iconRes else android.R.drawable.ic_popup_reminder)
                .setContentTitle(missedTitle)
                .setContentText(missedText)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setAutoCancel(true)
                .build()
            notifManager.notify(alarmId + 8000, missedNotif)
            return
        }

        val powerManager = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        val wakeLock = powerManager.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
            "Aya:AdhanWakeLock"
        )
        wakeLock.acquire(10 * 60 * 1000L)

        val tapIntent = context.packageManager
            .getLaunchIntentForPackage(context.packageName)
            ?.apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP) }
        val tapPending = if (tapIntent != null) PendingIntent.getActivity(
            context, alarmId + 10000, tapIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        ) else null

        val iconRes = context.resources.getIdentifier(
            "ic_notification", "drawable", context.packageName
        )

        val fullScreenIntent = Intent(context, AdhanLockscreenActivity::class.java).apply {
            putExtra("PRAYER_NAME", prayerName)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val fullScreenPending = PendingIntent.getActivity(
            context, alarmId + 30000, fullScreenIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notifTitle = if (isAr) "حان الآن موعد أذان $prayerName" else "It is now time for $prayerName Adhan"
        val notifText = if (isAr) "اضغط لفتح التطبيق" else "Tap to open Aya app"

        val notif = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(if (iconRes != 0) iconRes else android.R.drawable.ic_popup_reminder)
            .setContentTitle(notifTitle)
            .setContentText(notifText)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setFullScreenIntent(fullScreenPending, true)
            .setOngoing(true)
            .setAutoCancel(false)
            .setContentIntent(tapPending)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .extend(NotificationCompat.WearableExtender())
            .build()

        notifManager.notify(alarmId, notif)

        try {
            context.startActivity(fullScreenIntent)
        } catch (_: Exception) {}

        // ── Vibration ─────────────────────
        if (isVibrationWanted) {
            try {
                val vibrator = context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
                if (vibrator.hasVibrator()) {
                    val isFajr = pKey == "fajr"
                    val pattern = if (isFajr)
                        longArrayOf(0, 1000, 300, 1000, 300, 1000, 300, 500, 200, 500)
                    else
                        longArrayOf(0, 1000, 500, 1000, 500, 500)

                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        vibrator.vibrate(
                            VibrationEffect.createWaveform(pattern, -1),
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_ALARM)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                                .build()
                        )
                    } else {
                        @Suppress("DEPRECATION")
                        vibrator.vibrate(pattern, -1)
                    }
                }
            } catch (_: Exception) {}
        }

        // ── Update Widgets immediately so countdown switches to next prayer ─────
        WidgetUtils.updateAllWidgets(context)

        var sensorManager: SensorManager? = null
        var postActionsDone = false

        fun triggerPostAdhanActions() {
            if (postActionsDone) return
            postActionsDone = true
            // 1. Silent Post-Adhan Dua Notification (Purely silent, LOW importance, does NOT grab audio focus)
            val duaEnabled = prefs.getBoolean("flutter.post_adhan_dua", true)
            if (duaEnabled) {
                val duaChannelId = "dua_silent_channel_v2"
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    val duaChannel = NotificationChannel(
                        duaChannelId, "Dua Notification",
                        NotificationManager.IMPORTANCE_LOW
                    ).apply {
                        setSound(null, null)
                        enableVibration(false)
                        setShowBadge(false)
                    }
                    notifManager.createNotificationChannel(duaChannel)
                }

                val duaTitle = if (isAr) "دعاء بعد الأذان" else "Dua After Adhan"
                val duaText = if (isAr)
                    "اللهم رب هذه الدعوة التامة والصلاة القائمة آت محمداً الوسيلة والفضيلة وابعثه مقاماً محموداً الذي وعدته، رضيت بالله رباً وبالإسلام ديناً وبمحمد صلى الله عليه وسلم نبياً ورسولاً."
                else
                    "O Allah, Lord of this perfect call and established prayer, grant Muhammad the intercession and favor, and raise him to the praised station You promised him."

                val duaNotif = NotificationCompat.Builder(context, duaChannelId)
                    .setSmallIcon(if (iconRes != 0) iconRes else android.R.drawable.ic_popup_reminder)
                    .setContentTitle(duaTitle)
                    .setContentText(duaText)
                    .setStyle(NotificationCompat.BigTextStyle().bigText(duaText))
                    .setPriority(NotificationCompat.PRIORITY_LOW)
                    .setSound(null)
                    .setVibrate(null)
                    .setAutoCancel(true)
                    .setTimeoutAfter(120_000)
                    .build()
                notifManager.notify(alarmId + 9000, duaNotif)
            }

            // 2. Auto-DND Trigger
            val dndEnabled = prefs.getBoolean("flutter.auto_dnd_enabled", false)
            val dndMinutes = if (prefs.contains("flutter.auto_dnd_duration")) {
                prefs.getInt("flutter.auto_dnd_duration", 20)
            } else {
                prefs.getInt("flutter.auto_dnd_minutes", 20)
            }
            if (dndEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                if (nm.isNotificationPolicyAccessGranted) {
                    val currentFilter = nm.currentInterruptionFilter
                    if (currentFilter != NotificationManager.INTERRUPTION_FILTER_PRIORITY) {
                        prefs.edit().putInt("flutter.prev_interruption_filter", currentFilter).apply()
                        nm.setInterruptionFilter(NotificationManager.INTERRUPTION_FILTER_PRIORITY)
                    }

                    val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as android.app.AlarmManager
                    val restoreIntent = Intent(context, DndRestoreReceiver::class.java)
                    val restorePending = PendingIntent.getBroadcast(
                        context, 6000, restoreIntent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                    )
                    alarmManager.setExactAndAllowWhileIdle(
                        android.app.AlarmManager.RTC_WAKEUP,
                        System.currentTimeMillis() + dndMinutes * 60_000L,
                        restorePending
                    )
                }
            }

            // Update Widgets after prayer trigger
            WidgetUtils.updateAllWidgets(context)
        }

        // If vibration only / silent / no sound requested, skip MediaPlayer completely!
        if (!isSoundWanted) {
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                if (wakeLock.isHeld) wakeLock.release()
                triggerPostAdhanActions()
            }, 5000L)
            return
        }

        // ── Accelerometer (flip-face-down stop, gated by athan_stop_gesture) ──
        val stopGesture = prefs.getString("flutter.athan_stop_gesture", "both") ?: "both"
        val allowFlipStop = stopGesture == "both" || stopGesture == "flip_only"
        val allowVolumeStop = stopGesture == "both" || stopGesture == "volume_only"

        Companion.alarmStartTime = System.currentTimeMillis()
        Companion.lastZ = 0f
        if (allowFlipStop) {
            try {
                val sm = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
                sensorManager = sm
                val accelerometer = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
                sm.registerListener(this, accelerometer, SensorManager.SENSOR_DELAY_NORMAL)
            } catch (_: Exception) {}
        }

        // ── MediaPlayer Reciter Selection ─────────────────────────────
        // Match Fajr-specific resource names before general substrings (e.g., "meshary").
        val mappedResName = if (storedPrayerMode == "beep") {
            "prayer_reminder_call"
        } else {
            when {
                mp3ResName.contains("fajr_meshary") -> "adhan_fajr_meshary_al_fasy_kuwait"
                mp3ResName.contains("fajr_abdelbasset") -> "adhan_fajr_abdelbasset_abdessamad_egypte"
                mp3ResName.contains("fajr_manssour") -> "adhan_fajr_manssour_el_zahrani"
                mp3ResName.contains("fajr_al_haram") || mp3ResName == "madinah" -> "adhan_fajr_al_haram_el_madani_saoudia"
                mp3ResName.contains("haddiwi") || mp3ResName == "nurdin" -> "adhan_fajr_nurdin_al_haddiwi_fajr_morocco"
                mp3ResName.contains("meshary") || mp3ResName == "mishary" -> "adhan_meshary_al_fasy_kuwait"
                mp3ResName.contains("abdelbasset") || mp3ResName == "abdul_basit" -> "adhan_abdelbasset_abdessamad_egypte"
                mp3ResName.contains("zahrani") || mp3ResName == "manssour" -> "adhan_manssour_el_zahrani"
                mp3ResName.contains("quds") || mp3ResName == "maghriby" -> "adhan_nurdin_hamza_al_maghriby_quds"
                mp3ResName.contains("kazabri") -> "adhan_omar_al_kazabri_morocco"
                mp3ResName.contains("riad") -> "adhan_riad_al_djazairi_algeria"
                mp3ResName.contains("nakshabandi") -> "adhan_sayed_al_nakshabandi_egypte"
                else -> mp3ResName.replace(".mp3", "")
            }
        }

        var resId = context.resources.getIdentifier(mappedResName, "raw", context.packageName)
        if (resId == 0) {
            resId = context.resources.getIdentifier("adhan_meshary_al_fasy_kuwait", "raw", context.packageName)
        }

        if (resId == 0) {
            if (wakeLock.isHeld) wakeLock.release()
            triggerPostAdhanActions()
            return
        }

        var player: MediaPlayer? = null
        var mediaSession: MediaSessionCompat? = null
        var isStopped = false

        fun stop() {
            if (isStopped) return
            isStopped = true
            Companion.activeStop = null
            if (Companion.activeAlarmId == alarmId) {
                Companion.activeAlarmId = null
            }

            try {
                sensorManager?.unregisterListener(this)
            } catch (_: Exception) {}

            try {
                if (player != null && player!!.isPlaying) {
                    player!!.stop()
                }
                player?.release()
                player = null
            } catch (_: Exception) {}

            try {
                mediaSession?.isActive = false
                mediaSession?.release()
                mediaSession = null
            } catch (_: Exception) {}

            notifManager.cancel(alarmId)
            if (wakeLock.isHeld) wakeLock.release()
            triggerPostAdhanActions()
        }

        // ── MediaSessionCompat for volume-key stop ──────────────────
        if (allowVolumeStop) {
            mediaSession = MediaSessionCompat(context, "AyaAdhan")
            mediaSession?.setPlaybackState(
                PlaybackStateCompat.Builder()
                    .setState(PlaybackStateCompat.STATE_PLAYING, 0, 0f)
                    .build()
            )
            val volumeProvider = object : VolumeProviderCompat(
                VolumeProviderCompat.VOLUME_CONTROL_RELATIVE, 100, 50
            ) {
                override fun onAdjustVolume(direction: Int) {
                    stop()
                }
            }
            mediaSession?.setPlaybackToRemote(volumeProvider)
            mediaSession?.isActive = true
        }

        // ── MediaPlayer ─────────────────────────────────────────────
        try {
            val mp = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .setLegacyStreamType(AudioManager.STREAM_ALARM)
                        .build()
                )
                val afd = context.resources.openRawResourceFd(resId)
                if (afd != null) {
                    setDataSource(afd.fileDescriptor, afd.startOffset, afd.length)
                    afd.close()
                    prepare()
                }
            }
            player = mp
        } catch (e: Exception) {
            Log.e("AdhanBroadcastReceiver", "Error creating MediaPlayer: ${e.message}", e)
            if (wakeLock.isHeld) wakeLock.release()
            return
        }

        Companion.activeAlarmId = alarmId
        Companion.activeStop = ::stop

        player?.setOnCompletionListener {
            stop()
        }
        player?.setOnErrorListener { mp, _, _ ->
            stop()
            true
        }

        // ── Volume Ramp-Up (20% -> 100% over 5 seconds) ───────────────
        val rampUpEnabled = prefs.getBoolean("flutter.volume_ramp_up", true)
        if (rampUpEnabled) {
            player?.setVolume(0.2f, 0.2f)
            val handler = android.os.Handler(android.os.Looper.getMainLooper())
            val steps = 8
            val interval = 5000L / steps
            for (i in 1..steps) {
                handler.postDelayed({
                    try {
                        val p = player
                        if (p != null && p.isPlaying) {
                            val vol = 0.2f + (0.8f * i / steps)
                            p.setVolume(vol, vol)
                        }
                    } catch (_: Exception) {}
                }, interval * i)
            }
        }

        // ── Takbeer-only / Beep max duration handling ────────────────────
        val effectiveMaxDurationMs = when {
            maxDurationMs > 0 -> maxDurationMs
            storedPrayerMode == "takbeer_only" -> 15_000
            storedPrayerMode == "beep" -> 8_000
            else -> 0
        }
        if (effectiveMaxDurationMs > 0) {
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                stop()
            }, effectiveMaxDurationMs.toLong())
        }

        player?.start()
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (event == null) return
        // Ignore events in the first 2.5 seconds to prevent accidental stop from resting position
        if (System.currentTimeMillis() - Companion.alarmStartTime < 2500L) {
            Companion.lastZ = event.values[2]
            return
        }
        if (event.sensor.type == Sensor.TYPE_ACCELEROMETER) {
            val z = event.values[2]
            // Require transition from upright/face-up (lastZ >= 0) to face-down (z < -8.5f)
            if (z < -8.5f && Companion.lastZ >= 0f) {
                Companion.activeStop?.invoke()
            }
            Companion.lastZ = z
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    companion object {
        var activeStop: (() -> Unit)? = null
        var activeAlarmId: Int? = null
        var lastZ: Float = 0f
        var alarmStartTime: Long = 0L

        fun stop(context: Context? = null) {
            val idToCancel = activeAlarmId
            activeStop?.invoke()
            activeStop = null
            activeAlarmId = null
            if (idToCancel != null && context != null) {
                try {
                    NotificationManagerCompat.from(context).cancel(idToCancel)
                } catch (_: Exception) {}
            }
        }
    }
}
