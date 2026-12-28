//
//  HUDRenderer.swift
//  SysHUD Lite
//
//  BY WIOOS28 / Huân Ngô
//

import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import Foundation
import UIKit

/// Zero-dependency CoreGraphics/CoreText renderer producing CMSampleBuffers
/// directly from a small, reusable CVPixelBufferPool.
///
/// Designed strictly for low memory footprint (< 15 MB resident in background):
/// - No SwiftUI ImageRenderer or UIGraphicsImageRenderer snapshots.
/// - Fixed canvas sizes (320×110 Wide, 200×140 Compact).
/// - Every frame render and CMSampleBuffer creation runs inside autoreleasepool.
final class HUDRenderer {
    private var pixelBufferPool: CVPixelBufferPool?
    private var formatDescription: CMVideoFormatDescription?
    private var activeLayout: HUDLayoutMode?

    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    // Palette: High-contrast obsidian (#0B0D12 @ 92%) + subtle system accents
    private let bgColor = UIColor(red: 11/255, green: 13/255, blue: 18/255, alpha: 0.92).cgColor
    private let cardBgColor = UIColor(white: 1.0, alpha: 0.055).cgColor
    private let borderColor = UIColor(white: 1.0, alpha: 0.14).cgColor
    private let dividerColor = UIColor(white: 1.0, alpha: 0.09).cgColor

    private let textPrimary = UIColor(red: 242/255, green: 244/255, blue: 248/255, alpha: 1.0)
    private let textMuted = UIColor(red: 142/255, green: 149/255, blue: 165/255, alpha: 1.0)
    private let greenColor = UIColor(red: 48/255, green: 209/255, blue: 88/255, alpha: 1.0)   // #30D158
    private let amberColor = UIColor(red: 255/255, green: 214/255, blue: 10/255, alpha: 1.0)  // #FFD60A
    private let redColor = UIColor(red: 255/255, green: 69/255, blue: 58/255, alpha: 1.0)     // #FF453A
    private let cyanColor = UIColor(red: 100/255, green: 210/255, blue: 255/255, alpha: 1.0)  // #64D2FF

    // Pre-allocated monospace fonts (reused across every frame)
    private let fontTitle = UIFont.monospacedSystemFont(ofSize: 9.0, weight: .bold)
    private let fontLabel = UIFont.monospacedSystemFont(ofSize: 8.5, weight: .semibold)
    private let fontValueLG = UIFont.monospacedSystemFont(ofSize: 16.0, weight: .bold)
    private let fontValueMD = UIFont.monospacedSystemFont(ofSize: 12.5, weight: .bold)
    private let fontValueSM = UIFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
    private let fontTiny = UIFont.monospacedSystemFont(ofSize: 8.0, weight: .medium)

    deinit {
        releasePool()
    }

    /// Drops the CVPixelBufferPool when PiP stops to reclaim backing surfaces immediately.
    func releasePool() {
        pixelBufferPool = nil
        formatDescription = nil
        activeLayout = nil
    }

    /// Renders a single HUD frame into a pooled CVPixelBuffer and wraps it as a CMSampleBuffer.
    func makeSampleBuffer(
        metrics: HUDMetrics,
        config: HUDRenderConfig,
        presentationTime: CMTime,
        duration: CMTime
    ) -> CMSampleBuffer? {
        return autoreleasepool {
            guard ensurePool(for: config.layoutMode),
                  let pool = pixelBufferPool else {
                return nil
            }

            var optionalBuffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &optionalBuffer)
            guard status == kCVReturnSuccess, let pixelBuffer = optionalBuffer else {
                // Recover gracefully without crashing on transient memory pressure.
                return nil
            }

            let lockStatus = CVPixelBufferLockBaseAddress(pixelBuffer, [])
            guard lockStatus == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

            guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
                return nil
            }

            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

            // Matches kCVPixelFormatType_32BGRA on little-endian ARM64/x86_64.
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let ctx = CGContext(
                data: baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return nil
            }

            // Clear previous pooled frame contents to transparent black before painting obsidian card.
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.textMatrix = .identity

            let size = CGSize(width: width, height: height)
            switch config.layoutMode {
            case .wide:
                drawWideBar(ctx: ctx, size: size, metrics: metrics, config: config)
            case .compact:
                drawCompactBox(ctx: ctx, size: size, metrics: metrics, config: config)
            }

