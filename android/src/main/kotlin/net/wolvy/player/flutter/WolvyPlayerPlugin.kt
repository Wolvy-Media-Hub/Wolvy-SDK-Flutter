package net.wolvy.player.flutter

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import net.wolvy.player.BuildConfig as CoreBuildConfig
import net.wolvy.player.WolvyDownloads

/**
 * The players live here, one per Dart WolvyPlayerController, created and disposed over the
 * `net.wolvy.player` channel. Views (`net.wolvy.player/view`) only show a player: when Flutter
 * replaces a view (fullscreen, any change of layout), the player goes on in the new one.
 * Dart's WolvyDownloads talks to [WolvyFlutterDownloads] (`net.wolvy.player/downloads`).
 */
class WolvyPlayerPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var messenger: BinaryMessenger? = null
    private var appContext: Context? = null
    private val players = HashMap<Int, WolvyFlutterPlayer>()
    private var nextId = 1
    private var factory: WolvyViewFactory? = null
    private var downloads: WolvyFlutterDownloads? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        messenger = binding.binaryMessenger
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
        val f = WolvyViewFactory { id -> players[id]?.player }
        factory = f
        binding.platformViewRegistry.registerViewFactory(VIEW_TYPE, f)
        // Before anything opens the core's downloads, so Wolvy sees this package's version.
        WolvyDownloads.setSdkHeader(SDK)
        downloads = WolvyFlutterDownloads(binding.applicationContext, binding.binaryMessenger)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        players.values.forEach { it.release() }
        players.clear()
        factory = null
        downloads?.release()
        downloads = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "create" -> {
                // The first player of a new Dart isolate (after a hot restart): the players of the
                // isolate before have no controller left.
                if (call.argument<Boolean>("reset") == true) {
                    players.values.forEach { it.release() }
                    players.clear()
                }
                val id = nextId++
                players[id] = WolvyFlutterPlayer(appContext ?: return result.error("failed", "Not attached.", null), messenger!!, id)
                result.success(id)
            }
            "dispose" -> {
                call.argument<Int>("playerId")?.let { players.remove(it)?.release() }
                result.success(null)
            }
            "setShowControls" -> {
                val viewId = call.argument<Int>("viewId")
                if (viewId != null) factory?.setShowControls(viewId, call.argument<Boolean>("showControls") ?: true)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) { factory?.activity = binding.activity }
    override fun onDetachedFromActivityForConfigChanges() { factory?.activity = null }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) { factory?.activity = binding.activity }
    override fun onDetachedFromActivity() { factory?.activity = null }

    companion object {
        const val CHANNEL = "net.wolvy.player"
        const val VIEW_TYPE = "net.wolvy.player/view"
        const val VERSION = "1.0.0"
        /** X-Wolvy-SDK, e.g. `wolvy-flutter/1.0.0+android.1.0.0`. */
        val SDK = "wolvy-flutter/$VERSION+android.${CoreBuildConfig.SDK_VERSION}"
    }
}
