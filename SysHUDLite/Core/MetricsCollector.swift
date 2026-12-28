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

/// Indicates whether CPU % comes from full system ticks or sandboxed app threads.
enum CPUSource: String, Sendable {
    case system = "SYS"
    case app = "APP"
    case unavailable = "--"
}

/// Fixed 16-sample numeric ring buffer (zero allocations after init).
struct SparklineBuffer16: Sendable {
    static let capacity = 16
    private var storage = ContiguousArray<Float>(repeating: 0, count: 16)
    private(set) var writeIndex: Int = 0
    private(set) var count: Int = 0

    mutating func push(_ value: Float) {
        storage[writeIndex] = max(0, value)
        writeIndex = (writeIndex + 1) & 15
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
    // CPU
    var cpuPercent: Double = 0
    var cpuCores: Int = ProcessInfo.processInfo.activeProcessorCount
    var cpuSource: CPUSource = .unavailable

    // Accurate RAM (host_statistics64 + physicalMemory + Jetsam headroom)
    var totalRAMMB: Double = 0
    var usedRAMMB: Double = 0
    var usedRAMPercent: Double = 0
    var wiredRAMMB: Double = 0
    var compressedRAMMB: Double = 0
    var availableRAMMB: Double = 0 // os_proc_available_memory() Jetsam headroom
    var appFootprintMB: Double = 0 // task_vm_info.phys_footprint

    // Thermal & Power
    var thermalState: ThermalLevel = .nominal
    var isLowPowerMode: Bool = false

    // Network
    var rxBytesPerSec: Double = 0
    var txBytesPerSec: Double = 0

    // TCP Ping: nil = measuring / disabled, -1 = timeout / error, >= 0 = RTT in ms
    var pingMS: Int? = nil

    // Battery: nil = unavailable (e.g. Simulator)
    var batteryPercent: Int? = nil
    var batteryState: UIDevice.BatteryState = .unknown

    // Fixed 16-sample sparklines for the 4-tile grid
    var cpuSparkline = SparklineBuffer16()
    var ramSparkline = SparklineBuffer16()
    var netSparkline = SparklineBuffer16()
    var pingSparkline = SparklineBuffer16()

    var timestamp: CFTimeInterval = 0

    static let empty = HUDMetrics()

    /// Formats bytes/sec compactly as B/s, K/s, or M/s.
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

    /// Formats MB cleanly as "3.4G" or "812M".
    static func formatMemoryShort(_ mb: Double) -> String {
        guard mb > 0 else { return "--" }
        if mb >= 1_024 {
            return String(format: "%.1fG", mb / 1_024.0)
        }
        return String(format: "%.0fM", mb)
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

    private struct CPUTickSnapshot {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64

        var total: UInt64 { user &+ system &+ idle &+ nice }
        var active: UInt64 { user &+ system &+ nice }
    }

    private let stateLock = NSLock()
    private var previousCounters: [String: InterfaceCounters] = [:]
    private var lastNetSampleTime: CFTimeInterval = 0

    private var previousCPUTicks: CPUTickSnapshot?
    private var cachedPageSize: UInt64 = 16_384
    private let totalPhysicalRAMMB: Double

    // Fixed 16-sample ring buffers
    private var cpuSparkline = SparklineBuffer16()
    private var ramSparkline = SparklineBuffer16()
    private var netSparkline = SparklineBuffer16()
    private var pingSparkline = SparklineBuffer16()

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
    private var lastRecordedPingTime: CFTimeInterval = 0
    private var lastPingResultTime: CFTimeInterval = 0

    private static let pingTimeoutSeconds: TimeInterval = 2.0
    private static let bytesPerMB: Double = 1_048_576.0

    init() {
        self.totalPhysicalRAMMB = Double(ProcessInfo.processInfo.physicalMemory) / Self.bytesPerMB
        var pageSize: vm_size_t = 0
        if host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS && pageSize > 0 {
            self.cachedPageSize = UInt64(pageSize)
        }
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
        var metrics = HUDMetrics(
            totalRAMMB: totalPhysicalRAMMB,
            timestamp: now
        )

        // App's own phys_footprint is always sampled for the self-footprint badge.
        metrics.appFootprintMB = Self.readAppPhysFootprintMB()

        if config.showCPU {
            let (percent, source) = sampleCPUUsage()
            metrics.cpuPercent = percent
            metrics.cpuSource = source

            stateLock.lock()
            cpuSparkline.push(Float(percent))
            metrics.cpuSparkline = cpuSparkline
            stateLock.unlock()
        }

        if config.showRAM {
            let ram = readAccurateRAM()
            metrics.usedRAMMB = ram.usedMB
            metrics.usedRAMPercent = ram.usedPercent
            metrics.wiredRAMMB = ram.wiredMB
            metrics.compressedRAMMB = ram.compressedMB
            metrics.availableRAMMB = Self.readAvailableMemoryMB()

            stateLock.lock()
            ramSparkline.push(Float(ram.usedPercent))
            metrics.ramSparkline = ramSparkline
            stateLock.unlock()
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
            netSparkline.push(totalKBS)
            metrics.netSparkline = netSparkline
            stateLock.unlock()
        }

        if config.showPing {
            stateLock.lock()
            metrics.pingMS = latestPingMS
            if let ping = latestPingMS, ping >= 0, lastPingResultTime > lastRecordedPingTime {
                pingSparkline.push(Float(ping))
                lastRecordedPingTime = lastPingResultTime
            }
            metrics.pingSparkline = pingSparkline
            stateLock.unlock()

            triggerTCPPingIfNeeded(host: config.pingHost, port: config.pingPort, now: now)
        } else {
            cancelActivePing()
            stateLock.lock()
            latestPingMS = nil
            metrics.pingSparkline = pingSparkline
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

    // MARK: - Accurate RAM (host_statistics64 + Jetsam + task_vm_info)

    private func readAccurateRAM() -> (usedMB: Double, usedPercent: Double, wiredMB: Double, compressedMB: Double) {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )

        let kr = withUnsafeMutablePointer(to: &vmStats) { statsPtr in
            statsPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        guard kr == KERN_SUCCESS else {
            // Fallback using Jetsam headroom vs total RAM if host_statistics64 fails.
            let avail = Self.readAvailableMemoryMB()
            let used = max(0, totalPhysicalRAMMB - avail)
            let pct = totalPhysicalRAMMB > 0 ? min(100, (used / totalPhysicalRAMMB) * 100.0) : 0
            return (used, pct, 0, 0)
        }

        let pageSize = cachedPageSize
        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let anonPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0
        let wiredPages = UInt64(vmStats.wire_count)
        let compressedPages = UInt64(vmStats.compressor_page_count)

        // Matches Apple Activity Monitor / Xcode memory accounting:
        // App Memory (internal - purgeable) + Wired + Compressed.
        let usedBytes = (anonPages &+ wiredPages &+ compressedPages) &* pageSize
        let wiredBytes = wiredPages &* pageSize
        let compressedBytes = compressedPages &* pageSize

        let usedMB = Double(usedBytes) / Self.bytesPerMB
        let wiredMB = Double(wiredBytes) / Self.bytesPerMB
        let compressedMB = Double(compressedBytes) / Self.bytesPerMB
        let pct = totalPhysicalRAMMB > 0 ? min(100.0, max(0.0, (usedMB / totalPhysicalRAMMB) * 100.0)) : 0

        return (usedMB, pct, wiredMB, compressedMB)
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

    // MARK: - CPU Usage (host_processor_info with sandboxed task_threads fallback)

    private func sampleCPUUsage() -> (percent: Double, source: CPUSource) {
        if let sysPercent = readSystemCPUPercent() {
            return (sysPercent, .system)
        }
        if let appPercent = readAppCPUPercent() {
            return (appPercent, .app)
        }
        return (0, .unavailable)
    }

    private func readSystemCPUPercent() -> Double? {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )

        guard kr == KERN_SUCCESS, let info = cpuInfo, numCPUs > 0 else {
            return nil
        }

        // Always release the Mach VM buffer allocated by host_processor_info.
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0

        let cpuCount = Int(numCPUs)
        let stateCount = Int(CPU_STATE_MAX)
        for i in 0..<cpuCount {
            let base = i * stateCount
            user &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            system &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            idle &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            nice &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }

        let current = CPUTickSnapshot(user: user, system: system, idle: idle, nice: nice)

        stateLock.lock()
        let prev = previousCPUTicks
        previousCPUTicks = current
        stateLock.unlock()

        guard let previous = prev else { return 0 }

        let totalDelta = current.total &- previous.total
        guard totalDelta > 0 else { return 0 }
        let activeDelta = current.active &- previous.active

        return min(100.0, max(0.0, (Double(activeDelta) / Double(totalDelta)) * 100.0))
    }

    /// Fallback for sandboxed iOS devices where host_processor_info is blocked.
    private func readAppCPUPercent() -> Double? {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0

        let kr = task_threads(mach_task_self_, &threadList, &threadCount)
        guard kr == KERN_SUCCESS, let threads = threadList else { return nil }

        defer {
            let count = Int(threadCount)
            for i in 0..<count {
                mach_port_deallocate(mach_task_self_, threads[i])
            }
            let size = vm_size_t(threadCount) * vm_size_t(MemoryLayout<thread_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), size)
        }

        var totalUsage: Double = 0
        var info = thread_basic_info()
        let baseCount = mach_msg_type_number_t(THREAD_INFO_MAX)

        for i in 0..<Int(threadCount) {
            var infoCount = baseCount
            let tkr = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { intPtr in
                    thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), intPtr, &infoCount)
                }
            }
            guard tkr == KERN_SUCCESS else { continue }
            if (info.flags & TH_FLAGS_IDLE) == 0 {
                totalUsage += (Double(info.cpu_usage) / Double(TH_USAGE_SCALE)) * 100.0
            }
        }

        return min(100.0, max(0.0, totalUsage))
    }

    // MARK: - Network Byte Deltas (getifaddrs)

    private func sampleNetworkRates(now: CFTimeInterval) -> (rx: Double, tx: Double) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return (0, 0)
        }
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

            // Avoid probing more often than once per second even at 2–4 fps.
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
        lastPingResultTime = CACurrentMediaTime()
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
