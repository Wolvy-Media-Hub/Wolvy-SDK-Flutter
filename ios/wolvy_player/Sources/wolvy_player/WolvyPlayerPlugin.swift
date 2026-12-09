import Flutter
import UIKit

/// The players live here, one per Dart WolvyPlayerController, created and disposed over the
/// `net.wolvy.player` channel. Views (`net.wolvy.player/view`) only show a player: when Flutter
/// replaces a view (fullscreen, any change of layout), the player goes on in the new one.
/// The same protocol as the Android side. Dart's WolvyDownloads talks to `WolvyFlutterDownloads`
/// (`net.wolvy.player/downloads`); the plugin passes the downloads' background session events on
/// from the app delegate, so apps add nothing for downloads on iOS.
public final class WolvyPlayerPlugin: NSObject, FlutterPlugin {
    static let channelName = "net.wolvy.player"
    static let viewType = "net.wolvy.player/view"
    /// This package's version, sent to Wolvy in X-Wolvy-SDK.
    static let version = "1.0.0"

    private let messenger: FlutterBinaryMessenger
    private var players: [Int: WolvyFlutterPlayer] = [:]
    private var nextId = 1
    private var downloads: WolvyFlutterDownloads?
    private var factory: WolvyViewFactory?

    init(messenger: FlutterBinaryMessenger) {
        self.messenger = messenger
        super.init()
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let instance = WolvyPlayerPlugin(messenger: registrar.messenger())
        let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(instance, channel: channel)
        let factory = WolvyViewFactory { [weak instance] id in instance?.players[id]?.player }
        instance.factory = factory
        registrar.register(factory, withId: viewType)
        registrar.addApplicationDelegate(instance)
        // Published, so the engine calls detachFromEngine(for:) when it goes away: the players are
        // released and the downloads' token provider leaves the core.
        registrar.publish(instance)
        MainActor.assumeIsolated {
            instance.downloads = WolvyFlutterDownloads(messenger: registrar.messenger())
        }
    }

    /// iOS finished (or needs the app for) the downloads' background session.
    public func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                            completionHandler: @escaping () -> Void) -> Bool {
        // Another session of the app's: leave it, and don't open the downloads for it.
        guard identifier == WolvyDownloads.sessionIdentifier else { return false }
        return MainActor.assumeIsolated {
            let downloads = self.downloads?.downloads() ?? WolvyDownloads.shared
            return downloads.handleEventsForBackgroundURLSession(identifier, completionHandler: completionHandler)
        }
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        MainActor.assumeIsolated {
            switch call.method {
            case "create":
                // The first player of a new Dart isolate (after a hot restart): the players of the
                // isolate before have no controller left.
                if (call.arguments as? [String: Any])?["reset"] as? Bool == true {
                    players.values.forEach { $0.release() }
                    players.removeAll()
                }
                let id = nextId
                nextId += 1
                players[id] = WolvyFlutterPlayer(messenger: messenger, playerId: id)
                result(id)
            case "dispose":
                if let id = (call.arguments as? [String: Any])?["playerId"] as? Int {
                    players.removeValue(forKey: id)?.release()
                }
                result(nil)
            case "setShowControls":
                let args = call.arguments as? [String: Any]
                if let viewId = args?["viewId"] as? Int {
                    factory?.setShowControls(viewId, args?["showControls"] as? Bool ?? true)
                }
                result(nil)
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        MainActor.assumeIsolated {
            players.values.forEach { $0.release() }
            players.removeAll()
            downloads?.release()
            downloads = nil
        }
    }
}

/// Makes the native views. A view shows the player its creation parameters name.
final class WolvyViewFactory: NSObject, FlutterPlatformViewFactory {
    private let lookup: @MainActor (Int) -> WolvyPlayer?
    /// The views Flutter shows now, by platform view id: held weakly, Flutter owns them.
    private let views = NSMapTable<NSNumber, WolvyPlayerView>.strongToWeakObjects()

    init(lookup: @escaping @MainActor (Int) -> WolvyPlayer?) {
        self.lookup = lookup
        super.init()
    }

    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        MainActor.assumeIsolated {
            let params = args as? [String: Any]
            let view = WolvyPlayerView(frame: frame)
            view.showControls = params?["showControls"] as? Bool ?? true
            view.player = (params?["playerId"] as? Int).flatMap(lookup)
            views.setObject(view, forKey: NSNumber(value: viewId))
            return WolvyPlatformView(view)
        }
    }

    /// WolvyPlayerView.showControls changed in Dart. A view that is gone is left alone.
    @MainActor
    func setShowControls(_ viewId: Int, _ show: Bool) {
        views.object(forKey: NSNumber(value: viewId))?.showControls = show
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        FlutterStandardMessageCodec.sharedInstance()
    }
}

/// One native view. When Flutter drops it, only the view goes: the player stays with its controller.
final class WolvyPlatformView: NSObject, FlutterPlatformView {
    private let playerView: WolvyPlayerView

    init(_ playerView: WolvyPlayerView) {
        self.playerView = playerView
        super.init()
    }

    func view() -> UIView { playerView }
}
