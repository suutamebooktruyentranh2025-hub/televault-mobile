package com.televault.televault

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URI
import java.util.concurrent.CancellationException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class YtDlpPlatform(
    private val appContext: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val METHOD_CHANNEL = "com.televault.televault/yt_dlp"
        private const val PROGRESS_CHANNEL = "com.televault.televault/yt_dlp_progress"
        private val VIDEO_ID_REGEX = Regex("^[A-Za-z0-9_-]{6,20}$")
    }

    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val progressChannel = EventChannel(messenger, PROGRESS_CHANNEL)
    private val executor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val initialized = AtomicBoolean(false)
    private val autoUpdated = AtomicBoolean(false)
    private val initLock = Any()
    private val cancelledIds = ConcurrentHashMap.newKeySet<String>()
    private val activeProcessIds = ConcurrentHashMap.newKeySet<String>()

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    init {
        methodChannel.setMethodCallHandler(this)
        progressChannel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun ensureInitialized() {
        if (initialized.get()) return
        synchronized(initLock) {
            if (initialized.get()) return
            YoutubeDL.getInstance().init(appContext)
            FFmpeg.getInstance().init(appContext)
            initialized.set(true)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "update" -> runAsync(result) {
                ensureInitialized()
                val status = YoutubeDL.getInstance().updateYoutubeDL(
                    appContext,
                    YoutubeDL.UpdateChannel.NIGHTLY,
                )
                val statusName = when (status) {
                    YoutubeDL.UpdateStatus.DONE -> "done"
                    YoutubeDL.UpdateStatus.ALREADY_UP_TO_DATE -> "up_to_date"
                    else -> "unknown"
                }
                val version = YoutubeDL.getInstance().version(appContext) ?: "unknown"
                mapOf("status" to statusName, "version" to version)
            }
            "inspect" -> {
                val url = call.argument<String>("url")?.trim().orEmpty()
                if (!isAllowedHttpUrl(url)) {
                    result.error("invalid_url", "URL must start with http:// or https://", null)
                    return
                }
                runAsync(result) {
                    ensureInitialized()
                    val request = YoutubeDLRequest(url).apply {
                        addOption("--flat-playlist")
                        addOption("--dump-single-json")
                        addOption("--no-warnings")
                        addOption("--no-color")
                    }
                    val response = YoutubeDL.getInstance().execute(request)
                    response.out
                }
            }
            "download" -> {
                val videoId = call.argument<String>("videoId")?.trim().orEmpty()
                val preferredHeight = (call.argument<Int>("preferredHeight") ?: 1080)
                    .coerceIn(144, 2160)
                val outputPath = call.argument<String>("outputPath")?.trim().orEmpty()
                val processId = call.argument<String>("processId")?.trim().orEmpty()
                if (!VIDEO_ID_REGEX.matches(videoId)) {
                    result.error("invalid_video_id", "Invalid YouTube video ID", null)
                    return
                }
                if (outputPath.isEmpty() || processId.isEmpty()) {
                    result.error("invalid_args", "outputPath and processId are required", null)
                    return
                }
                runAsync(result) {
                    try {
                        ensureInitialized()
                        if (cancelledIds.contains(processId)) {
                            throw CancellationException("Download cancelled")
                        }
                        val outFile = File(outputPath)
                        outFile.parentFile?.mkdirs()

                        val targetUrl = "https://www.youtube.com/watch?v=$videoId"
                        val adaptiveFmt =
                            "bestvideo[height<=$preferredHeight][ext=mp4][vcodec^=avc1]+bestaudio[ext=m4a]/" +
                                "bestvideo[height<=$preferredHeight][ext=mp4]+bestaudio[ext=m4a]/" +
                                "bestvideo[height<=$preferredHeight][ext=mp4]+bestaudio/" +
                                "best[height<=$preferredHeight][ext=mp4]/best"
                        val progressiveFmt = "best[height<=$preferredHeight][ext=mp4]/best"

                        val fallbackSteps = listOf<Pair<String, String?>>(
                            adaptiveFmt to null,
                            adaptiveFmt to "youtube:player_client=android_vr,tv,mweb,android",
                            adaptiveFmt to "youtube:player_client=ios,web_embedded,web",
                            progressiveFmt to "youtube:player_client=android_vr,ios,android,web",
                        )

                        var lastError: Throwable? = null
                        for ((idx, step) in fallbackSteps.withIndex()) {
                            val (fmt, extractorArgs) = step
                            if (cancelledIds.contains(processId)) {
                                throw CancellationException("Download cancelled")
                            }
                            cleanupPartialOutputs(outFile)
                            val request = buildDownloadRequest(
                                targetUrl = targetUrl,
                                fmt = fmt,
                                outputPath = outputPath,
                                extractorArgs = extractorArgs,
                            )
                            activeProcessIds.add(processId)
                            try {
                                YoutubeDL.getInstance().execute(request, processId) { progress, etaInSeconds, line ->
                                    mainHandler.post {
                                        eventSink?.success(
                                            mapOf(
                                                "processId" to processId,
                                                "progress" to progress.toDouble(),
                                                "etaSec" to etaInSeconds,
                                                "line" to line,
                                            ),
                                        )
                                    }
                                }
                                lastError = null
                                break
                            } catch (t: Throwable) {
                                lastError = t
                                if (cancelledIds.contains(processId)) {
                                    throw CancellationException("Download cancelled")
                                }
                                val msg = t.message.orEmpty()
                                val isRetryable = msg.contains("403") ||
                                    msg.contains("Forbidden", ignoreCase = true) ||
                                    msg.contains("Did not get any data blocks", ignoreCase = true) ||
                                    msg.contains("empty", ignoreCase = true)
                                if (!isRetryable || idx == fallbackSteps.lastIndex) {
                                    throw t
                                }
                                if (idx == 0 && autoUpdated.compareAndSet(false, true)) {
                                    try {
                                        YoutubeDL.getInstance().updateYoutubeDL(
                                            appContext,
                                            YoutubeDL.UpdateChannel.NIGHTLY,
                                        )
                                    } catch (_: Throwable) {
                                    }
                                }
                            } finally {
                                activeProcessIds.remove(processId)
                            }
                        }

                        if (lastError != null) throw lastError

                        val resolved = resolveOutputFile(outFile)
                            ?: throw IllegalStateException("No MP4 output produced by yt-dlp")
                        mapOf(
                            "outputPath" to resolved.absolutePath,
                            "fileSize" to resolved.length(),
                        )
                    } finally {
                        activeProcessIds.remove(processId)
                        cancelledIds.remove(processId)
                    }
                }
            }
            "cancel" -> {
                val processId = call.argument<String>("processId")?.trim().orEmpty()
                if (processId.isNotEmpty()) {
                    cancelledIds.add(processId)
                    executor.execute {
                        try {
                            YoutubeDL.getInstance().destroyProcessById(processId)
                        } catch (_: Throwable) {
                        }
                    }
                }
                result.success(true)
            }
            "getFreeDiskSpace" -> {
                val path = call.argument<String>("path")?.trim().orEmpty()
                runAsync(result) {
                    val target = if (path.isNotEmpty()) File(path) else appContext.cacheDir
                    val existing = if (target.exists()) target else target.parentFile ?: appContext.cacheDir
                    StatFs(existing.absolutePath).availableBytes
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun buildDownloadRequest(
        targetUrl: String,
        fmt: String,
        outputPath: String,
        extractorArgs: String?,
    ): YoutubeDLRequest = YoutubeDLRequest(targetUrl).apply {
        addOption("--force-ipv4")
        addOption("--retries", "5")
        addOption("--fragment-retries", "5")
        addOption("--extractor-retries", "3")
        addOption("-f", fmt)
        addOption("--merge-output-format", "mp4")
        addOption("--postprocessor-args", "Merger+ffmpeg:-movflags +faststart")
        addOption("--no-playlist")
        addOption("--no-mtime")
        addOption("--no-warnings")
        addOption("--no-color")
        if (!extractorArgs.isNullOrBlank()) {
            addOption("--extractor-args", extractorArgs)
        }
        addOption("-o", outputPath)
    }

    private fun cleanupPartialOutputs(target: File) {
        if (target.exists()) target.delete()
        val parent = target.parentFile ?: return
        parent.listFiles { f ->
            f.isFile && (f.name.endsWith(".part") || f.name.endsWith(".ytdl") || f.name.startsWith(target.nameWithoutExtension))
        }?.forEach {
            try {
                it.delete()
            } catch (_: Throwable) {
            }
        }
    }

    private fun resolveOutputFile(target: File): File? {
        if (target.exists() && target.length() > 0L) return target
        val parent = target.parentFile ?: return null
        val candidates = parent.listFiles { f ->
            f.isFile && f.extension.equals("mp4", ignoreCase = true) && f.length() > 0L
        }
        return candidates?.maxByOrNull { it.lastModified() }
    }

    private fun isAllowedHttpUrl(raw: String): Boolean {
        if (raw.isEmpty()) return false
        return try {
            val uri = URI(raw)
            val scheme = uri.scheme?.lowercase()
            (scheme == "http" || scheme == "https") && !uri.host.isNullOrBlank()
        } catch (_: Throwable) {
            false
        }
    }

    private fun runAsync(result: MethodChannel.Result, block: () -> Any?) {
        executor.execute {
            try {
                val value = block()
                mainHandler.post { result.success(value) }
            } catch (t: Throwable) {
                mainHandler.post {
                    result.error("yt_dlp_error", t.message ?: t.javaClass.simpleName, null)
                }
            }
        }
    }

    fun dispose() {
        methodChannel.setMethodCallHandler(null)
        progressChannel.setStreamHandler(null)
        eventSink = null
        val ids = activeProcessIds.toList()
        for (id in ids) {
            cancelledIds.add(id)
            try {
                YoutubeDL.getInstance().destroyProcessById(id)
            } catch (_: Throwable) {
            }
        }
        activeProcessIds.clear()
        executor.shutdownNow()
    }
}
