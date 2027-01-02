package com.televault.televault

import android.Manifest
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.media.AudioManager
import android.media.MediaDataSource
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.LinkedHashMap
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

class MainActivity : FlutterFragmentActivity() {
    private val thumbExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var ytDlpPlatform: YtDlpPlatform? = null
    private var bgPlaybackChannel: MethodChannel? = null
    private var requestedNotificationPermission = false

    private fun isAndroidTvMode(): Boolean {
        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        if (uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) {
            return true
        }
        return packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        TvencPlatform(this, flutterEngine.dartExecutor.binaryMessenger)
        ytDlpPlatform = YtDlpPlatform(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.televault.televault/device_mode",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isAndroidTv" -> result.success(isAndroidTvMode())
                "setSecureScreen" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    mainHandler.post {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.televault.televault/video_thumbnail",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "extractThumbnail" -> {
                    val uri = call.argument<String>("uri")
                    val maxSide = (call.argument<Int>("maxSide") ?: 384).coerceIn(64, 1024)
                    if (uri.isNullOrBlank()) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    thumbExecutor.execute {
                        val bytes = extractThumbnailBytes(uri, maxSide)
                        mainHandler.post { result.success(bytes) }
                    }
                }
                else -> result.notImplemented()
            }
        }
        bgPlaybackChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.televault.televault/background_playback",
        ).also { channel ->
            BackgroundMediaService.onMediaAction = { action ->
                mainHandler.post {
                    channel.invokeMethod("mediaAction", mapOf("action" to action))
                }
            }
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "start", "update" -> {
                        if (isAndroidTvMode()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val isStart = call.method == "start"
                        if (isStart &&
                            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                            !requestedNotificationPermission &&
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            requestedNotificationPermission = true
                            requestPermissions(
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                42072,
                            )
                        }
                        val title = call.argument<String>("title") ?: "TeleVault"
                        val playing = call.argument<Boolean>("playing") ?: true
                        val positionMs = (call.argument<Number>("positionMs") ?: 0L).toLong()
                        val durationMs = (call.argument<Number>("durationMs") ?: 0L).toLong()
                        val artwork = call.argument<ByteArray>("artwork")
                        if (artwork != null && artwork.isNotEmpty()) {
                            BackgroundMediaService.pendingArtwork = artwork
                        }
                        val intent = Intent(applicationContext, BackgroundMediaService::class.java).apply {
                            action = if (isStart) {
                                BackgroundMediaService.ACTION_START
                            } else {
                                BackgroundMediaService.ACTION_UPDATE
                            }
                            putExtra(BackgroundMediaService.EXTRA_TITLE, title)
                            putExtra(BackgroundMediaService.EXTRA_PLAYING, playing)
                            putExtra(BackgroundMediaService.EXTRA_POSITION_MS, positionMs)
                            putExtra(BackgroundMediaService.EXTRA_DURATION_MS, durationMs)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && isStart) {
                            applicationContext.startForegroundService(intent)
                        } else {
                            applicationContext.startService(intent)
                        }
                        result.success(null)
                    }
                    "stop" -> {
                        BackgroundMediaService.pendingArtwork = null
                        val intent = Intent(applicationContext, BackgroundMediaService::class.java).apply {
                            action = BackgroundMediaService.ACTION_STOP
                        }
                        applicationContext.stopService(intent)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.televault.televault/device_media_controls",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getVolume" -> {
                    val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                    if (am == null) {
                        result.success(null)
                    } else {
                        val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        val cur = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                        result.success(if (max > 0) cur.toDouble() / max.toDouble() else 0.0)
                    }
                }
                "setVolume" -> {
                    val raw = (call.argument<Number>("volume")?.toDouble() ?: 0.0).coerceIn(0.0, 1.0)
                    val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                    if (am != null) {
                        val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        val target = (raw * max).roundToInt().coerceIn(0, max)
                        am.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                    }
                    result.success(null)
                }
                "getBrightness" -> {
                    val attr = window.attributes.screenBrightness
                    if (attr >= 0f) {
                        result.success(attr.toDouble().coerceIn(0.01, 1.0))
                    } else {
                        val sys = try {
                            Settings.System.getInt(
                                contentResolver,
                                Settings.System.SCREEN_BRIGHTNESS,
                                128,
                            )
                        } catch (_: Throwable) {
                            128
                        }
                        result.success((sys / 255.0).coerceIn(0.01, 1.0))
                    }
                }
                "setBrightness" -> {
                    val raw = (call.argument<Number>("brightness")?.toDouble() ?: 1.0)
                        .toFloat()
                        .coerceIn(0.01f, 1.0f)
                    window.attributes = window.attributes.apply {
                        screenBrightness = raw
                    }
                    result.success(null)
                }
                "resetBrightness" -> {
                    window.attributes = window.attributes.apply {
                        screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (isAndroidTvMode()) return
        if (intent.getBooleanExtra(BackgroundMediaService.EXTRA_OPEN_PLAYER, false)) {
            mainHandler.post {
                bgPlaybackChannel?.invokeMethod("openPlayer", null)
            }
        }
    }

    override fun onDestroy() {
        BackgroundMediaService.onMediaAction = null
        bgPlaybackChannel?.setMethodCallHandler(null)
        bgPlaybackChannel = null
        ytDlpPlatform?.dispose()
        ytDlpPlatform = null
        thumbExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun isMostlyBlack(bitmap: Bitmap): Boolean {
        val w = bitmap.width
        val h = bitmap.height
        if (w <= 0 || h <= 0) return true
        val sampleCols = min(16, w)
        val sampleRows = min(16, h)
        var opaqueCount = 0
        var lumaSum = 0.0
        var brightCount = 0
        for (ry in 0 until sampleRows) {
            val y = ((ry + 0.5) * h / sampleRows).toInt().coerceIn(0, h - 1)
            for (rx in 0 until sampleCols) {
                val x = ((rx + 0.5) * w / sampleCols).toInt().coerceIn(0, w - 1)
                val px = bitmap.getPixel(x, y)
                val a = (px ushr 24) and 0xFF
                if (a == 0) continue
                val r = (px ushr 16) and 0xFF
                val g = (px ushr 8) and 0xFF
                val b = px and 0xFF
                val luma = 0.299 * r + 0.587 * g + 0.114 * b
                opaqueCount++
                lumaSum += luma
                if (luma > 24.0) brightCount++
            }
        }
        if (opaqueCount == 0) return false
        val meanLuma = lumaSum / opaqueCount
        val brightRatio = brightCount.toDouble() / opaqueCount
        return meanLuma < 16.0 && brightRatio < 0.05
    }

    private fun extractThumbnailBytes(uriString: String, maxSide: Int): ByteArray? {
        val retriever = MediaMetadataRetriever()
        var dataSource: LoopbackRangeMediaDataSource? = null
        var frame: Bitmap? = null
        var fallbackFrame: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            when {
                uriString.startsWith("file://") -> {
                    val path = Uri.parse(uriString).path ?: return null
                    retriever.setDataSource(path)
                }
                uriString.startsWith("http://127.0.0.1:") ||
                    uriString.startsWith("http://localhost:") -> {
                    dataSource = LoopbackRangeMediaDataSource(uriString)
                    retriever.setDataSource(dataSource)
                }
                else -> {
                    retriever.setDataSource(uriString)
                }
            }

            val durationMs = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION,
            )?.toLongOrNull() ?: 0L
            val durationUs = durationMs * 1000L
            val maxUs = if (durationUs > 0L) durationUs - 1L else 0L
            val rawCandidates = if (durationUs > 0L) {
                listOf(
                    min(durationUs / 6L, 5_000_000L),
                    durationUs / 3L,
                    durationUs / 2L,
                    1_000_000L,
                    0L,
                )
            } else {
                listOf(3_000_000L, 8_000_000L, 1_000_000L, 0L)
            }
            val candidates = rawCandidates
                .map { if (maxUs > 0L) it.coerceIn(0L, maxUs) else max(0L, it) }
                .distinct()

            for (timeUs in candidates) {
                val candidate = try {
                    retriever.getFrameAtTime(
                        timeUs,
                        MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                    )
                } catch (_: Throwable) {
                    null
                } ?: continue
                if (!isMostlyBlack(candidate)) {
                    frame = candidate
                    break
                }
                if (fallbackFrame == null) {
                    fallbackFrame = candidate
                } else if (candidate !== fallbackFrame) {
                    candidate.recycle()
                }
            }

            if (frame == null && durationUs > 2_000_000L) {
                val exactUs = min(durationUs / 3L, 10_000_000L).coerceIn(0L, maxUs)
                val exact = try {
                    retriever.getFrameAtTime(
                        exactUs,
                        MediaMetadataRetriever.OPTION_CLOSEST,
                    )
                } catch (_: Throwable) {
                    null
                }
                if (exact != null) {
                    if (!isMostlyBlack(exact) || fallbackFrame == null) {
                        frame = exact
                    } else {
                        exact.recycle()
                    }
                }
            }

            val raw = frame ?: fallbackFrame ?: retriever.frameAtTime ?: return null
            if (frame == null) frame = raw
            val largest = max(raw.width, raw.height)
            val target = if (largest > maxSide && largest > 0) {
                val ratio = maxSide.toFloat() / largest.toFloat()
                val w = (raw.width * ratio).roundToInt().coerceAtLeast(1)
                val h = (raw.height * ratio).roundToInt().coerceAtLeast(1)
                Bitmap.createScaledBitmap(raw, w, h, true).also { scaled = it }
            } else {
                raw
            }

            val out = ByteArrayOutputStream()
            val ok = target.compress(Bitmap.CompressFormat.JPEG, 82, out)
            if (!ok) null else out.toByteArray()
        } catch (_: Throwable) {
            null
        } finally {
            try {
                if (scaled != null && scaled !== frame && scaled !== fallbackFrame) {
                    scaled?.recycle()
                }
                if (fallbackFrame != null && fallbackFrame !== frame) {
                    fallbackFrame?.recycle()
                }
                frame?.recycle()
            } catch (_: Throwable) {
            }
            try {
                retriever.release()
            } catch (_: Throwable) {
            }
            try {
                dataSource?.close()
            } catch (_: Throwable) {
            }
        }
    }
}

/**
 * Streams byte ranges from the app's loopback HTTP `TVENC1` decryption proxy
 * (`127.0.0.1`) directly in-process via [MediaDataSource] so Android's isolated
 * `mediaextractor` process never needs direct socket permissions to `127.0.0.1`,
 * and zero plaintext ever touches disk.
 */
private class LoopbackRangeMediaDataSource(
    private val streamUrl: String,
) : MediaDataSource() {
    companion object {
        private const val BLOCK_SIZE = 256 * 1024
        private const val MAX_BLOCKS = 6
    }

    private val lock = Any()
    private var closed = false
    private var totalSize: Long = -1L

    private val blockCache = object : LinkedHashMap<Long, ByteArray>(MAX_BLOCKS + 1, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Long, ByteArray>?): Boolean {
            if (size > MAX_BLOCKS) {
                eldest?.value?.fill(0)
                return true
            }
            return false
        }
    }

    private fun ensureSizeLoaded(): Long {
        if (totalSize >= 0L) return totalSize
        val conn = (URL(streamUrl).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 4000
            readTimeout = 4000
            setRequestProperty("Range", "bytes=0-0")
        }
        try {
            val code = conn.responseCode
            if (code == HttpURLConnection.HTTP_PARTIAL) {
                val contentRange = conn.getHeaderField("Content-Range") ?: ""
                val slash = contentRange.lastIndexOf('/')
                if (slash >= 0 && slash + 1 < contentRange.length) {
                    val parsed = contentRange.substring(slash + 1).trim().toLongOrNull()
                    if (parsed != null && parsed >= 0L) {
                        totalSize = parsed
                        return totalSize
                    }
                }
            }
            if (code in 200..299) {
                val len = conn.contentLengthLong
                if (len >= 0L) {
                    totalSize = len
                    return totalSize
                }
            }
        } finally {
            try {
                conn.inputStream?.close()
            } catch (_: Throwable) {
            }
            conn.disconnect()
        }
        return -1L
    }

    private fun fetchBlock(blockIndex: Long, fileSize: Long): ByteArray? {
        blockCache[blockIndex]?.let { return it }
        val start = blockIndex * BLOCK_SIZE
        if (fileSize >= 0L && start >= fileSize) return ByteArray(0)
        val endInclusive = if (fileSize > 0L) {
            min(start + BLOCK_SIZE - 1L, fileSize - 1L)
        } else {
            start + BLOCK_SIZE - 1L
        }
        val conn = (URL(streamUrl).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 4000
            readTimeout = 4000
            setRequestProperty("Range", "bytes=$start-$endInclusive")
        }
        return try {
            val code = conn.responseCode
            if (code != HttpURLConnection.HTTP_PARTIAL && code != HttpURLConnection.HTTP_OK) {
                return null
            }
            val data = conn.inputStream.use { it.readBytes() }
            blockCache[blockIndex] = data
            data
        } catch (_: Throwable) {
            null
        } finally {
            conn.disconnect()
        }
    }

    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        if (position < 0L) return -1
        synchronized(lock) {
            if (closed) return -1
            val fileSize = ensureSizeLoaded()
            if (fileSize >= 0L && position >= fileSize) return -1

            val maxToRead = if (fileSize >= 0L) {
                min(size.toLong(), fileSize - position).toInt()
            } else {
                size
            }

            var copied = 0
            while (copied < maxToRead) {
                val curPos = position + copied
                val blockIdx = curPos / BLOCK_SIZE
                val inBlockOffset = (curPos % BLOCK_SIZE).toInt()
                val block = fetchBlock(blockIdx, fileSize) ?: break
                if (inBlockOffset >= block.size) break
                val chunk = min(maxToRead - copied, block.size - inBlockOffset)
                System.arraycopy(block, inBlockOffset, buffer, offset + copied, chunk)
                copied += chunk
                if (block.size < BLOCK_SIZE) break
            }
            return if (copied == 0) -1 else copied
        }
    }

    override fun getSize(): Long {
        synchronized(lock) {
            if (closed) return -1L
            return ensureSizeLoaded()
        }
    }

    override fun close() {
        synchronized(lock) {
            closed = true
            for (bytes in blockCache.values) {
                bytes.fill(0)
            }
            blockCache.clear()
        }
    }
}
