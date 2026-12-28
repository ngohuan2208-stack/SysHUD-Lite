//
//  ContentView.swift
//  SysHUD Lite
//
//  BY WIOOS28 / Huân Ngô
//

import PhotosUI
import SwiftUI

struct ContentView: View {
    @ObservedObject var settings: HUDSettings
    @ObservedObject var pipManager: PiPManager
    @FocusState private var isPingFieldFocused: Bool
    @State private var selectedPhotoItem: PhotosPickerItem?

    // Obsidian glass palette
    private let bgCanvas = Color(red: 7/255, green: 9/255, blue: 14/255)
    private let cardSurface = Color(red: 16/255, green: 20/255, blue: 29/255)
    private let cardBorder = Color.white.opacity(0.09)
    private let accentGreen = Color(red: 48/255, green: 209/255, blue: 88/255)
    private let accentAmber = Color(red: 255/255, green: 214/255, blue: 10/255)
    private let accentRed = Color(red: 255/255, green: 69/255, blue: 58/255)
    private let accentCyan = Color(red: 100/255, green: 210/255, blue: 255/255)
    private let accentPurple = Color(red: 191/255, green: 90/255, blue: 242/255)

    var body: some View {
        NavigationStack {
            ZStack {
                // Subtle ambient glow behind the dashboard
                bgCanvas.ignoresSafeArea()
                RadialGradient(
                    colors: [accentCyan.opacity(0.09), accentPurple.opacity(0.06), .clear],
                    center: .top,
                    startRadius: 20,
                    endRadius: 380
                )
                .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        headerRow
                        previewCard
                        liveStatsStrip
                        primaryActionButton
                        if let message = pipManager.statusMessage {
                            statusBanner(message)
                        }
                        themeStudioCard
                        layoutAndRateCard
                        metricsToggleCard
                        pingTargetCard
                        footerCredit
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                }
            }
            .navigationBarHidden(true)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Xong") {
                        isPingFieldFocused = false
                    }
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                }
            }
        }
        .preferredColorScheme(.dark)
        // iOS 16-compatible single-argument onChange modifiers
        .onChange(of: settings.showCPU) { _ in syncConfig() }
        .onChange(of: settings.showRAM) { _ in syncConfig() }
        .onChange(of: settings.showThermal) { _ in syncConfig() }
        .onChange(of: settings.showNetwork) { _ in syncConfig() }
        .onChange(of: settings.showPing) { _ in syncConfig() }
        .onChange(of: settings.showBattery) { _ in syncConfig() }
        .onChange(of: settings.refreshRateFPS) { _ in syncConfig() }
        .onChange(of: settings.layoutModeRaw) { _ in syncConfig() }
        .onChange(of: settings.themeRaw) { _ in syncConfig() }
        .onChange(of: settings.animatedBackground) { _ in syncConfig() }
        .onChange(of: settings.backgroundDimOpacity) { _ in syncConfig() }
        .onChange(of: settings.pingTarget) { _ in syncConfig() }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    pipManager.setCustomBackgroundImage(data: data)
                    await MainActor.run {
                        settings.theme = .customPhoto
                        syncConfig()
                    }
                }
            }
        }
    }

    // MARK: - Header & Self-Footprint Badge

    private var headerRow: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(pipManager.isPiPActive ? accentGreen : accentCyan.opacity(0.65))
                        .frame(width: 9, height: 9)
                        .shadow(color: (pipManager.isPiPActive ? accentGreen : accentCyan).opacity(0.65), radius: 5)
                    Text("SysHUD Lite")
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                    Text("v1.1")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(accentCyan)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accentCyan.opacity(0.14))
                        .cornerRadius(5)
                }
                Text("PiP Hardware Telemetry · iOS 16+")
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
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.45))
            Text(mb > 0 ? String(format: "%.1f MB", mb) : "-- MB")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundColor(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(color.opacity(0.4), lineWidth: 1)
        )
        .cornerRadius(9)
    }

    // MARK: - Live PiP Preview Card

    private var previewCard: some View {
        let layout = settings.layoutMode
        let aspect = layout.pixelSize.width / layout.pixelSize.height

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("XEM TRƯỚC PIP TRỰC TIẾP")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.55))
                Spacer()
                Text("\(layout.displayName.uppercased()) · \(layout.dimensionLabel) · \(settings.refreshRate.fpsLabel)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(accentCyan.opacity(0.9))
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 18/255, green: 24/255, blue: 38/255),
                                Color(red: 10/255, green: 12/255, blue: 18/255)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                // Genuine AVSampleBufferDisplayLayer rendered by HUDRenderer (CoreGraphics).
                PiPViewRepresentable { layer in
                    pipManager.attach(displayLayer: layer)
                }
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: layout == .compact ? 210 : 330)
                .padding(.vertical, 10)
                .padding(.horizontal, 8)

                if pipManager.isPiPActive {
                    VStack {
                        HStack {
                            Spacer()
                            Text("ĐANG CHẠY PIP")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(accentGreen)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.75))
                                .cornerRadius(6)
                        }
                        Spacer()
                    }
                    .padding(10)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: layout == .grid4 ? 184 : (layout == .wide ? 136 : 164))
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

    // MARK: - 4-Stat Quick Telemetry Strip

    private var liveStatsStrip: some View {
        let m = pipManager.latestMetrics

        return HStack(spacing: 8) {
            miniStatChip(
                label: "CPU \(m.cpuSource.rawValue)",
                value: String(format: "%.0f%%", m.cpuPercent),
                color: m.cpuPercent >= 80 ? accentRed : (m.cpuPercent >= 50 ? accentAmber : accentGreen)
            )
            miniStatChip(
                label: "RAM DÙNG",
                value: String(format: "%.0f%%", m.usedRAMPercent),
                color: m.usedRAMPercent >= 85 ? accentRed : (m.usedRAMPercent >= 70 ? accentAmber : accentCyan)
            )
            miniStatChip(
                label: "JETSAM",
                value: HUDMetrics.formatMemoryShort(m.availableRAMMB),
                color: m.availableRAMMB > 0 && m.availableRAMMB < 200 ? accentRed : accentGreen
            )
            miniStatChip(
                label: "PING",
                value: pingSummaryShort(m.pingMS),
                color: (m.pingMS ?? 999) < 0 ? accentRed : ((m.pingMS ?? 0) > 120 ? accentAmber : accentGreen)
            )
        }
    }

    private func miniStatChip(label: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.45))
            Text(value)
                .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                .foregroundColor(color)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(cardSurface)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(color.opacity(0.25), lineWidth: 1)
        )
        .cornerRadius(10)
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
            .cornerRadius(13)
            .shadow(color: isDisabled ? .clear : (isActive ? accentRed : accentGreen).opacity(0.28), radius: 10, y: 3)
        }
        .disabled(isDisabled)
    }

    private var buttonTitle: String {
        if !pipManager.isPiPSupported {
            return "PiP không hỗ trợ trên Simulator"
        }
        return pipManager.isPiPActive ? "Dừng PiP HUD" : "Bật PiP HUD nổi"
    }

    private var buttonBackground: some ShapeStyle {
        if !pipManager.isPiPSupported {
            return LinearGradient(colors: [Color.white.opacity(0.08), Color.white.opacity(0.06)], startPoint: .leading, endPoint: .trailing)
        }
        if pipManager.isPiPActive {
            return LinearGradient(colors: [accentRed, accentRed.opacity(0.82)], startPoint: .leading, endPoint: .trailing)
        }
        return LinearGradient(colors: [accentGreen, Color(red: 46/255, green: 213/255, blue: 158/255)], startPoint: .leading, endPoint: .trailing)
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

    // MARK: - Theme & Dynamic Background Studio

    private var themeStudioCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("HÌNH NỀN & CHỦ ĐỀ PIP")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.55))
                Spacer()
                if settings.theme.isDynamicCapable {
                    Text(settings.animatedBackground ? "ĐỘNG" : "TĨNH")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(settings.animatedBackground ? accentCyan : .white.opacity(0.45))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accentCyan.opacity(settings.animatedBackground ? 0.14 : 0.05))
                        .cornerRadius(4)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    ForEach(HUDTheme.allCases) { theme in
                        themeSwatchButton(theme)
                    }
                }
                .padding(.vertical, 2)
            }

            if settings.theme.isDynamicCapable {
                Toggle(isOn: $settings.animatedBackground) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Hiệu ứng nền động")
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white)
                        Text("Aurora / Cyber Grid / Pulse Radar / Sunset")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(.white.opacity(0.45))
                    }
                }
                .tint(accentCyan)
            }

            Divider().background(Color.white.opacity(0.07))

            // Custom Photo Picker (iOS 16+ out-of-process picker, no permission prompt needed)
            HStack(spacing: 10) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                    HStack(spacing: 7) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 13, weight: .semibold))
                        Text(pipManager.hasCustomBackground ? "Đổi ảnh nền PiP" : "Chọn ảnh nền PiP")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.09))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(settings.theme == .customPhoto ? accentCyan.opacity(0.6) : cardBorder, lineWidth: 1)
                    )
                    .cornerRadius(9)
                }

                if pipManager.hasCustomBackground {
                    Button {
                        pipManager.clearCustomBackgroundImage()
                        if settings.theme == .customPhoto {
                            settings.theme = .aurora
                            syncConfig()
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(accentRed)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(accentRed.opacity(0.14))
                            .cornerRadius(9)
                    }
                }
            }

            if settings.theme == .customPhoto {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Độ tối lớp phủ chữ")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.7))
                        Spacer()
                        Text("\(Int((settings.backgroundDimOpacity * 100).rounded()))%")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(accentCyan)
                    }
                    Slider(value: $settings.backgroundDimOpacity, in: 0.15...0.85, step: 0.05)
                        .tint(accentCyan)
                }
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

    private func themeSwatchButton(_ theme: HUDTheme) -> some View {
        let isSelected = settings.theme == theme

        return Button {
            settings.theme = theme
            syncConfig()
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    LinearGradient(
                        colors: theme.previewColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(width: 68, height: 38)
                    .cornerRadius(8)

                    if theme == .customPhoto {
                        Image(systemName: pipManager.hasCustomBackground ? "checkmark.circle.fill" : "photo")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(pipManager.hasCustomBackground ? accentGreen : .white.opacity(0.75))
                    } else if theme.isDynamicCapable {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.75))
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isSelected ? accentCyan : Color.white.opacity(0.14), lineWidth: isSelected ? 2 : 1)
                )

                Text(theme.displayName)
                    .font(.system(size: 9.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                    .foregroundColor(isSelected ? accentCyan : .white.opacity(0.7))
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Refresh Rate & Layout Controls

    private var layoutAndRateCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("BỐ CỤC KHUNG HUD")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                    Spacer()
                    Text("\(settings.layoutMode.shortTitle) · \(settings.layoutMode.dimensionLabel)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                }

                Picker("HUD Layout", selection: Binding(
                    get: { settings.layoutMode },
                    set: { settings.layoutMode = $0 }
                )) {
                    ForEach(HUDLayoutMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Divider().background(Color.white.opacity(0.08))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("TỐC ĐỘ LÀM MỚI")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                    Spacer()
                    Text(settings.refreshRate.fpsLabel)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(settings.refreshRate == .quarterSecond ? accentAmber : accentGreen)
                }

                Picker("Refresh Rate", selection: Binding(
                    get: { settings.refreshRate },
                    set: { settings.refreshRate = $0 }
                )) {
                    ForEach(RefreshRateOption.allCases) { option in
                        Text(option.shortLabel).tag(option)
                    }
                }
                .pickerStyle(.segmented)

                Text("Mặc định 1s (1 fps) tối ưu pin & chống Jetsam. Chọn 0.25s (4 fps) khi muốn nền động mượt hơn.")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(.white.opacity(0.4))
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
            Text("CHỈ SỐ HIỂN THỊ")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.55))
                .padding(.bottom, 2)

            metricToggleRow(
                title: "CPU Usage",
                subtitle: "\(m.cpuSource.rawValue) · \(m.cpuCores) nhân",
                liveValue: String(format: "%.0f%%", m.cpuPercent),
                isOn: $settings.showCPU
            )
            rowDivider

            metricToggleRow(
                title: "RAM Chuẩn + Jetsam",
                subtitle: "Wired \(HUDMetrics.formatMemoryShort(m.wiredRAMMB)) · Nén \(HUDMetrics.formatMemoryShort(m.compressedRAMMB))",
                liveValue: "\(HUDMetrics.formatMemoryShort(m.usedRAMMB))/\(HUDMetrics.formatMemoryShort(m.totalRAMMB))",
                isOn: $settings.showRAM
            )
            rowDivider

            metricToggleRow(
                title: "Nhiệt độ / Thermal",
                subtitle: m.isLowPowerMode ? "Tiết kiệm pin ĐANG BẬT" : "ProcessInfo thermalState",
                liveValue: m.thermalState.fullLabel,
                isOn: $settings.showThermal
            )
            rowDivider

            metricToggleRow(
                title: "Tốc độ mạng",
                subtitle: "en0 / pdp_ip0 / utun*",
                liveValue: "↓\(HUDMetrics.formatBytesPerSec(m.rxBytesPerSec)) ↑\(HUDMetrics.formatBytesPerSec(m.txBytesPerSec))",
                isOn: $settings.showNetwork
            )
            rowDivider

            metricToggleRow(
                title: "TCP Ping",
                subtitle: "NWConnection (timeout 2s)",
                liveValue: pingSummary(m.pingMS),
                isOn: $settings.showPing
            )
            rowDivider

            metricToggleRow(
                title: "Pin / Battery",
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
                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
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
                Text("MÁY CHỦ PING (HOST:PORT)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.55))
                Spacer()
                if settings.showPing {
                    Text(settings.isPingTargetValid ? "HỢP LỆ" : "SAI")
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
                .foregroundColor(.white.opacity(0.8))
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.08))
                .cornerRadius(8)
            }

            Text("Chỉ hoạt động khi bật TCP Ping. Socket đóng ngay sau khi đo RTT hoặc timeout 2s.")
                .font(.system(size: 9.5, design: .monospaced))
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
            Text("Zero dependencies · CoreGraphics CVPixelBufferPool · 4-Tile Telemetry")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.38))
            Text("BY WIOOS28 / Huân Ngô")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.5))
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

    private func pingSummaryShort(_ pingMS: Int?) -> String {
        guard let ping = pingMS else { return "--" }
        return ping < 0 ? "TO" : "\(ping)ms"
    }

    private func batterySummary(_ metrics: HUDMetrics) -> String {
        guard let pct = metrics.batteryPercent else { return "--%" }
        return metrics.isCharging ? "⚡\(pct)%" : "\(pct)%"
    }
}
