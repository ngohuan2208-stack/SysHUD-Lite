//
//  PiPManager.swift
//  SysHUD Lite
//
//  BY WIOOS28 / Huân Ngô
//

import AVFoundation
import AVKit
import CoreMedia
import Foundation
import ImageIO
import UIKit

/// Manages AVPictureInPictureController, AVSampleBufferDisplayLayer frame scheduling,
/// silent looping AVAudioSession keep-alive, and background/foreground power pausing.
final class PiPManager: NSObject, ObservableObject {
    @Published private(set) var isPiPActive: Bool = false
    @Published private(set) var isPiPPossible: Bool = false
    @Published private(set) var isPiPSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var latestMetrics: HUDMetrics = .empty
    @Published private(set) var statusMessage: String?
    @Published private(set) var hasCustomBackground: Bool = false

    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private var pipController: AVPictureInPictureController?
    private var pipPossibleObservation: NSKeyValueObservation?

    private let collector = MetricsCollector()
    private let renderer = HUDRenderer()

    // Dedicated utility queue keeps rendering off the main thread.
    private let renderQueue = DispatchQueue(label: "com.wstudio.syshudlite.render", qos: .utility)
    private var renderTimer: DispatchSourceTimer?
    private var isTimerRunning = false

    // Synchronized snapshot of current user settings.
    private let configLock = NSLock()
    private var currentConfig: HUDRenderConfig

    // App lifecycle flags (accessed on main thread).
    private var isInBackground = false
    private var userRequestedPiP = false

    // Silent keep-alive audio player (generated in-memory, ~16 KB).
    private var silentPlayer: AVAudioPlayer?
    private var notificationTokens: [NSObjectProtocol] = []

    init(initialConfig: HUDRenderConfig) {
        self.currentConfig = initialConfig
        super.init()
        collector.enableBatteryMonitoring()
        loadSavedCustomBackground()
        registerNotifications()
        startRenderLoop()
    }

    deinit {
        stopRenderLoop()
        stopAudioKeepAlive()
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        pipPossibleObservation?.invalidate()
        collector.cancelActivePing()
    }

    // MARK: - Layer & PiP Setup

    /// Attaches the UIViewRepresentable's AVSampleBufferDisplayLayer and configures PiP.
    func attach(displayLayer: AVSampleBufferDisplayLayer) {
        guard self.displayLayer !== displayLayer else { return }
        self.displayLayer = displayLayer

        // Ensure host-time clock synchronization for live sample buffers.
        var timebase: CMTimebase?
        if CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase
        ) == noErr, let tb = timebase {
            CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(tb, rate: 1.0)
            displayLayer.controlTimebase = tb
        }

