package net.wolvy.player.flutter

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import net.wolvy.player.ViewerTokenProvider
import net.wolvy.player.WolvyDownload
import net.wolvy.player.WolvyDownloadListener
import net.wolvy.player.WolvyDownloads
import net.wolvy.player.WolvyError
import net.wolvy.player.WolvyVideo
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Dart's WolvyDownloads: the Wolvy Android SDK's WolvyDownloads, driven over the
 * `net.wolvy.player/downloads` channel. No download logic here: commands go to the core, events
 * and token requests come back. The core is opened on the first call, so apps that only stream
 * never open the download cache.
 */
internal class WolvyFlutterDownloads(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, WolvyDownloadListener {

    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, CHANNEL)
    private var downloads: WolvyDownloads? = null
    @Volatile private var detached = false

    init {
        channel.setMethodCallHandler(this)
    }

    private fun downloads(): WolvyDownloads =
        downloads ?: WolvyDownloads.get(context).also { it.addListener(this); downloads = it }

    fun release() {
        if (detached) return
        detached = true
        channel.setMethodCallHandler(null)
        downloads?.removeListener(this)
    }

    /** Asks Dart for a fresh viewer token; runs on the downloads' background thread. */
    private val tokenProvider = ViewerTokenProvider { video ->
        val answer = AtomicReference<Result<String?>>()
        val done = CountDownLatch(1)
        main.post {
            if (detached) { answer.set(Result.failure(IOException("The Flutter engine is gone."))); done.countDown(); return@post }
            val args = mapOf("videoId" to video.videoId, "accountId" to video.accountId, "viewerToken" to video.viewerToken)
            channel.invokeMethod("fetchViewerToken", args, object : MethodChannel.Result {
                override fun success(result: Any?) { answer.set(Result.success(result as? String)); done.countDown() }
                override fun error(code: String, message: String?, details: Any?) {
                    answer.set(Result.failure(IOException("The app's token provider failed: ${message ?: code}"))); done.countDown()
                }
                override fun notImplemented() { answer.set(Result.failure(IOException("No token provider."))); done.countDown() }
            })
        }
        if (!done.await(30, TimeUnit.SECONDS)) throw IOException("The app's token provider did not answer in 30 s.")
        answer.get().getOrThrow()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            val id = call.argument<String>("videoId") ?: ""
            val value: Any? = when (call.method) {
                "listen" -> { downloads(); null }
                "download" -> {
                    val video = WolvyVideo(
                        id,
                        (call.argument<Number>("accountId") ?: 0).toLong(),
                        call.argument<String>("viewerToken") ?: "",
                        if (call.argument<Boolean>("hasTokenProvider") == true) tokenProvider else null,
                    )
                    val maxHeight = call.argument<Number>("maxHeight")?.toInt()
                    if (maxHeight != null) downloads().download(video, maxHeight) else downloads().download(video)
                    null
                }
                "pause" -> { downloads().pause(id); null }
                "resume" -> { downloads().resume(id); null }
                "remove" -> { downloads().remove(id); null }
                "removeAll" -> { downloads().removeAll(); null }
                "list" -> downloads().list().map { it.toMap() }
                "get" -> downloads().get(id)?.toMap()
                "sync" -> { downloads().sync(); null }
                "setTokenProvider" -> {
                    downloads().tokenProvider = if (call.argument<Boolean>("enabled") == true) tokenProvider else null
                    null
                }
                else -> { result.notImplemented(); return }
            }
            result.success(value)
        } catch (e: WolvyError) {
            result.error(e.code.value, e.message, mapOf("reason" to e.reason))
        } catch (e: IllegalArgumentException) {
            result.error(WolvyError.Code.INVALID_ARGUMENT.value, e.message, null)
        } catch (e: IllegalStateException) {
            // WolvyDownloadService is not declared in the app's AndroidManifest.xml.
            result.error(WolvyError.Code.FAILED.value, e.message, mapOf("reason" to "download_service_missing"))
        }
    }

    // Events, on the main thread.

    override fun onDownloadProgress(download: WolvyDownload) = send("downloadProgress", mapOf("download" to download.toMap()))
    override fun onDownloadState(download: WolvyDownload) = send("downloadState", mapOf("download" to download.toMap()))
    override fun onDownloadFailed(download: WolvyDownload, error: WolvyError) =
        send("downloadFailed", mapOf("download" to download.toMap(), "error" to error.toMap()))
    override fun onDownloadRemoved(videoId: String) = send("downloadRemoved", mapOf("videoId" to videoId))

    private fun send(name: String, data: Map<String, Any?>) {
        if (!detached) channel.invokeMethod("event", mapOf("name" to name, "data" to data))
    }

    private fun WolvyDownload.toMap(): Map<String, Any?> = mapOf(
        "videoId" to videoId, "accountId" to accountId, "title" to title, "state" to state.value,
        "percent" to percent.toDouble(), "bytes" to bytes, "height" to height, "expiresAt" to expiresAt,
        "error" to error?.toMap(),
    )

    private fun WolvyError.toMap() = mapOf("code" to code.value, "message" to (message ?: ""), "reason" to reason)

    companion object {
        const val CHANNEL = "net.wolvy.player/downloads"
    }
}
