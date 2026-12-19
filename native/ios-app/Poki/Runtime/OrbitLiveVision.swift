import Foundation
import PokiCore
import UIKit

/// Continuous zero-curtain live frame streamer for real-time gameplay and live vision.
/// Polls `PKInProcess.shared().fastLiveJPEGFrame()` on a high-priority background timer
/// (~13-15 FPS) into a lock-protected 2-frame rolling ring buffer (`previous` + `latest`),
/// eliminating pull-based screenshot latency and streaming ~3 FPS live frames to active
/// Gemini Live / OpenAI Realtime voice sessions.
final class OrbitLiveVisionStream: @unchecked Sendable {
    static let shared = OrbitLiveVisionStream()

    struct LiveFrame: Sendable {
        let jpeg: Data
        let capturedAt: TimeInterval
        let previousJPEG: Data?
        let previousAt: TimeInterval
        let bundleID: String?
        let appName: String?
        let width: Double
        let height: Double
        let fps: Double
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "orbit.livevision.stream", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var capturing = false

    private var latestJPEG: Data?
    private var latestAt: TimeInterval = 0
    private var previousJPEG: Data?
    private var previousAt: TimeInterval = 0
    private var consumedMotionAt: TimeInterval = 0

    private var cachedBundleID: String?
    private var cachedAppName: String?
    private var cachedWidth: Double = 0
    private var cachedHeight: Double = 0
    private var tickCounter: UInt64 = 0
    private var measuredFPS: Double = 0

    private var voiceSink: (@Sendable (Data) -> Void)?
    private var lastVoicePushAt: TimeInterval = 0

    private init() {}

    func setVoiceSink(_ sink: (@Sendable (Data) -> Void)?) {
        lock.withLock {
            self.voiceSink = sink
            self.lastVoicePushAt = 0
        }
        refreshState()
    }

    func notifyObservedForeground(bundleID: String?, appName: String? = nil) {
        let isGame = CoreConfig.isKnownRealtimeGameBundle(bundleID)
        lock.withLock {
            if let bundleID, !bundleID.isEmpty {
                self.cachedBundleID = bundleID
            }
            if let appName, !appName.isEmpty {
                self.cachedAppName = appName
            }
        }
        if isGame || SpeedOptions.liveGameMode {
            refreshState()
        }
    }

    func refreshState() {
        let shouldRun: Bool = lock.withLock {
            SpeedOptions.liveGameMode
                || CoreConfig.isKnownRealtimeGameBundle(cachedBundleID)
                || (voiceSink != nil && SpeedOptions.liveGameMode)
        }
        queue.async { [weak self] in
            guard let self else { return }
            if shouldRun {
                self.startTimerOnQueueIfNeeded()
            } else {
                self.stopTimerOnQueue()
            }
        }
    }

    func latestFrame(maxAge: TimeInterval = 0.35) -> LiveFrame? {
        let now = ProcessInfo.processInfo.systemUptime
        return lock.withLock {
            guard let jpeg = latestJPEG, latestAt > 0, (now - latestAt) <= maxAge else {
                return nil
            }
            return LiveFrame(
                jpeg: jpeg,
                capturedAt: latestAt,
                previousJPEG: previousJPEG,
                previousAt: previousAt,
                bundleID: cachedBundleID,
                appName: cachedAppName,
                width: cachedWidth,
                height: cachedHeight,
                fps: measuredFPS
            )
        }
    }

    /// Returns the ~120-240 ms earlier frame once per action step so vision models can perceive
    /// enemy movement vector, crosshair velocity, and animation phase alongside the current frame.
    func consumeMotionPair(maxAge: TimeInterval = 0.90) -> Data? {
        let now = ProcessInfo.processInfo.systemUptime
        return lock.withLock {
            guard let prev = previousJPEG,
                  previousAt > 0,
                  previousAt != consumedMotionAt,
                  (now - previousAt) <= maxAge else {
                return nil
            }
            consumedMotionAt = previousAt
            return prev
        }
    }

    private func startTimerOnQueueIfNeeded() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        // ~13.8 FPS continuous live vision capture (72 ms interval)
        source.schedule(deadline: .now() + .milliseconds(15), repeating: .milliseconds(72), leeway: .milliseconds(8))
        source.setEventHandler { [weak self] in
            self?.captureTickOnQueue()
        }
        timer = source
        source.resume()
    }

    private func stopTimerOnQueue() {
        timer?.cancel()
        timer = nil
        capturing = false
    }

    private func captureTickOnQueue() {
        guard !capturing else { return }
        capturing = true
        defer { capturing = false }

        let native = PKInProcess.shared()
        // Never call XPC before automation is authorized, and never stream ORBIT itself.
        guard native.hasAuthorizedSession(), !native.isPokiFrontApp() else { return }

        tickCounter &+= 1
        var activeBundle: String? = lock.withLock { cachedBundleID }
        if tickCounter % 8 == 1 || activeBundle == nil {
            let app = native.frontApp()
            let bid = (app["bundleId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let name = (app["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            activeBundle = bid
            lock.withLock {
                cachedBundleID = bid
                cachedAppName = name
            }
        }

        let keepStreaming = SpeedOptions.liveGameMode || CoreConfig.isKnownRealtimeGameBundle(activeBundle)
        if !keepStreaming {
            stopTimerOnQueue()
            return
        }

        guard let jpeg = native.fastLiveJPEGFrame(), jpeg.count > 256 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let geom = native.displayGeometry()
        let vp = native.viewport
        let size = vp.isNull ? geom.bounds.size : vp.size

        var sinkToCall: (@Sendable (Data) -> Void)?
        lock.withLock {
            if let old = latestJPEG, latestAt > 0 {
                let dt = now - latestAt
                if dt > 0.005 && dt < 2.0 {
                    let instantFPS = 1.0 / dt
                    measuredFPS = measuredFPS == 0 ? instantFPS : (measuredFPS * 0.75 + instantFPS * 0.25)
                }
                // Keep previousJPEG spaced ~110-260 ms behind latestJPEG for clear temporal motion perception.
                if previousJPEG == nil || (now - previousAt) >= 0.11 {
                    previousJPEG = old
                    previousAt = latestAt
                }
            }
            latestJPEG = jpeg
            latestAt = now
            if size.width > 0, size.height > 0 {
                cachedWidth = Double(size.width)
                cachedHeight = Double(size.height)
            }
            if SpeedOptions.liveGameMode, let sink = voiceSink, (now - lastVoicePushAt) >= 0.32 {
                lastVoicePushAt = now
                sinkToCall = sink
            }
        }

        sinkToCall?(jpeg)
    }
}