        configurePiPController(with: displayLayer)
        renderOneFrameNow()
    }

    private func configurePiPController(with layer: AVSampleBufferDisplayLayer) {
        pipPossibleObservation?.invalidate()
        pipController = nil

        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isPiPSupported = false
            isPiPPossible = false
            statusMessage = "PiP unavailable on this device/Simulator. Live preview remains active."
            return
        }

        isPiPSupported = true
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer,
            playbackDelegate: self
        )

        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true

        pipPossibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
            DispatchQueue.main.async {
                self?.isPiPPossible = ctrl.isPictureInPicturePossible
            }
        }

        pipController = controller
    }

    // MARK: - Public Controls

    func updateConfig(_ config: HUDRenderConfig) {
        configLock.lock()
        let oldRate = currentConfig.refreshRate
        let oldLayout = currentConfig.layoutMode
        currentConfig = config
        configLock.unlock()

        if !config.showPing {
            collector.cancelActivePing()
        }

        // Flush display layer when switching aspect ratios so PiP resizes cleanly.
        if oldLayout != config.layoutMode {
            DispatchQueue.main.async { [weak self] in
                self?.displayLayer?.flush()
            }
        }

        if oldRate != config.refreshRate && isTimerRunning {
            restartRenderTimer(interval: config.refreshRate.intervalSeconds)
        } else {
            renderOneFrameNow()
        }
    }

    func togglePiP() {
        if isPiPActive {
            stopPiP()
        } else {
            startPiP()
        }
    }

    func startPiP() {
        guard isPiPSupported else {
            statusMessage = "PiP is not supported on this Simulator/device."
            return
        }

        guard let controller = pipController else {
            statusMessage = "PiP layer is still initializing."
            return
        }

        userRequestedPiP = true
        statusMessage = nil

        // Activate silent audio session before launching PiP for background keep-alive.
        activateAudioKeepAlive()

        // Ensure at least one valid sample buffer is enqueued right before starting.
        renderOneFrameNow()
        controller.invalidatePlaybackState()

        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        } else {
            // Brief retry after the display layer finishes its first layout pass.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, let ctrl = self.pipController, self.userRequestedPiP else { return }
                if ctrl.isPictureInPicturePossible {
                    ctrl.startPictureInPicture()
                } else {
                    self.statusMessage = "PiP not ready yet. Try again in a moment."
                }
            }
        }
    }

    func stopPiP() {
        userRequestedPiP = false
        statusMessage = nil
        pipController?.stopPictureInPicture()
        stopAudioKeepAlive()
    }

    // MARK: - Custom Background Photo (ImageIO Downscaled ≤ 360px)

    private static var customBackgroundURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("hud_custom_bg.jpg")
    }

    /// Downscales user-selected image data directly via ImageIO so a 48MP photo never spikes RAM.
    func setCustomBackgroundImage(data: Data) {
        renderQueue.async { [weak self] in
            guard let self,
                  let thumb = Self.downscaleCGImage(from: data, maxDimension: 360) else {
                return
            }

            self.renderer.setCustomBackground(cgImage: thumb)

            // Persist lightweight JPEG thumbnail to Application Support.
            if let url = Self.customBackgroundURL {
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let uiImage = UIImage(cgImage: thumb)
                if let jpegData = uiImage.jpegData(compressionQuality: 0.82) {
                    try? jpegData.write(to: url, options: .atomic)
                }
            }

            DispatchQueue.main.async {
                self.hasCustomBackground = true
                self.renderOneFrameNow()
            }
        }
    }

    func clearCustomBackgroundImage() {
        renderQueue.async { [weak self] in
            guard let self else { return }
            self.renderer.setCustomBackground(cgImage: nil)
            if let url = Self.customBackgroundURL {
                try? FileManager.default.removeItem(at: url)
            }
            DispatchQueue.main.async {
                self.hasCustomBackground = false
                self.renderOneFrameNow()
            }
        }
    }

    private func loadSavedCustomBackground() {
        guard let url = Self.customBackgroundURL,
              let data = try? Data(contentsOf: url),
              let thumb = Self.downscaleCGImage(from: data, maxDimension: 360) else {
            return
        }
        renderer.setCustomBackground(cgImage: thumb)
        hasCustomBackground = true
    }

    private static func downscaleCGImage(from data: Data, maxDimension: CGFloat) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    // MARK: - Low-Frequency Render Loop (DispatchSourceTimer)

    private func startRenderLoop() {
        let interval = snapshotConfig().refreshRate.intervalSeconds
        restartRenderTimer(interval: interval)
    }

    private func restartRenderTimer(interval: TimeInterval) {
        stopRenderLoop()

        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        timer.schedule(
            deadline: .now(),
            repeating: interval,
            leeway: .milliseconds(50)
        )
        timer.setEventHandler { [weak self] in
            self?.tick()
        }
        renderTimer = timer
        isTimerRunning = true
        timer.resume()
    }

    private func stopRenderLoop() {
        renderTimer?.cancel()
        renderTimer = nil
        isTimerRunning = false
    }

    private func renderOneFrameNow() {
        renderQueue.async { [weak self] in
            self?.tick()
        }
    }

    private func tick() {
        let config = snapshotConfig()
        let metrics = collector.collect(config: config)

        let nowCM = CMClockGetTime(CMClockGetHostTimeClock())
        let duration = CMTime(seconds: config.refreshRate.intervalSeconds, preferredTimescale: 600)

        // Wrap sample creation and enqueue inside autoreleasepool to keep Jetsam footprint flat.
        autoreleasepool {
            if let layer = displayLayer {
                if layer.status == .failed {
                    layer.flush()
                }

                if layer.isReadyForMoreMediaData,
                   let sampleBuffer = renderer.makeSampleBuffer(
                       metrics: metrics,
                       config: config,
                       presentationTime: nowCM,
                       duration: duration
                   ) {
                    layer.enqueue(sampleBuffer)
                }
            }
        }

        // Update UI metrics only while app is in foreground to save wakeups in background.
        if !isInBackground {
            DispatchQueue.main.async { [weak self] in
                self?.latestMetrics = metrics
            }
        }
    }

    private func snapshotConfig() -> HUDRenderConfig {
        configLock.lock()
        let copy = currentConfig
        configLock.unlock()
        return copy
    }

    // MARK: - Silent Looping AVAudioSession Keep-Alive

    private func activateAudioKeepAlive() {
        let session = AVAudioSession.sharedInstance()
        do {
            // .playback + .mixWithOthers keeps PiP alive in background without muting music/games.
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.statusMessage = "Audio session warning: \(error.localizedDescription)"
            }
        }

        if silentPlayer == nil {
            guard let wavData = Self.makeSilentWAVData(durationSeconds: 1.0, sampleRate: 8_000) else {
                return
            }
            silentPlayer = try? AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue)
            silentPlayer?.numberOfLoops = -1
            silentPlayer?.volume = 1.0 // Zeroed PCM samples produce digital silence.
            silentPlayer?.prepareToPlay()
        }

        if silentPlayer?.isPlaying == false {
            silentPlayer?.play()
        }
    }

    private func stopAudioKeepAlive() {
        silentPlayer?.stop()
        silentPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// Synthesizes a tiny zero-filled 16-bit mono PCM WAV buffer (~16 KB for 1s @ 8kHz).
    private static func makeSilentWAVData(durationSeconds: Double, sampleRate: Int) -> Data? {
        let numChannels = 1
        let bitsPerSample = 16
        let numSamples = Int(Double(sampleRate) * durationSeconds)
        let dataSize = numSamples * numChannels * (bitsPerSample / 8)
        let chunkSize = 36 + dataSize
        let byteRate = sampleRate * numChannels * (bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)

        var data = Data(capacity: 44 + dataSize)

        func appendASCII(_ string: String) {
            if let bytes = string.data(using: .ascii) {
                data.append(bytes)
            }
        }
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        // RIFF header
        appendASCII("RIFF")
        appendLE(UInt32(chunkSize))
        appendASCII("WAVE")

        // fmt subchunk
        appendASCII("fmt ")
        appendLE(UInt32(16))             // PCM subchunk size
        appendLE(UInt16(1))              // AudioFormat = PCM
        appendLE(UInt16(numChannels))
        appendLE(UInt32(sampleRate))
        appendLE(UInt32(byteRate))
        appendLE(UInt16(blockAlign))
        appendLE(UInt16(bitsPerSample))

        // data subchunk (all zeros = silence)
        appendASCII("data")
        appendLE(UInt32(dataSize))
        data.append(contentsOf: repeatElement(UInt8(0), count: dataSize))

        return data
    }

    // MARK: - Notifications (Lifecycle & AVAudioSession Recovery)

    private func registerNotifications() {
        let nc = NotificationCenter.default

        notificationTokens.append(
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                self?.handleAudioInterruption(note)
            }
        )

        notificationTokens.append(
            nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.isPiPActive || self.userRequestedPiP else { return }
                self.activateAudioKeepAlive()
            }
        )

        notificationTokens.append(
            nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.silentPlayer = nil
                self.displayLayer?.flush()
                if self.isPiPActive || self.userRequestedPiP {
                    self.activateAudioKeepAlive()
                    if let layer = self.displayLayer {
                        self.configurePiPController(with: layer)
                    }
                }
            }
        )

        notificationTokens.append(
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.isInBackground = true
                // Pause rendering automatically if PiP is not active in background.
                if !self.isPiPActive && !self.userRequestedPiP {
                    self.stopRenderLoop()
                    self.renderer.releasePool()
                    self.collector.cancelActivePing()
                }
            }
        )

        notificationTokens.append(
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.isInBackground = false
                if !self.isTimerRunning {
                    self.startRenderLoop()
                } else {
                    self.renderOneFrameNow()
                }
            }
        )
    }

    private func handleAudioInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }

        switch type {
        case .began:
            silentPlayer?.pause()
        case .ended:
            if isPiPActive || userRequestedPiP {
                activateAudioKeepAlive()
                pipController?.invalidatePlaybackState()
                renderOneFrameNow()
            }
        @unknown default:
            break
        }
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension PiPManager: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isPiPActive = true
            self.statusMessage = nil
            self.activateAudioKeepAlive()
            if !self.isTimerRunning {
                self.startRenderLoop()
            }
            self.renderOneFrameNow()
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isPiPActive = false
            self.userRequestedPiP = false
            self.stopAudioKeepAlive()

            // Reclaim pixel buffer pool & stop timer immediately when dismissed in background.
            if self.isInBackground {
                self.stopRenderLoop()
                self.renderer.releasePool()
                self.collector.cancelActivePing()
            }
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isPiPActive = false
            self.userRequestedPiP = false
            self.stopAudioKeepAlive()
            self.statusMessage = "Failed to start PiP: \(error.localizedDescription)"
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension PiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        if playing {
            if !isTimerRunning {
                startRenderLoop()
            }
            renderOneFrameNow()
        } else {
            stopRenderLoop()
        }
        pictureInPictureController.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        // Infinite range hides the seek scrubber inside the floating PiP window.
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        !isTimerRunning
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        // Fixed low-memory pixel buffer dimensions are intentionally preserved.
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
