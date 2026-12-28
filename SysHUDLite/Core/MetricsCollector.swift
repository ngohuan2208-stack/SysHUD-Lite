//
//  MetricsCollector.swift
//  SysHUD Lite
//
//  BY WIOOS28 / Huân Ngô
//

import Darwin
import Foundation
import Network
import os
import QuartzCore
import UIKit

/// Simplified thermal severity mapped from ProcessInfo.ThermalState.
enum ThermalLevel: Int, Sendable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }

    var label: String {
        switch self {
        case .nominal: return "NOM"
        case .fair: return "FAIR"
        case .serious: return "HOT"
        case .critical: return "CRIT"
        }
    }

    var fullLabel: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        }
    }
}

/// Fixed 16-sample numeric ring buffer (zero allocations after init).
struct SparklineBuffer16: Sendable {
    static let capacity = 16
    private var storage = ContiguousArray<Float>(repeating: 0, count: 16)
    private(set) var writeIndex: Int = 0
    private(set) var count: Int = 0

    mutating func push(_ value: Float) {
        storage[writeIndex] = max(0, value)
        writeIndex = (writeIndex + 1) & 15 // fast modulo 16
        if count < Self.capacity {
            count += 1
        }
    }

    /// Reads chronological samples from oldest to newest.
    func sample(at chronologicalIndex: Int) -> Float {
        guard count > 0, chronologicalIndex >= 0, chronologicalIndex < count else { return 0 }
        let start = count == Self.capacity ? writeIndex : 0
        return storage[(start + chronologicalIndex) & 15]
    }

    var maxValue: Float {
        var peak: Float = 0
        for i in 0..<count {
            let v = sample(at: i)
            if v > peak { peak = v }
        }
        return peak
    }
}

/// Compact value-type snapshot of live system metrics.
struct HUDMetrics: Sendable {
    var availableRAMMB: Double = 0
    var appFootprintMB: Double = 0
    var thermalState: ThermalLevel = .nominal
    var isLowPowerMode: Bool = false
    var rxBytesPerSec: Double = 0
    var txBytesPerSec: Double = 0
    /// nil = measuring / disabled, -1 = timeout / error, >= 0 = RTT in ms
    var pingMS: Int? = nil
    /// nil = unavailable (e.g. Simulator)
    var batteryPercent: Int? = nil
    var batteryState: UIDevice.BatteryState = .unknown
    /// Fixed 16-sample ring buffer for total network throughput (KB/s) sparkline.
    var netSparkline = SparklineBuffer16()
    var timestamp: CFTimeInterval = 0

    static let empty = HUDMetrics()

    /// Formats bytes/sec compactly as B/s, KB/s, or MB/s.
    static func formatBytesPerSec(_ bytesPerSec: Double) -> String {
        let clamped = max(0, bytesPerSec)
        if clamped < 1_024 {
            return String(format: "%.0fB/s", clamped)
        } else if clamped < 1_048_576 {
            let kb = clamped / 1_024.0
            return kb >= 100 ? String(format: "%.0fK/s", kb) : String(format: "%.1fK/s", kb)
        } else {
            let mb = clamped / 1_048_576.0
            return mb >= 100 ? String(format: "%.0fM/s", mb) : String(format: "%.1fM/s", mb)
        }
    }

    var isCharging: Bool {
        batteryState == .charging || batteryState == .full
    }
}

/// Lightweight system metrics collector using only Darwin, Network, and UIKit APIs.
final class MetricsCollector {
    private struct InterfaceCounters {
        var rx: UInt32
        var tx: UInt32
    }

    private let stateLock = NSLock()
    private var previousCounters: [String: InterfaceCounters] = [:]
    private var lastNetSampleTime: CFTimeInterval = 0
    private var sparkline = SparklineBuffer16()

    // Battery cache updated on main thread to avoid UIKit off-main warnings.
    private var cachedBatteryPercent: Int?
    private var cachedBatteryState: UIDevice.BatteryState = .unknown

