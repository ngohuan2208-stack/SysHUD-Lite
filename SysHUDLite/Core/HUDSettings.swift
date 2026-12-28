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
    case grid4
    case wide
    case compact

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .grid4: return "4-Ô"
        case .wide: return "Wide"
        case .compact: return "Compact"
        }
    }

    var shortTitle: String {
        switch self {
        case .grid4: return "4-Tile Grid"
        case .wide: return "Wide Bar"
        case .compact: return "Compact Box"
        }
    }

    var pixelSize: CGSize {
        switch self {
        case .grid4: return CGSize(width: 320, height: 160)
        case .wide: return CGSize(width: 320, height: 110)
        case .compact: return CGSize(width: 200, height: 140)
        }
    }

    var dimensionLabel: String {
        switch self {
        case .grid4: return "320×160"
        case .wide: return "320×110"
        case .compact: return "200×140"
        }
    }
}

/// Procedural & photo background themes rendered directly in CoreGraphics.
enum HUDTheme: String, CaseIterable, Identifiable, Sendable {
    case obsidian
    case aurora
    case cyberGrid
    case pulseRadar
    case sunsetNeon
    case customPhoto

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .obsidian: return "Obsidian"
        case .aurora: return "Aurora"
        case .cyberGrid: return "Cyber Grid"
        case .pulseRadar: return "Pulse"
        case .sunsetNeon: return "Sunset"
        case .customPhoto: return "Ảnh nền"
        }
    }

    var isDynamicCapable: Bool {
        switch self {
        case .aurora, .cyberGrid, .pulseRadar, .sunsetNeon:
            return true
        case .obsidian, .customPhoto:
            return false
        }
    }

    var previewColors: [Color] {
        switch self {
        case .obsidian:
            return [Color(red: 11/255, green: 13/255, blue: 18/255), Color(red: 22/255, green: 26/255, blue: 36/255)]
        case .aurora:
            return [Color(red: 12/255, green: 42/255, blue: 62/255), Color(red: 28/255, green: 18/255, blue: 64/255), Color(red: 12/255, green: 68/255, blue: 58/255)]
        case .cyberGrid:
            return [Color(red: 7/255, green: 14/255, blue: 28/255), Color(red: 10/255, green: 38/255, blue: 62/255)]
        case .pulseRadar:
            return [Color(red: 14/255, green: 16/255, blue: 26/255), Color(red: 18/255, green: 52/255, blue: 42/255)]
        case .sunsetNeon:
            return [Color(red: 46/255, green: 14/255, blue: 54/255), Color(red: 88/255, green: 24/255, blue: 68/255), Color(red: 36/255, green: 18/255, blue: 56/255)]
        case .customPhoto:
            return [Color(red: 28/255, green: 34/255, blue: 46/255), Color(red: 14/255, green: 18/255, blue: 28/255)]
        }
    }
}

/// Low-overhead refresh rates keeping CPU and Jetsam pressure minimal.
enum RefreshRateOption: Double, CaseIterable, Identifiable, Sendable {
    case twoSeconds = 0.5
    case oneSecond = 1.0
    case halfSecond = 2.0
    case quarterSecond = 4.0

    var id: Double { rawValue }

    var shortLabel: String {
        switch self {
        case .twoSeconds: return "2s"
        case .oneSecond: return "1s"
        case .halfSecond: return "0.5s"
        case .quarterSecond: return "0.25s"
        }
    }

    var fpsLabel: String {
        switch self {
        case .twoSeconds: return "0.5 fps"
        case .oneSecond: return "1 fps"
        case .halfSecond: return "2 fps"
        case .quarterSecond: return "4 fps"
        }
    }

    var intervalSeconds: TimeInterval {
        1.0 / rawValue
    }
}

/// Immutable value snapshot passed to MetricsCollector and HUDRenderer
/// so background utility queues never touch SwiftUI property wrappers.
struct HUDRenderConfig: Equatable, Sendable {
    var showCPU: Bool
    var showRAM: Bool
    var showThermal: Bool
    var showNetwork: Bool
    var showPing: Bool
    var showBattery: Bool
    var layoutMode: HUDLayoutMode
    var refreshRate: RefreshRateOption
    var theme: HUDTheme
    var animatedBackground: Bool
    var backgroundDimOpacity: Double
    var pingHost: String
    var pingPort: UInt16

    var enabledCount: Int {
        var count = 0
        if showCPU { count += 1 }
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
    @AppStorage("syshud.showCPU") var showCPU: Bool = true
    @AppStorage("syshud.showRAM") var showRAM: Bool = true
    @AppStorage("syshud.showThermal") var showThermal: Bool = true
    @AppStorage("syshud.showNetwork") var showNetwork: Bool = true
    @AppStorage("syshud.showPing") var showPing: Bool = true
    @AppStorage("syshud.showBattery") var showBattery: Bool = true

    @AppStorage("syshud.refreshRateFPS") var refreshRateFPS: Double = RefreshRateOption.oneSecond.rawValue
    @AppStorage("syshud.layoutMode") var layoutModeRaw: String = HUDLayoutMode.grid4.rawValue
    @AppStorage("syshud.theme") var themeRaw: String = HUDTheme.aurora.rawValue
    @AppStorage("syshud.animatedBackground") var animatedBackground: Bool = true
    @AppStorage("syshud.backgroundDimOpacity") var backgroundDimOpacity: Double = 0.42
    @AppStorage("syshud.pingTarget") var pingTarget: String = "1.1.1.1:443"

    static let defaultPingHost = "1.1.1.1"
    static let defaultPingPort: UInt16 = 443

    var layoutMode: HUDLayoutMode {
        get { HUDLayoutMode(rawValue: layoutModeRaw) ?? .grid4 }
        set { layoutModeRaw = newValue.rawValue }
    }

    var theme: HUDTheme {
        get { HUDTheme(rawValue: themeRaw) ?? .aurora }
        set { themeRaw = newValue.rawValue }
    }

    var refreshRate: RefreshRateOption {
        get { RefreshRateOption(rawValue: refreshRateFPS) ?? .oneSecond }
        set { refreshRateFPS = newValue.rawValue }
    }

    /// Parses "host:port" or "[ipv6]:port". Falls back to port 443 if omitted.
    var parsedPingTarget: (host: String, port: UInt16)? {
        let trimmed = pingTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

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
            showCPU: showCPU,
            showRAM: showRAM,
            showThermal: showThermal,
            showNetwork: showNetwork,
            showPing: showPing,
            showBattery: showBattery,
            layoutMode: layoutMode,
            refreshRate: refreshRate,
            theme: theme,
            animatedBackground: animatedBackground,
            backgroundDimOpacity: min(max(backgroundDimOpacity, 0.15), 0.85),
            pingHost: target.host,
            pingPort: target.port
        )
    }
}
