package net.wolvy.player.flutter

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import net.wolvy.player.ViewerTokenProvider
import net.wolvy.player.WolvyDownload
import net.wolvy.player.WolvyDownloadListener
import net.wolvy.player.WolvyDownloads
import net.wolvy.player.WolvyError
import net.wolvy.player.WolvyVideo
import java.io.File
import java.io.IOException
import java.lang.ref.WeakReference
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Dart's WolvyDownloads: the Wolvy Android SDK's WolvyDownloads, driven over the
 * `net.wolvy.player/downloads` channel. No download logic here: commands go to the core, events
 * and token requests come back. The core is opened when the plugin starts if this app has
 * downloaded before (so downloads go on, sync and renew from the app's start), else on the first
 * call: apps that only stream never open the download cache.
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
        // Main thread (the plugin is attaching). Nothing here may stop the app from starting.
        if (usedBefore(context)) {
            try {
                downloads()
            } catch (e: Exception) {
                Log.w(TAG, "downloads not opened at start: ${e.javaClass.simpleName}")
            }
        }
    }

    private fun downloads(): WolvyDownloads =
        downloads ?: WolvyDownloads.get(context).also { it.addListener(this); downloads = it }

    /** The engine is going away (main thread). */
    fun release() {
        if (detached) return
        detached = true
        channel.setMethodCallHandler(null)
        downloads?.removeListener(this)
        // This object's provider fails from now on: the core stops asking it.
        uninstallProvider()
        pending.forEach { it.settle(Result.failure(IOException("The Flutter engine is gone."))) }
    }

    // Tokens: one provider for the core, which asks Dart with the video id. Dart picks the video's
    // own provider or WolvyDownloads.tokenProvider; the providers stay there.

    /** Main thread. Dart has a provider: the core's tokenProvider becomes this object's. */
    private fun installProvider(d: WolvyDownloads) {
        owners.removeAll { it.get().let { o -> o == null || o === this } }
        owners.add(WeakReference(this))
        d.tokenProvider = tokenProvider
    }

    /**
     * Main thread. Dart has none, or is gone: when the core's tokenProvider is still this object's,
     * it becomes the one of the engine before that still has one, or none. Another engine's
     * provider is left alone.
     */
    private fun uninstallProvider() {
        owners.removeAll { it.get().let { o -> o == null || o === this } }
        val d = downloads ?: return
        if (d.tokenProvider === tokenProvider) d.tokenProvider = owners.lastOrNull()?.get()?.tokenProvider
    }

    /** One token request to Dart: the first answer counts. */
    private class TokenRequest {
        private val done = CountDownLatch(1)
        private var result: Result<String?>? = null

        fun settle(r: Result<String?>) {
            synchronized(this) {
                if (result != null) return
                result = r
            }
            done.countDown()
        }

        fun await(): String? {
            if (!done.await(30, TimeUnit.SECONDS)) throw IOException("The app's token provider did not answer in 30 s.")
            return synchronized(this) { result }!!.getOrThrow()
        }
    }

    /** Token requests waiting for Dart: each fails when the engine goes away. */
    private val pending = ConcurrentHashMap.newKeySet<TokenRequest>()

    /** Asks Dart for a fresh viewer token; runs on the downloads' background thread. */
    private val tokenProvider = ViewerTokenProvider { video ->
        if (detached) throw IOException("The Flutter engine is gone.")
        val request = TokenRequest()
        pending.add(request)
        try {
            main.post {
                if (detached) { request.settle(Result.failure(IOException("The Flutter engine is gone."))); return@post }
                // The token kept with the download stays here: Dart gets a placeholder.
                val args = mapOf("videoId" to video.videoId, "accountId" to video.accountId)
                channel.invokeMethod("fetchViewerToken", args, object : MethodChannel.Result {
                    override fun success(result: Any?) = request.settle(Result.success(result as? String))
                    override fun error(code: String, message: String?, details: Any?) =
                        request.settle(Result.failure(IOException("The app's token provider failed: ${message ?: code}")))
                    override fun notImplemented() = request.settle(Result.failure(IOException("No token provider.")))
                })
            }
            request.await()
        } finally {
            pending.remove(request)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            val id = call.argument<String>("videoId") ?: ""
            val value: Any? = when (call.method) {
                "listen" -> { downloads(); null }
                "download" -> {
                    // The video's own provider stays in Dart: the core gets none with the video.
                    val video = WolvyVideo(
                        id,
                        (call.argument<Number>("accountId") ?: 0).toLong(),
                        call.argument<String>("viewerToken") ?: "",
                        null,
                    )
                    val d = downloads()
                    // hasTokenProvider: Dart has a provider (the global one or a video's).
                    if (call.argument<Boolean>("hasTokenProvider") == true) installProvider(d) else uninstallProvider()
                    val maxHeight = call.argument<Number>("maxHeight")?.toInt()
                    if (maxHeight != null) d.download(video, maxHeight) else d.download(video)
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
                    if (call.argument<Boolean>("enabled") == true) installProvider(downloads()) else uninstallProvider()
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
            if (isServiceMissing(e)) {
                result.error(WolvyError.Code.FAILED.value, e.message, mapOf("reason" to "download_service_missing"))
            } else {
                result.error(WolvyError.Code.FAILED.value, e.message ?: e.javaClass.simpleName, null)
            }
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
        /**
         * The objects whose Dart side has a download token provider, oldest first (main thread).
         * The newest one's is the core's tokenProvider.
         */
        private val owners = ArrayList<WeakReference<WolvyFlutterDownloads>>()

        const val CHANNEL = "net.wolvy.player/downloads"
        private const val TAG = "WolvyPlayer"

        /**
         * Whether this app has downloaded before: the same check as the Wolvy Android SDK's own
         * (its download store, kept in the app's no-backup files once anything was downloaded).
         */
        internal fun usedBefore(context: Context): Boolean =
            File(File(context.noBackupFilesDir, "wolvy-offline"), "downloads.json").exists()

        /** The core's IllegalStateException when WolvyDownloadService is not declared in the app's manifest. */
        internal fun isServiceMissing(e: IllegalStateException): Boolean =
            e.message?.contains("WolvyDownloadService") == true
    }
}