    // Lightweight TCP ping state (all socket work isolated on pingQueue).
    private let pingQueue = DispatchQueue(label: "com.wstudio.syshudlite.ping", qos: .utility)
    private var activeConnection: NWConnection?
    private var activeTimeoutWorkItem: DispatchWorkItem?
    private var isPingInFlight = false
    private var latestPingMS: Int?
    private var lastPingStartTime: CFTimeInterval = 0

    private static let pingTimeoutSeconds: TimeInterval = 2.0
    private static let bytesPerMB: Double = 1_048_576.0

    init() {
        refreshBatteryOnMain()
    }

    deinit {
        cancelActivePing()
    }

    /// Enables battery monitoring on the main thread and caches the initial value.
    func enableBatteryMonitoring() {
        if Thread.isMainThread {
            UIDevice.current.isBatteryMonitoringEnabled = true
            readBatteryLocked()
        } else {
            DispatchQueue.main.async { [weak self] in
                UIDevice.current.isBatteryMonitoringEnabled = true
                self?.readBatteryLocked()
            }
        }
    }

    /// Samples all enabled metrics. Safe to call from a background utility queue.
    func collect(config: HUDRenderConfig) -> HUDMetrics {
        let now = CACurrentMediaTime()
        var metrics = HUDMetrics(timestamp: now)

        // App's own phys_footprint is always sampled so the UI self-footprint readout stays live.
        metrics.appFootprintMB = Self.readAppPhysFootprintMB()

        if config.showRAM {
            metrics.availableRAMMB = Self.readAvailableMemoryMB()
        }

        if config.showThermal {
            let info = ProcessInfo.processInfo
            metrics.thermalState = ThermalLevel(info.thermalState)
            metrics.isLowPowerMode = info.isLowPowerModeEnabled
        }

        if config.showNetwork {
            let (rxRate, txRate) = sampleNetworkRates(now: now)
            metrics.rxBytesPerSec = rxRate
            metrics.txBytesPerSec = txRate

            stateLock.lock()
            let totalKBS = Float((rxRate + txRate) / 1_024.0)
            sparkline.push(totalKBS)
            metrics.netSparkline = sparkline
            stateLock.unlock()
        }

        if config.showPing {
            stateLock.lock()
            metrics.pingMS = latestPingMS
            stateLock.unlock()

            triggerTCPPingIfNeeded(host: config.pingHost, port: config.pingPort, now: now)
        } else {
            cancelActivePing()
            stateLock.lock()
            latestPingMS = nil
            stateLock.unlock()
        }

        if config.showBattery {
            refreshBatteryOnMain()
            stateLock.lock()
            metrics.batteryPercent = cachedBatteryPercent
            metrics.batteryState = cachedBatteryState
            stateLock.unlock()
        }

        return metrics
    }

    /// Reads Jetsam headroom remaining before iOS terminates the process.
    static func readAvailableMemoryMB() -> Double {
        let bytes = os_proc_available_memory()
        return Double(bytes) / bytesPerMB
    }

