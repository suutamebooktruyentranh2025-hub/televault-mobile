package com.televault.televault

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Foreground media playback service that keeps audio decoding alive and
 * exposes a MediaSession / MediaStyle notification on the system header and
 * lock screen with Play/Pause, seek progress, artwork, and tap-to-open player.
 */
class BackgroundMediaService : Service() {
    companion object {
        const val ACTION_START = "com.televault.televault.BG_MEDIA_START"
        const val ACTION_UPDATE = "com.televault.televault.BG_MEDIA_UPDATE"
        const val ACTION_STOP = "com.televault.televault.BG_MEDIA_STOP"
        const val ACTION_TOGGLE_PLAY = "com.televault.televault.BG_MEDIA_TOGGLE_PLAY"
        const val ACTION_STOP_FROM_NOTIFICATION = "com.televault.televault.BG_MEDIA_STOP_NOTIF"

        const val EXTRA_TITLE = "title"
        const val EXTRA_PLAYING = "playing"
        const val EXTRA_POSITION_MS = "positionMs"
        const val EXTRA_DURATION_MS = "durationMs"
        const val EXTRA_OPEN_PLAYER = "com.televault.televault.OPEN_VIDEO_PLAYER"

        private const val CHANNEL_ID = "televault_bg_playback"
        private const val NOTIFICATION_ID = 42071

        @Volatile
        var pendingArtwork: ByteArray? = null

        @Volatile
        var onMediaAction: ((String) -> Unit)? = null
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var mediaSession: MediaSession? = null
    private var cachedArtworkBytes: ByteArray? = null
    private var cachedArtworkBitmap: Bitmap? = null

    private var currentTitle: String = "TeleVault"
    private var currentPlaying: Boolean = true
    private var currentPositionMs: Long = 0L
    private var currentDurationMs: Long = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                releaseAndStop()
                return START_NOT_STICKY
            }
            ACTION_STOP_FROM_NOTIFICATION -> {
                onMediaAction?.invoke("stop")
                releaseAndStop()
                return START_NOT_STICKY
            }
            ACTION_TOGGLE_PLAY -> {
                onMediaAction?.invoke("toggle")
                return START_NOT_STICKY
            }
        }

        if (intent != null) {
            intent.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }?.let {
                currentTitle = it
            }
            if (intent.hasExtra(EXTRA_PLAYING)) {
                currentPlaying = intent.getBooleanExtra(EXTRA_PLAYING, currentPlaying)
            }
            if (intent.hasExtra(EXTRA_POSITION_MS)) {
                currentPositionMs = intent.getLongExtra(EXTRA_POSITION_MS, currentPositionMs)
                    .coerceAtLeast(0L)
            }
            if (intent.hasExtra(EXTRA_DURATION_MS)) {
                currentDurationMs = intent.getLongExtra(EXTRA_DURATION_MS, currentDurationMs)
                    .coerceAtLeast(0L)
            }
        }

        ensureChannel()
        val session = ensureMediaSession()
        updateMediaSession(session)

        if (currentPlaying) {
            acquireWakeLock()
        } else {
            releaseWakeLock()
        }

        val notification = buildNotification(session)
        if (intent?.action == ACTION_UPDATE) {
            val manager = getSystemService(NotificationManager::class.java)
            manager?.notify(NOTIFICATION_ID, notification)
        } else {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        releaseMediaSession()
        releaseWakeLock()
        recycleArtwork()
        super.onDestroy()
    }

    private fun ensureMediaSession(): MediaSession {
        mediaSession?.let { return it }
        return MediaSession(this, "TeleVaultMediaSession").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    onMediaAction?.invoke("play")
                }

                override fun onPause() {
                    onMediaAction?.invoke("pause")
                }

                override fun onStop() {
                    onMediaAction?.invoke("stop")
                }

                override fun onSeekTo(pos: Long) {
                    onMediaAction?.invoke("seek:${pos.coerceAtLeast(0L)}")
                }
            })
            isActive = true
        }.also { mediaSession = it }
    }

    private fun resolveArtworkBitmap(): Bitmap? {
        val raw = pendingArtwork
        if (raw == null || raw.isEmpty()) {
            if (cachedArtworkBytes != null) {
                recycleArtwork()
            }
            return null
        }
        if (raw === cachedArtworkBytes && cachedArtworkBitmap != null && !cachedArtworkBitmap!!.isRecycled) {
            return cachedArtworkBitmap
        }
        recycleArtwork()
        return try {
            val decoded = BitmapFactory.decodeByteArray(raw, 0, raw.size)
            cachedArtworkBytes = raw
            cachedArtworkBitmap = decoded
            decoded
        } catch (_: Throwable) {
            null
        }
    }

    private fun recycleArtwork() {
        try {
            cachedArtworkBitmap?.let {
                if (!it.isRecycled) it.recycle()
            }
        } catch (_: Throwable) {
        } finally {
            cachedArtworkBitmap = null
            cachedArtworkBytes = null
        }
    }

    private fun updateMediaSession(session: MediaSession) {
        val art = resolveArtworkBitmap()
        val metadataBuilder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, currentTitle)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, "TeleVault")
            .putLong(MediaMetadata.METADATA_KEY_DURATION, currentDurationMs)
        if (art != null) {
            metadataBuilder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, art)
            metadataBuilder.putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, art)
        }
        session.setMetadata(metadataBuilder.build())

        val stateCode = if (currentPlaying) {
            PlaybackState.STATE_PLAYING
        } else {
            PlaybackState.STATE_PAUSED
        }
        val actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_STOP or
            PlaybackState.ACTION_SEEK_TO
        val playbackState = PlaybackState.Builder()
            .setActions(actions)
            .setState(stateCode, currentPositionMs, if (currentPlaying) 1.0f else 0.0f)
            .build()
        session.setPlaybackState(playbackState)
    }

    private fun buildNotification(session: MediaSession): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_OPEN_PLAYER, true)
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val toggleIntent = Intent(this, BackgroundMediaService::class.java).apply {
            action = ACTION_TOGGLE_PLAY
        }
        val togglePendingIntent = PendingIntent.getService(
            this,
            1,
            toggleIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val stopIntent = Intent(this, BackgroundMediaService::class.java).apply {
            action = ACTION_STOP_FROM_NOTIFICATION
        }
        val stopPendingIntent = PendingIntent.getService(
            this,
            2,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val playPauseIcon = if (currentPlaying) {
            android.R.drawable.ic_media_pause
        } else {
            android.R.drawable.ic_media_play
        }
        val playPauseLabel = if (currentPlaying) "Pause" else "Play"

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val mediaStyle = Notification.MediaStyle()
            .setMediaSession(session.sessionToken)
            .setShowActionsInCompactView(0)

        builder
            .setSmallIcon(applicationInfo.icon)
            .setContentTitle(currentTitle)
            .setContentText("TeleVault")
            .setStyle(mediaStyle)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(currentPlaying)
            .setShowWhen(false)
            .setContentIntent(contentIntent)
            .addAction(
                Notification.Action.Builder(playPauseIcon, playPauseLabel, togglePendingIntent)
                    .build(),
            )
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_menu_close_clear_cancel,
                    "Close",
                    stopPendingIntent,
                ).build(),
            )

        resolveArtworkBitmap()?.let { builder.setLargeIcon(it) }

        return builder.build()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Background Playback",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            setShowBadge(false)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        }
        manager.createNotificationChannel(channel)
    }

    private fun acquireWakeLock() {
        val current = wakeLock
        if (current != null && current.isHeld) return
        val pm = getSystemService(PowerManager::class.java) ?: return
        wakeLock = pm.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "TeleVault::BackgroundMediaWakeLock",
        ).apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let {
                if (it.isHeld) it.release()
            }
        } catch (_: Throwable) {
        } finally {
            wakeLock = null
        }
    }

    private fun releaseMediaSession() {
        try {
            mediaSession?.isActive = false
            mediaSession?.release()
        } catch (_: Throwable) {
        } finally {
            mediaSession = null
        }
    }

    private fun releaseAndStop() {
        releaseMediaSession()
        releaseWakeLock()
        recycleArtwork()
        pendingArtwork = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }
}
