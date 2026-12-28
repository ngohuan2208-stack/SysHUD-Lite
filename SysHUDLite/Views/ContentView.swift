//
//  ContentView.swift
//  SysHUD Lite
//
//  BY WIOOS28 / Huân Ngô
//

import SwiftUI

struct ContentView: View {
    @ObservedObject var settings: HUDSettings
    @ObservedObject var pipManager: PiPManager
    @FocusState private var isPingFieldFocused: Bool

    // Obsidian palette matching the PiP HUD surface
    private let bgCanvas = Color(red: 9/255, green: 11/255, blue: 15/255)
    private let cardSurface = Color(red: 18/255, green: 22/255, blue: 30/255)
    private let cardBorder = Color.white.opacity(0.08)
    private let accentGreen = Color(red: 48/255, green: 209/255, blue: 88/255)
    private let accentAmber = Color(red: 255/255, green: 214/255, blue: 10/255)
    private let accentRed = Color(red: 255/255, green: 69/255, blue: 58/255)
    private let accentCyan = Color(red: 100/255, green: 210/255, blue: 255/255)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    headerRow
                    previewCard
                    primaryActionButton
                    if let message = pipManager.statusMessage {
                        statusBanner(message)
                    }
                    layoutAndRateCard
                    metricsToggleCard
                    pingTargetCard
                    footerCredit
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(bgCanvas.ignoresSafeArea())
            .navigationBarHidden(true)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        isPingFieldFocused = false
                    }
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                }
            }
        }
        .preferredColorScheme(.dark)
        // Propagate @AppStorage changes to PiPManager using iOS 16-compatible onChange.
        .onChange(of: settings.showRAM) { _ in syncConfig() }
        .onChange(of: settings.showThermal) { _ in syncConfig() }
        .onChange(of: settings.showNetwork) { _ in syncConfig() }
        .onChange(of: settings.showPing) { _ in syncConfig() }
        .onChange(of: settings.showBattery) { _ in syncConfig() }
        .onChange(of: settings.refreshRateFPS) { _ in syncConfig() }
        .onChange(of: settings.layoutModeRaw) { _ in syncConfig() }
        .onChange(of: settings.pingTarget) { _ in syncConfig() }
    }

    // MARK: - Header & Self-Footprint Badge

    private var headerRow: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(pipManager.isPiPActive ? accentGreen : Color.white.opacity(0.3))
                        .frame(width: 8, height: 8)
                    Text("SysHUD Lite")
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                }
                Text("PiP Hardware Monitor · iOS 16+")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.5))
            }

            Spacer()

            selfFootprintBadge
        }
        .padding(.top, 4)
    }

    private var selfFootprintBadge: some View {
        let mb = pipManager.latestMetrics.appFootprintMB
        let color: Color = mb < 15 ? accentGreen : (mb < 25 ? accentAmber : accentRed)

        return VStack(alignment: .trailing, spacing: 1) {
            Text("SELF RAM")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.45))
            Text(mb > 0 ? String(format: "%.1f MB", mb) : "-- MB")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundColor(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(color.opacity(0.35), lineWidth: 1)
        )
        .cornerRadius(8)
    }

    // MARK: - Live PiP Preview Card

    private var previewCard: some View {
        let layout = settings.layoutMode
        let aspect = layout.pixelSize.width / layout.pixelSize.height

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LIVE HUD PREVIEW")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.5))
                Spacer()
                Text("\(layout.displayName.uppercased()) · \(layout.dimensionLabel) · \(settings.refreshRate.fpsLabel)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(accentCyan.opacity(0.85))
            }

            ZStack {
                // Subtle checker/grid dark frame behind the translucent HUD
                RoundedRectangle(cornerRadius: 12)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 20/255, green: 26/255, blue: 38/255),
                                Color(red: 12/255, green: 14/255, blue: 20/255)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                // Genuine AVSampleBufferDisplayLayer output rendered by HUDRenderer (CoreGraphics).
                // Keeping it visible inside the preview card guarantees iOS inline-to-PiP auto-start works.
                PiPViewRepresentable { layer in
                    pipManager.attach(displayLayer: layer)
                }
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: layout == .wide ? 320 : 200)
                .padding(.vertical, 12)
                .padding(.horizontal, 8)

                if pipManager.isPiPActive {
                    VStack {
                        HStack {
                            Spacer()
                            Text("FLOATING IN PIP")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(accentGreen)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.7))
                                .cornerRadius(6)
                        }
                        Spacer()
                    }
                    .padding(10)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: layout == .wide ? 136 : 164)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(cardBorder, lineWidth: 1)
            )
            .cornerRadius(12)
        }
        .padding(14)
        .background(cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(cardBorder, lineWidth: 1)
        )
        .cornerRadius(14)
    }

    // MARK: - Primary PiP Action Button

    private var primaryActionButton: some View {
        let isActive = pipManager.isPiPActive
        let isDisabled = !pipManager.isPiPSupported

        return Button {
            isPingFieldFocused = false
            pipManager.togglePiP()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isActive ? "pip.exit" : "pip.enter")
                    .font(.system(size: 16, weight: .bold))
                Text(buttonTitle)
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
            }
            .foregroundColor(isDisabled ? .white.opacity(0.45) : (isActive ? .white : .black))
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(buttonBackground)
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isActive ? accentRed.opacity(0.5) : Color.clear, lineWidth: 1)
            )
        }
        .disabled(isDisabled)
    }

    private var buttonTitle: String {
        if !pipManager.isPiPSupported {
            return "PiP Unavailable on Simulator"
        }
        return pipManager.isPiPActive ? "Stop PiP HUD" : "Start PiP HUD"
    }

    private var buttonBackground: Color {
        if !pipManager.isPiPSupported {
            return Color.white.opacity(0.08)
        }
        return pipManager.isPiPActive ? accentRed.opacity(0.88) : accentGreen
    }

    private func statusBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(accentAmber)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(accentAmber.opacity(0.1))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(accentAmber.opacity(0.35), lineWidth: 1)
        )
        .cornerRadius(10)
    }

    // MARK: - Refresh Rate & Layout Controls

    private var layoutAndRateCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("HUD LAYOUT")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer()
                    Text(settings.layoutMode.dimensionLabel)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.4))
                }

                Picker("HUD Layout", selection: Binding(
                    get: { settings.layoutMode },
                    set: { settings.layoutMode = $0 }
                )) {
                    ForEach(HUDLayoutMode.allCases) { mode in
                        Text("\(mode.displayName) (\(mode.dimensionLabel))").tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Divider().background(Color.white.opacity(0.08))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("REFRESH RATE")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer()
                    Text("Default 1s · Low Jetsam")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.4))
                }

                Picker("Refresh Rate", selection: Binding(
                    get: { settings.refreshRate },
                    set: { settings.refreshRate = $0 }
                )) {
                    ForEach(RefreshRateOption.allCases) { option in
                        Text("\(option.shortLabel) · \(option.fpsLabel)").tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(14)
        .background(cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(cardBorder, lineWidth: 1)
        )
        .cornerRadius(14)
    }

    // MARK: - Metric Toggles Card

    private var metricsToggleCard: some View {
        let m = pipManager.latestMetrics

        return VStack(alignment: .leading, spacing: 8) {
            Text("METRICS")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.5))
                .padding(.bottom, 2)

            metricToggleRow(
                title: "RAM / Jetsam",
                subtitle: "os_proc_available_memory",
                liveValue: m.availableRAMMB > 0 ? String(format: "%.0f MB", m.availableRAMMB) : "--",
                isOn: $settings.showRAM
            )
            rowDivider

            metricToggleRow(
                title: "Thermal State",
                subtitle: m.isLowPowerMode ? "Low Power Mode ON" : "ProcessInfo thermalState",
                liveValue: m.thermalState.fullLabel,
                isOn: $settings.showThermal
            )
            rowDivider

            metricToggleRow(
                title: "Net Speed",
                subtitle: "en0 / pdp_ip0 / utun*",
                liveValue: "↓\(HUDMetrics.formatBytesPerSec(m.rxBytesPerSec)) ↑\(HUDMetrics.formatBytesPerSec(m.txBytesPerSec))",
                isOn: $settings.showNetwork
            )
            rowDivider

            metricToggleRow(
                title: "TCP Ping",
                subtitle: "NWConnection (2s timeout)",
                liveValue: pingSummary(m.pingMS),
                isOn: $settings.showPing
            )
            rowDivider

            metricToggleRow(
                title: "Battery",
                subtitle: "UIDevice batteryLevel",
                liveValue: batterySummary(m),
                isOn: $settings.showBattery
            )
        }
        .padding(14)
        .background(cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(cardBorder, lineWidth: 1)
        )
        .cornerRadius(14)
    }

    private func metricToggleRow(
        title: String,
        subtitle: String,
        liveValue: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                    Text(subtitle)
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                }
                Spacer(minLength: 8)
                if isOn.wrappedValue {
                    Text(liveValue)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(accentCyan)
                }
            }
        }
        .tint(accentGreen)
    }

    private var rowDivider: some View {
        Divider().background(Color.white.opacity(0.06))
    }

    // MARK: - Ping Target Card

    private var pingTargetCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PING TARGET (HOST:PORT)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.5))
                Spacer()
                if settings.showPing {
                    Text(settings.isPingTargetValid ? "VALID" : "INVALID")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(settings.isPingTargetValid ? accentGreen : accentRed)
                }
            }

            HStack(spacing: 8) {
                TextField("1.1.1.1:443", text: $settings.pingTarget)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundColor(.white)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .focused($isPingFieldFocused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.35))
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(settings.isPingTargetValid ? cardBorder : accentRed.opacity(0.55), lineWidth: 1)
                    )

                Button("Reset") {
                    settings.pingTarget = "1.1.1.1:443"
                }
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.08))
                .cornerRadius(8)
            }

            Text("Only active when TCP Ping is enabled. Sockets close immediately after RTT or 2s timeout.")
                .font(.system(size: 10, weight: .regular, design: .monospaced))
                .foregroundColor(.white.opacity(0.4))
        }
        .padding(14)
        .background(cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(cardBorder, lineWidth: 1)
        )
        .cornerRadius(14)
        .opacity(settings.showPing ? 1.0 : 0.55)
    }

    // MARK: - Footer

    private var footerCredit: some View {
        VStack(spacing: 3) {
            Text("Zero dependencies · CoreGraphics CVPixelBufferPool · <15 MB target")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.38))
            Text("BY WIOOS28 / Huân Ngô")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.48))
        }
        .padding(.top, 4)
    }

    // MARK: - Helpers

    private func syncConfig() {
        pipManager.updateConfig(settings.makeRenderConfig())
    }

    private func pingSummary(_ pingMS: Int?) -> String {
        guard let ping = pingMS else { return "--" }
        return ping < 0 ? "Timeout" : "\(ping) ms"
    }

    private func batterySummary(_ metrics: HUDMetrics) -> String {
        guard let pct = metrics.batteryPercent else { return "--%" }
        return metrics.isCharging ? "⚡\(pct)%" : "\(pct)%"
    }
}