    /// Reads this app's physical memory footprint via mach task_vm_info.
    static func readAppPhysFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )

        let kr = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }

        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / bytesPerMB
    }

    // MARK: - Network Byte Deltas (getifaddrs)

    private func sampleNetworkRates(now: CFTimeInterval) -> (rx: Double, tx: Double) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return (0, 0)
        }
        // Always release the C linked list allocated by getifaddrs.
        defer { freeifaddrs(ifaddr) }

        var currentCounters: [String: InterfaceCounters] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }

            guard let addr = ptr.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_LINK),
                  let dataPtr = ptr.pointee.ifa_data,
                  let namePtr = ptr.pointee.ifa_name else {
                continue
            }

            let name = String(cString: namePtr)
            guard Self.isTrackedInterface(name) else { continue }

            let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
            // Sum if multiple AF_LINK entries share a name (rare, safe guard).
            if let existing = currentCounters[name] {
                currentCounters[name] = InterfaceCounters(
                    rx: existing.rx &+ data.ifi_ibytes,
                    tx: existing.tx &+ data.ifi_obytes
                )
            } else {
                currentCounters[name] = InterfaceCounters(
                    rx: data.ifi_ibytes,
                    tx: data.ifi_obytes
                )
            }
        }

        stateLock.lock()
        defer { stateLock.unlock() }

        guard lastNetSampleTime > 0 else {
            previousCounters = currentCounters
            lastNetSampleTime = now
            return (0, 0)
        }

        let elapsed = max(0.05, now - lastNetSampleTime)
        var deltaRX: UInt64 = 0
        var deltaTX: UInt64 = 0

        for (name, current) in currentCounters {
            guard let prev = previousCounters[name] else { continue }
            // Wrapping UInt32 subtraction handles Darwin 32-bit counter rollover cleanly.
            deltaRX += UInt64(current.rx &- prev.rx)
            deltaTX += UInt64(current.tx &- prev.tx)
        }

        previousCounters = currentCounters
        lastNetSampleTime = now

        return (Double(deltaRX) / elapsed, Double(deltaTX) / elapsed)
    }

    private static func isTrackedInterface(_ name: String) -> Bool {
        name == "en0" || name == "pdp_ip0" || name.hasPrefix("utun")
    }

    // MARK: - Live TCP Ping (NWConnection)

    private func triggerTCPPingIfNeeded(host: String, port: UInt16, now: CFTimeInterval) {
        pingQueue.async { [weak self] in
            guard let self else { return }
            guard !self.isPingInFlight else { return }

            // Avoid probing more often than once per second even at 2 fps.
            if now - self.lastPingStartTime < 0.95 && self.lastPingStartTime > 0 {
                return
            }

            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                self.storePingResult(-1)
                return
            }

            self.isPingInFlight = true
            self.lastPingStartTime = now

            let endpointHost = NWEndpoint.Host(host)
            let params = NWParameters.tcp
            params.prohibitedInterfaceTypes = []

            let connection = NWConnection(host: endpointHost, port: nwPort, using: params)
            self.activeConnection = connection

            let startNanos = DispatchTime.now().uptimeNanoseconds
            var didFinish = false

            let finish: (Int) -> Void = { [weak self] rttMS in
                guard let self, !didFinish else { return }
                didFinish = true

                self.activeTimeoutWorkItem?.cancel()
                self.activeTimeoutWorkItem = nil

                // Immediately tear down the socket so file descriptors never leak.
                self.activeConnection?.stateUpdateHandler = nil
                self.activeConnection?.cancel()
                self.activeConnection = nil

                self.isPingInFlight = false
                self.storePingResult(rttMS)
            }

            let timeoutWork = DispatchWorkItem {
                finish(-1)
            }
            self.activeTimeoutWorkItem = timeoutWork
            self.pingQueue.asyncAfter(deadline: .now() + Self.pingTimeoutSeconds, execute: timeoutWork)

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- startNanos
                    let rttMS = Int(max(1, elapsedNanos / 1_000_000))
                    finish(rttMS)
                case .failed, .cancelled:
                    finish(-1)
                default:
                    break
                }
            }

            connection.start(queue: self.pingQueue)
        }
    }

    func cancelActivePing() {
        pingQueue.async { [weak self] in
            guard let self else { return }
            self.activeTimeoutWorkItem?.cancel()
            self.activeTimeoutWorkItem = nil
            self.activeConnection?.stateUpdateHandler = nil
            self.activeConnection?.cancel()
            self.activeConnection = nil
            self.isPingInFlight = false
        }
    }

    private func storePingResult(_ rttMS: Int) {
        stateLock.lock()
        latestPingMS = rttMS
        stateLock.unlock()
    }

    // MARK: - Battery

    private func refreshBatteryOnMain() {
        if Thread.isMainThread {
            if !UIDevice.current.isBatteryMonitoringEnabled {
                UIDevice.current.isBatteryMonitoringEnabled = true
            }
            readBatteryLocked()
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if !UIDevice.current.isBatteryMonitoringEnabled {
                    UIDevice.current.isBatteryMonitoringEnabled = true
                }
                self.readBatteryLocked()
            }
        }
    }

    private func readBatteryLocked() {
        let level = UIDevice.current.batteryLevel
        let state = UIDevice.current.batteryState

        stateLock.lock()
        cachedBatteryPercent = level >= 0 ? Int((level * 100.0).rounded()) : nil
        cachedBatteryState = state
        stateLock.unlock()
    }
}