            // Ensure CMVideoFormatDescription exists for the current pool geometry.
            if formatDescription == nil {
                var desc: CMVideoFormatDescription?
                let descStatus = CMVideoFormatDescriptionCreateForImageBuffer(
                    allocator: kCFAllocatorDefault,
                    imageBuffer: pixelBuffer,
                    formatDescriptionOut: &desc
                )
                guard descStatus == noErr else { return nil }
                formatDescription = desc
            }

            guard let formatDesc = formatDescription else { return nil }

            var timingInfo = CMSampleTimingInfo(
                duration: duration,
                presentationTimeStamp: presentationTime,
                decodeTimeStamp: .invalid
            )

            var sampleBuffer: CMSampleBuffer?
            let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescription: formatDesc,
                sampleTiming: &timingInfo,
                sampleBufferOut: &sampleBuffer
            )

            guard sampleStatus == noErr, let buffer = sampleBuffer else {
                return nil
            }

            // Tell AVSampleBufferDisplayLayer to display immediately without buffering.
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true) {
                let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }

            return buffer
        }
    }

    // MARK: - CVPixelBufferPool Management

    private func ensurePool(for layout: HUDLayoutMode) -> Bool {
        if activeLayout == layout && pixelBufferPool != nil {
            return true
        }

        releasePool()

        let size = layout.pixelSize
        let width = Int(size.width)
        let height = Int(size.height)

        let poolAttributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 2
        ]

        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]

        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttributes as CFDictionary,
            pixelBufferAttributes as CFDictionary,
            &pool
        )

        guard status == kCVReturnSuccess, let createdPool = pool else {
            return false
        }

        pixelBufferPool = createdPool
        activeLayout = layout
        return true
    }

    // MARK: - Wide Bar Layout (320 × 110, CoreGraphics bottom-left origin)

    private func drawWideBar(ctx: CGContext, size: CGSize, metrics: HUDMetrics, config: HUDRenderConfig) {
        let bounds = CGRect(origin: .zero, size: size)
        drawContainer(ctx: ctx, rect: bounds, cornerRadius: 12)

        let padX: CGFloat = 12
        let headerY: CGFloat = size.height - 20

        // Left header: live status dot + brand
        let statusColor = overallStatusColor(metrics: metrics, config: config)
        drawDot(ctx: ctx, center: CGPoint(x: padX + 3, y: headerY + 4.5), radius: 3, color: statusColor.cgColor)
        drawText("SYSHUD", font: fontTitle, color: textMuted, at: CGPoint(x: padX + 10, y: headerY), ctx: ctx)

        // Subtle self-footprint chip
        let fpText = String(format: "%.1fM", metrics.appFootprintMB)
        let fpColor = metrics.appFootprintMB < 15 ? greenColor : (metrics.appFootprintMB < 25 ? amberColor : redColor)
        drawText("APP \(fpText)", font: fontTiny, color: fpColor.withAlphaComponent(0.85), at: CGPoint(x: padX + 58, y: headerY + 0.5), ctx: ctx)

        // Right header: Thermal/LPM + Battery
        var rightCursor = size.width - padX
        if config.showBattery {
            let batText = batteryText(metrics: metrics)
            let batColor = batteryColor(metrics: metrics)
            let w = measureWidth(batText, font: fontValueSM)
            drawText(batText, font: fontValueSM, color: batColor, at: CGPoint(x: rightCursor - w, y: headerY - 0.5), ctx: ctx)
            rightCursor -= (w + 10)
        }

        if config.showThermal {
            let lpmSuffix = metrics.isLowPowerMode ? "·LPM" : ""
            let thermalText = "\(metrics.thermalState.label)\(lpmSuffix)"
            let tColor = thermalColor(metrics: metrics)
            let w = measureWidth(thermalText, font: fontValueSM)
            drawText(thermalText, font: fontValueSM, color: tColor, at: CGPoint(x: rightCursor - w, y: headerY - 0.5), ctx: ctx)
        }

        // Hairline header separator
        drawLine(
            ctx: ctx,
            from: CGPoint(x: padX, y: size.height - 26),
            to: CGPoint(x: size.width - padX, y: size.height - 26),
            color: dividerColor
        )

        // Body columns based on enabled primary metrics (RAM, Net, Ping)
        var columns: [String] = []
        if config.showRAM { columns.append("ram") }
        if config.showNetwork { columns.append("net") }
        if config.showPing { columns.append("ping") }

        let bodyRect = CGRect(x: padX, y: 10, width: size.width - padX * 2, height: size.height - 42)

        if columns.isEmpty {
            let msg = config.enabledCount == 0 ? "ALL METRICS OFF" : "MONITORING ACTIVE"
            let w = measureWidth(msg, font: fontLabel)
            drawText(msg, font: fontLabel, color: textMuted, at: CGPoint(x: (size.width - w) * 0.5, y: bodyRect.midY - 4), ctx: ctx)
            return
        }

        let colGap: CGFloat = 8
        let colWidth = (bodyRect.width - colGap * CGFloat(columns.count - 1)) / CGFloat(columns.count)

        for (index, key) in columns.enumerated() {
            let x = bodyRect.minX + CGFloat(index) * (colWidth + colGap)
            let cardRect = CGRect(x: x, y: bodyRect.minY, width: colWidth, height: bodyRect.height)
            drawRoundedRect(ctx: ctx, rect: cardRect, radius: 7, fill: cardBgColor, stroke: nil)

            switch key {
            case "ram":
                drawText("FREE RAM", font: fontLabel, color: textMuted, at: CGPoint(x: cardRect.minX + 7, y: cardRect.maxY - 14), ctx: ctx)
                let val = metrics.availableRAMMB > 0 ? String(format: "%.0f", metrics.availableRAMMB) : "--"
                let unitColor = ramColor(availableMB: metrics.availableRAMMB)
                drawText(val, font: fontValueLG, color: unitColor, at: CGPoint(x: cardRect.minX + 7, y: cardRect.minY + 26), ctx: ctx)
                let unitX = cardRect.minX + 9 + measureWidth(val, font: fontValueLG)
                drawText("MB", font: fontTiny, color: textMuted, at: CGPoint(x: unitX, y: cardRect.minY + 28), ctx: ctx)
                drawText("JETSAM", font: fontTiny, color: textMuted.withAlphaComponent(0.75), at: CGPoint(x: cardRect.minX + 7, y: cardRect.minY + 8), ctx: ctx)

            case "net":
                drawText("NET RX/TX", font: fontLabel, color: textMuted, at: CGPoint(x: cardRect.minX + 7, y: cardRect.maxY - 14), ctx: ctx)
                let rx = "↓\(HUDMetrics.formatBytesPerSec(metrics.rxBytesPerSec))"
                let tx = "↑\(HUDMetrics.formatBytesPerSec(metrics.txBytesPerSec))"
                drawText(rx, font: fontValueSM, color: cyanColor, at: CGPoint(x: cardRect.minX + 7, y: cardRect.minY + 34), ctx: ctx)
                drawText(tx, font: fontValueSM, color: textPrimary.withAlphaComponent(0.85), at: CGPoint(x: cardRect.minX + 7, y: cardRect.minY + 20), ctx: ctx)
                // Subtle 16-sample ring-buffer sparkline at the bottom of the net tile
                let sparkRect = CGRect(x: cardRect.minX + 7, y: cardRect.minY + 5, width: cardRect.width - 14, height: 11)
                drawSparkline(ctx: ctx, rect: sparkRect, buffer: metrics.netSparkline, color: cyanColor.withAlphaComponent(0.85).cgColor)

            case "ping":
                drawText("TCP PING", font: fontLabel, color: textMuted, at: CGPoint(x: cardRect.minX + 7, y: cardRect.maxY - 14), ctx: ctx)
                let pText = pingText(metrics: metrics)
                let pColor = pingColor(metrics: metrics)
                drawText(pText, font: fontValueLG, color: pColor, at: CGPoint(x: cardRect.minX + 7, y: cardRect.minY + 26), ctx: ctx)
                if let ping = metrics.pingMS, ping >= 0 {
                    let unitX = cardRect.minX + 9 + measureWidth(pText, font: fontValueLG)
                    drawText("ms", font: fontTiny, color: textMuted, at: CGPoint(x: unitX, y: cardRect.minY + 28), ctx: ctx)
                }
                let targetShort = "\(config.pingHost):\(config.pingPort)"
                let truncated = targetShort.count > 13 ? String(targetShort.prefix(12)) + "…" : targetShort
                drawText(truncated, font: fontTiny, color: textMuted.withAlphaComponent(0.75), at: CGPoint(x: cardRect.minX + 7, y: cardRect.minY + 8), ctx: ctx)

            default:
                break
            }
        }
    }

    // MARK: - Compact Box Layout (200 × 140, CoreGraphics bottom-left origin)

    private func drawCompactBox(ctx: CGContext, size: CGSize, metrics: HUDMetrics, config: HUDRenderConfig) {
        let bounds = CGRect(origin: .zero, size: size)
        drawContainer(ctx: ctx, rect: bounds, cornerRadius: 12)

        let padX: CGFloat = 11
        let headerY: CGFloat = size.height - 20

        let statusColor = overallStatusColor(metrics: metrics, config: config)
        drawDot(ctx: ctx, center: CGPoint(x: padX + 3, y: headerY + 4.5), radius: 3, color: statusColor.cgColor)
        drawText("SYSHUD", font: fontTitle, color: textMuted, at: CGPoint(x: padX + 10, y: headerY), ctx: ctx)

        let fpText = String(format: "%.1fM", metrics.appFootprintMB)
        let fpColor = metrics.appFootprintMB < 15 ? greenColor : (metrics.appFootprintMB < 25 ? amberColor : redColor)
        let fpW = measureWidth(fpText, font: fontTiny)
        drawText(fpText, font: fontTiny, color: fpColor, at: CGPoint(x: size.width - padX - fpW, y: headerY + 0.5), ctx: ctx)

        drawLine(
            ctx: ctx,
            from: CGPoint(x: padX, y: size.height - 26),
            to: CGPoint(x: size.width - padX, y: size.height - 26),
            color: dividerColor
        )

        var y: CGFloat = size.height - 44
        let rowStep: CGFloat = 19

        if config.showRAM {
            let val = metrics.availableRAMMB > 0 ? String(format: "%.0f MB", metrics.availableRAMMB) : "-- MB"
            drawCompactRow(ctx: ctx, label: "RAM", value: val, valueColor: ramColor(availableMB: metrics.availableRAMMB), y: y, width: size.width, padX: padX)
            y -= rowStep
        }

        if config.showThermal {
            let val = metrics.isLowPowerMode ? "\(metrics.thermalState.label) · LPM" : metrics.thermalState.label
            drawCompactRow(ctx: ctx, label: "TMP", value: val, valueColor: thermalColor(metrics: metrics), y: y, width: size.width, padX: padX)
            y -= rowStep
        }

        if config.showPing {
            let p = pingText(metrics: metrics)
            let suffix = (metrics.pingMS ?? -1) >= 0 ? " ms" : ""
            drawCompactRow(ctx: ctx, label: "PNG", value: "\(p)\(suffix)", valueColor: pingColor(metrics: metrics), y: y, width: size.width, padX: padX)
            y -= rowStep
        }

        if config.showBattery {
            drawCompactRow(ctx: ctx, label: "BAT", value: batteryText(metrics: metrics), valueColor: batteryColor(metrics: metrics), y: y, width: size.width, padX: padX)
            y -= rowStep
        }

        if config.showNetwork {
            let rx = "↓\(HUDMetrics.formatBytesPerSec(metrics.rxBytesPerSec))"
            let tx = "↑\(HUDMetrics.formatBytesPerSec(metrics.txBytesPerSec))"
            drawCompactRow(ctx: ctx, label: "NET", value: "\(rx) \(tx)", valueColor: cyanColor, y: y, width: size.width, padX: padX)

            if y >= 22 {
                let sparkRect = CGRect(x: padX, y: 8, width: size.width - padX * 2, height: 10)
                drawSparkline(ctx: ctx, rect: sparkRect, buffer: metrics.netSparkline, color: cyanColor.withAlphaComponent(0.75).cgColor)
            }
        }

        if config.enabledCount == 0 {
            let msg = "ALL OFF"
            let w = measureWidth(msg, font: fontLabel)
            drawText(msg, font: fontLabel, color: textMuted, at: CGPoint(x: (size.width - w) * 0.5, y: size.height * 0.45), ctx: ctx)
        }
    }

    private func drawCompactRow(
        ctx: CGContext,
        label: String,
        value: String,
        valueColor: UIColor,
        y: CGFloat,
        width: CGFloat,
        padX: CGFloat
    ) {
        drawText(label, font: fontLabel, color: textMuted, at: CGPoint(x: padX, y: y), ctx: ctx)
        let w = measureWidth(value, font: fontValueMD)
        if w <= width - padX * 2 - 30 {
            drawText(value, font: fontValueMD, color: valueColor, at: CGPoint(x: width - padX - w, y: y - 1), ctx: ctx)
        } else {
            let sw = measureWidth(value, font: fontValueSM)
            drawText(value, font: fontValueSM, color: valueColor, at: CGPoint(x: width - padX - sw, y: y), ctx: ctx)
        }
    }

    // MARK: - CoreGraphics Primitives

    private func drawContainer(ctx: CGContext, rect: CGRect, cornerRadius: CGFloat) {
        let inset = rect.insetBy(dx: 0.75, dy: 0.75)
        drawRoundedRect(ctx: ctx, rect: inset, radius: cornerRadius, fill: bgColor, stroke: borderColor)
    }

    private func drawRoundedRect(ctx: CGContext, rect: CGRect, radius: CGFloat, fill: CGColor?, stroke: CGColor?) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path)
        if let fill {
            ctx.setFillColor(fill)
            ctx.fillPath()
        }
        if let stroke {
            ctx.addPath(path)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(1.0)
            ctx.strokePath()
        }
    }

    private func drawDot(ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private func drawLine(ctx: CGContext, from start: CGPoint, to end: CGPoint, color: CGColor) {
        ctx.setStrokeColor(color)
        ctx.setLineWidth(0.75)
        ctx.beginPath()
        ctx.move(to: start)
        ctx.addLine(to: end)
        ctx.strokePath()
    }

    private func drawSparkline(ctx: CGContext, rect: CGRect, buffer: SparklineBuffer16, color: CGColor) {
        let count = buffer.count
        guard count > 1 else {
            drawLine(
                ctx: ctx,
                from: CGPoint(x: rect.minX, y: rect.minY + 1),
                to: CGPoint(x: rect.maxX, y: rect.minY + 1),
                color: dividerColor
            )
            return
        }

        let peak = max(buffer.maxValue, 1.0)
        let stepX = rect.width / CGFloat(SparklineBuffer16.capacity - 1)
        let startSlot = SparklineBuffer16.capacity - count

        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.25)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.beginPath()

        for i in 0..<count {
            let norm = CGFloat(buffer.sample(at: i) / peak)
            let x = rect.minX + CGFloat(startSlot + i) * stepX
            let y = rect.minY + 1 + norm * (rect.height - 2)
            if i == 0 {
                ctx.move(to: CGPoint(x: x, y: y))
            } else {
                ctx.addLine(to: CGPoint(x: x, y: y))
            }
        }
        ctx.strokePath()
    }

    private func drawText(_ text: String, font: UIFont, color: UIColor, at point: CGPoint, ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        ctx.textPosition = point
        CTLineDraw(line, ctx)
    }

    private func measureWidth(_ text: String, font: UIFont) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    // MARK: - Metric Formatting & Semantic Colors

    private func ramColor(availableMB: Double) -> UIColor {
        guard availableMB > 0 else { return textMuted }
        if availableMB < 200 { return redColor }
        if availableMB < 450 { return amberColor }
        return greenColor
    }

    private func thermalColor(metrics: HUDMetrics) -> UIColor {
        switch metrics.thermalState {
        case .nominal: return metrics.isLowPowerMode ? amberColor : greenColor
        case .fair: return amberColor
        case .serious, .critical: return redColor
        }
    }

    private func pingText(metrics: HUDMetrics) -> String {
        guard let ping = metrics.pingMS else { return "--" }
        return ping < 0 ? "TO" : "\(ping)"
    }

    private func pingColor(metrics: HUDMetrics) -> UIColor {
        guard let ping = metrics.pingMS else { return textMuted }
        if ping < 0 || ping > 180 { return redColor }
        if ping > 70 { return amberColor }
        return greenColor
    }

    private func batteryText(metrics: HUDMetrics) -> String {
        guard let pct = metrics.batteryPercent else { return "--%" }
        return metrics.isCharging ? "⚡\(pct)%" : "\(pct)%"
    }

    private func batteryColor(metrics: HUDMetrics) -> UIColor {
        guard let pct = metrics.batteryPercent else { return textMuted }
        if metrics.isCharging { return greenColor }
        if pct < 15 { return redColor }
        if pct < 30 { return amberColor }
        return textPrimary
    }

    private func overallStatusColor(metrics: HUDMetrics, config: HUDRenderConfig) -> UIColor {
        if config.showThermal && (metrics.thermalState == .serious || metrics.thermalState == .critical) {
            return redColor
        }
        if config.showRAM && metrics.availableRAMMB > 0 && metrics.availableRAMMB < 200 {
            return redColor
        }
        if (config.showThermal && metrics.thermalState == .fair) ||
            (config.showRAM && metrics.availableRAMMB > 0 && metrics.availableRAMMB < 450) {
            return amberColor
        }
        return greenColor
    }
}
