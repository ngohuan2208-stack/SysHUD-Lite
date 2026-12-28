//
//  HUDSettings.swift
//  SysHUD Lite
//
//  BY WIOOS28 / Huân Ngô
//

import CoreGraphics
import Foundation
import SwiftUI

/// Fixed low-memory HUD canvas presets for CoreGraphics PiP rendering.
enum HUDLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case wide
    case compact

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wide: return "Wide"
        case .compact: return "Compact"
        }
    }

    var pixelSize: CGSize {
        switch self {
        case .wide: return CGSize(width: 320, height: 110)
        case .compact: return CGSize(width: 200, height: 140)
        }
    }

    var dimensionLabel: String {
        switch self {
        case .wide: return "320×110"
        case .compact: return "200×140"
        }
    }
}

/// Low-overhead refresh rates keeping CPU and Jetsam pressure minimal.
enum RefreshRateOption: Double, CaseIterable, Identifiable, Sendable {
    case twoSeconds = 0.5
    case oneSecond = 1.0
    case halfSecond = 2.0

    var id: Double { rawValue }

    /// Short label displayed in the segmented picker.
    var shortLabel: String {
        switch self {
        case .twoSeconds: return "2s"
        case .oneSecond: return "1s"
        case .halfSecond: return "0.5s"
        }
    }

    var fpsLabel: String {
        switch self {
        case .twoSeconds: return "0.5 fps"
        case .oneSecond: return "1 fps"
        case .halfSecond: return "2 fps"
        }
    }

    var intervalSeconds: TimeInterval {
        1.0 / rawValue
    }
}

/// Immutable value snapshot passed to MetricsCollector and HUDRenderer
/// so background utility queues never touch SwiftUI property wrappers.
struct HUDRenderConfig: Equatable, Sendable {
    var showRAM: Bool
    var showThermal: Bool
    var showNetwork: Bool
    var showPing: Bool
    var showBattery: Bool
    var layoutMode: HUDLayoutMode
    var refreshRate: RefreshRateOption
    var pingHost: String
    var pingPort: UInt16

    var enabledCount: Int {
        var count = 0
        if showRAM { count += 1 }
        if showThermal { count += 1 }
        if showNetwork { count += 1 }
        if showPing { count += 1 }
        if showBattery { count += 1 }
        return count
    }
}

/// Persistent user configuration backed by @AppStorage.
final class HUDSettings: ObservableObject {
    @AppStorage("syshud.showRAM") var showRAM: Bool = true
    @AppStorage("syshud.showThermal") var showThermal: Bool = true
    @AppStorage("syshud.showNetwork") var showNetwork: Bool = true
    @AppStorage("syshud.showPing") var showPing: Bool = true
    @AppStorage("syshud.showBattery") var showBattery: Bool = true

    @AppStorage("syshud.refreshRateFPS") var refreshRateFPS: Double = RefreshRateOption.oneSecond.rawValue
    @AppStorage("syshud.layoutMode") var layoutModeRaw: String = HUDLayoutMode.wide.rawValue
    @AppStorage("syshud.pingTarget") var pingTarget: String = "1.1.1.1:443"

    static let defaultPingHost = "1.1.1.1"
    static let defaultPingPort: UInt16 = 443

    var layoutMode: HUDLayoutMode {
        get { HUDLayoutMode(rawValue: layoutModeRaw) ?? .wide }
        set { layoutModeRaw = newValue.rawValue }
    }

    var refreshRate: RefreshRateOption {
        get { RefreshRateOption(rawValue: refreshRateFPS) ?? .oneSecond }
        set { refreshRateFPS = newValue.rawValue }
    }

    /// Parses "host:port" or "[ipv6]:port". Falls back to port 443 if omitted.
    var parsedPingTarget: (host: String, port: UInt16)? {
        let trimmed = pingTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Handle bracketed IPv6 e.g. [2606:4700:4700::1111]:443
        if trimmed.hasPrefix("[") {
            guard let closingBracket = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closingBracket])
            guard !host.isEmpty else { return nil }
            let remainder = trimmed[trimmed.index(after: closingBracket)...]
            if remainder.isEmpty {
                return (host, Self.defaultPingPort)
            }
            guard remainder.hasPrefix(":"),
                  let port = UInt16(remainder.dropFirst()),
                  port > 0 else { return nil }
            return (host, port)
        }

        // Standard host or host:port
        if let colonIndex = trimmed.lastIndex(of: ":") {
            let host = String(trimmed[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            let portText = String(trimmed[trimmed.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
            guard !host.isEmpty,
                  let port = UInt16(portText),
                  port > 0 else { return nil }
            return (host, port)
        }

        return (trimmed, Self.defaultPingPort)
    }

    var isPingTargetValid: Bool {
        parsedPingTarget != nil
    }

    /// Thread-safe snapshot of current settings for background sampling and rendering.
    func makeRenderConfig() -> HUDRenderConfig {
        let target = parsedPingTarget ?? (Self.defaultPingHost, Self.defaultPingPort)
        return HUDRenderConfig(
            showRAM: showRAM,
            showThermal: showThermal,
            showNetwork: showNetwork,
            showPing: showPing,
            showBattery: showBattery,
            layoutMode: layoutMode,
            refreshRate: refreshRate,
            pingHost: target.host,
            pingPort: target.port
        )
    }
}
