import Flutter
import Foundation

/// Dart's WolvyDownloads: the Wolvy iOS SDK's `WolvyDownloads.shared`, driven over the
/// `net.wolvy.player/downloads` channel, with the same names and data as on Android. No download
/// logic here: commands go to the core, events and token requests come back. The core is opened
/// on the first call, or at once when this app has downloaded before (so downloads that went on
/// while the app was closed report in).
@MainActor
final class WolvyFlutterDownloads: WolvyDownloadListener {
    static let channelName = "net.wolvy.player/downloads"
    /// X-Wolvy-SDK, e.g. `wolvy-flutter/1.0.0+ios.1.0.0`.
    static var sdk: String { "wolvy-flutter/\(WolvyPlayerPlugin.version)+ios.\(WolvyPlayer.sdkVersion)" }

    /// The objects whose Dart side has a download token provider, oldest first. The newest one's
    /// provider is the core's `tokenProvider`.
    private static var owners: [WeakOwner] = []

    private final class WeakOwner {
        weak var value: WolvyFlutterDownloads?
        init(_ value: WolvyFlutterDownloads) { self.value = value }
    }

    private let channel: FlutterMethodChannel
    private var opened = false
    private var detached = false
    private var nextRequest = 1
    /// Token requests waiting for Dart: each fails when the engine goes away.
    private var pending: [Int: CheckedContinuation<String?, Error>] = [:]

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, result in
            MainActor.assumeIsolated { self?.handle(call, result) }
        }
        if WolvyDownloads.used { _ = downloads() }
    }

    /// The core's downloads, with this package's X-Wolvy-SDK and this object listening.
    func downloads() -> WolvyDownloads {
        let d = WolvyDownloads.shared
        if !opened {
            opened = true
            d.setSdkHeader(Self.sdk)
            d.addListener(self)
        }
        return d
    }

    /// The engine is going away: stop listening, take this object's token provider out of the core
    /// (another engine's stays), and fail any token request still waiting.
    func release() {
        guard !detached else { return }
        detached = true
        channel.setMethodCallHandler(nil)
        if opened { WolvyDownloads.shared.removeListener(self) }
        uninstallProvider()
        for continuation in pending.values {
            continuation.resume(throwing: TokenError(errorDescription: "The Flutter engine is gone."))
        }
        pending.removeAll()
    }

    // MARK: - Commands

    private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        let id = args["videoId"] as? String ?? ""
        do {
            let value: Any?
            switch call.method {
            case "listen": _ = downloads(); value = nil
            case "download":
                // The video's own provider stays in Dart: the core gets none with the video.
                let video = try WolvyVideo(
                    videoId: id,
                    accountId: Int64(truncating: args["accountId"] as? NSNumber ?? 0),
                    viewerToken: args["viewerToken"] as? String ?? "")
                // hasTokenProvider: Dart has a provider (the global one or a video's).
                if args["hasTokenProvider"] as? Bool ?? false { installProvider() } else { uninstallProvider() }
                try downloads().download(video, maxHeight: (args["maxHeight"] as? NSNumber)?.intValue ?? WolvyDownloads.defaultMaxHeight)
                value = nil
            case "pause": downloads().pause(id); value = nil
            case "resume": downloads().resume(id); value = nil
            case "remove": downloads().remove(id); value = nil
            case "removeAll": downloads().removeAll(); value = nil
            case "list": value = downloads().list().map(Self.map)
            case "get": value = downloads().get(id).map(Self.map) ?? NSNull()
            case "sync": downloads().sync(); value = nil
            case "setTokenProvider":
                if args["enabled"] as? Bool ?? false { installProvider() } else { uninstallProvider() }
                value = nil
            default:
                result(FlutterMethodNotImplemented)
                return
            }
            result(value)
        } catch let error as WolvyError {
            result(FlutterError(code: error.code.rawValue, message: error.message, details: ["reason": WolvyFlutterPlayer.null(error.reason)]))
        } catch {
            result(FlutterError(code: WolvyError.Code.failed.rawValue, message: error.localizedDescription, details: nil))
        }
    }

    // MARK: - Tokens: one provider for the core, which asks Dart with the video id

    /// Dart has a provider: the core's `tokenProvider` becomes this object's. Dart picks the video's
    /// own provider or `WolvyDownloads.tokenProvider`; the providers stay there.
    private func installProvider() {
        Self.owners.removeAll { $0.value == nil || $0.value === self }
        Self.owners.append(WeakOwner(self))
        downloads().tokenProvider = tokenProvider()
    }

    /// Dart has none, or is gone: when the core's `tokenProvider` is this object's, it becomes the
    /// one of the engine before that still has one, or none. Another engine's provider is left alone.
    private func uninstallProvider() {
        Self.owners.removeAll { $0.value == nil }
        let current = Self.owners.last?.value === self
        Self.owners.removeAll { $0.value === self }
        if current { WolvyDownloads.shared.tokenProvider = Self.owners.last?.value?.tokenProvider() }
    }

    private struct TokenError: LocalizedError {
        let errorDescription: String?
    }

    /// Asks Dart (the video's tokenProvider, or WolvyDownloads.tokenProvider) for a fresh viewer
    /// token that allows downloads (30 s at most).
    private func tokenProvider() -> WolvyViewerTokenProvider {
        { [weak self] video in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
                Task { @MainActor in
                    guard let self, !self.detached else {
                        continuation.resume(throwing: TokenError(errorDescription: "The Flutter engine is gone."))
                        return
                    }
                    let id = self.nextRequest
                    self.nextRequest += 1
                    self.pending[id] = continuation
                    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                        MainActor.assumeIsolated {
                            self?.pending.removeValue(forKey: id)?
                                .resume(throwing: TokenError(errorDescription: "The app's token provider did not answer in 30 s."))
                        }
                    }
                    // The token kept with the download stays here: Dart gets a placeholder.
                    let args: [String: Any] = ["videoId": video.videoId, "accountId": NSNumber(value: video.accountId)]
                    self.channel.invokeMethod("fetchViewerToken", arguments: args) { [weak self] reply in
                        MainActor.assumeIsolated {
                            guard let continuation = self?.pending.removeValue(forKey: id) else { return }
                            if let error = reply as? FlutterError {
                                continuation.resume(throwing: TokenError(errorDescription: "The app's token provider failed: \(error.message ?? error.code)"))
                            } else if let marker = reply as? NSObject, marker === FlutterMethodNotImplemented {
                                continuation.resume(throwing: TokenError(errorDescription: "No token provider."))
                            } else {
                                continuation.resume(returning: reply as? String)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Events

    func onDownloadProgress(_ download: WolvyDownload) { send("downloadProgress", ["download": Self.map(download)]) }
    func onDownloadState(_ download: WolvyDownload) { send("downloadState", ["download": Self.map(download)]) }
    func onDownloadFailed(_ download: WolvyDownload, error: WolvyError) {
        send("downloadFailed", ["download": Self.map(download), "error": Self.map(error)])
    }
    func onDownloadRemoved(_ videoId: String) { send("downloadRemoved", ["videoId": videoId]) }

    private func send(_ name: String, _ data: [String: Any]) {
        guard !detached else { return }
        channel.invokeMethod("event", arguments: ["name": name, "data": data])
    }

    static func map(_ d: WolvyDownload) -> [String: Any] {
        let null = WolvyFlutterPlayer.null
        return [
            "videoId": d.videoId,
            "accountId": NSNumber(value: d.accountId),
            "title": null(d.title),
            "state": d.state.rawValue,
            "percent": d.percent,
            "bytes": NSNumber(value: d.bytes),
            "height": null(d.height),
            "expiresAt": null(d.expiresAt.map { NSNumber(value: $0) }),
            "error": null(d.error.map(map)),
        ]
    }

    static func map(_ e: WolvyError) -> [String: Any] {
        ["code": e.code.rawValue, "message": e.message, "reason": WolvyFlutterPlayer.null(e.reason)]
    }
}
