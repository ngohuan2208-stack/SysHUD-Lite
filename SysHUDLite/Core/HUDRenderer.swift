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
/// Features:
/// - 3 compact layouts: 4-Tile Grid (320×160), Wide Bar (320×110), Compact Box (200×140).
/// - Procedural static & animated backgrounds (Aurora, Cyber Grid, Pulse Radar, Sunset Neon).
/// - Downscaled custom photo background support (max 320×160 CGImage ≈ 200 KB).
/// - Filled area sparklines backed by fixed 16-sample ring buffers.
/// - Every frame render & CMSampleBuffer creation runs inside autoreleasepool.
final class HUDRenderer {
    private var pixelBufferPool: CVPixelBufferPool?
    private var formatDescription: CMVideoFormatDescription?
    private var activeLayout: HUDLayoutMode?

    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    // Cached downscaled custom wallpaper (synchronized via imageLock).
    private let imageLock = NSLock()
    private var customBackgroundImage: CGImage?

    // Continuous phase accumulator for smooth procedural animations.
    private var animationPhase: Double = 0

    // Base palette
    private let obsidianBase = UIColor(red: 11/255, green: 13/255, blue: 18/255, alpha: 0.94)
    private let tileFillColor = UIColor(red: 10/255, green: 12/255, blue: 18/255, alpha: 0.56).cgColor
    private let tileStrokeColor = UIColor(white: 1.0, alpha: 0.12).cgColor
    private let outerBorderColor = UIColor(white: 1.0, alpha: 0.18).cgColor
    private let dividerColor = UIColor(white: 1.0, alpha: 0.11).cgColor

    private let textPrimary = UIColor(red: 244/255, green: 246/255, blue: 252/255, alpha: 1.0)
    private let textMuted = UIColor(red: 158/255, green: 166/255, blue: 186/255, alpha: 1.0)
    private let greenColor = UIColor(red: 48/255, green: 209/255, blue: 88/255, alpha: 1.0)   // #30D158
    private let amberColor = UIColor(red: 255/255, green: 214/255, blue: 10/255, alpha: 1.0)  // #FFD60A
    private let redColor = UIColor(red: 255/255, green: 69/255, blue: 58/255, alpha: 1.0)     // #FF453A
    private let cyanColor = UIColor(red: 100/255, green: 210/255, blue: 255/255, alpha: 1.0)  // #64D2FF
    private let purpleColor = UIColor(red: 191/255, green: 90/255, blue: 242/255, alpha: 1.0) // #BF5AF2

    // Pre-allocated monospace fonts (reused across every frame)
    private let fontTitle = UIFont.monospacedSystemFont(ofSize: 9.0, weight: .bold)
    private let fontLabel = UIFont.monospacedSystemFont(ofSize: 8.5, weight: .bold)
    private let fontValueXL = UIFont.monospacedSystemFont(ofSize: 17.5, weight: .bold)
    private let fontValueLG = UIFont.monospacedSystemFont(ofSize: 15.0, weight: .bold)
    private let fontValueMD = UIFont.monospacedSystemFont(ofSize: 12.0, weight: .bold)
    private let fontValueSM = UIFont.monospacedSystemFont(ofSize: 10.0, weight: .semibold)
    private let fontTiny = UIFont.monospacedSystemFont(ofSize: 7.5, weight: .medium)

    deinit {
        releasePool()
    }

    /// Drops the CVPixelBufferPool when PiP stops to reclaim backing surfaces immediately.
    func releasePool() {
        pixelBufferPool = nil
        formatDescription = nil
        activeLayout = nil
    }

    /// Decodes and downscales a user-picked background image once to at most 320×160 px.
    func setCustomBackground(cgImage: CGImage?) {
        imageLock.lock()
        customBackgroundImage = cgImage
        imageLock.unlock()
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

            // Advance subtle procedural animation phase when dynamic background is active.
            if config.animatedBackground && config.theme.isDynamicCapable {
                let step = max(0.08, min(0.35, config.refreshRate.intervalSeconds * 0.45))
                animationPhase += step
                if animationPhase > 10_000 { animationPhase = 0 }
            }

            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.textMatrix = .identity

            let size = CGSize(width: width, height: height)
            switch config.layoutMode {
            case .grid4:
                drawGrid4Layout(ctx: ctx, size: size, metrics: metrics, config: config)
            case .wide:
                drawWideBar(ctx: ctx, size: size, metrics: metrics, config: config)
            case .compact:
                drawCompactBox(ctx: ctx, size: size, metrics: metrics, config: config)
            }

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

    // MARK: - Background Theme Renderer (Static & Dynamic Procedural + Custom Photo)

    private func drawThemedContainer(
        ctx: CGContext,
        rect: CGRect,
        cornerRadius: CGFloat,
        metrics: HUDMetrics,
        config: HUDRenderConfig
    ) {
        let inset = rect.insetBy(dx: 0.75, dy: 0.75)
        let clipPath = CGPath(roundedRect: inset, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()

        let phase = config.animatedBackground ? animationPhase : 0.0

        switch config.theme {
        case .obsidian:
            drawObsidianBG(ctx: ctx, rect: inset)
        case .aurora:
            drawAuroraBG(ctx: ctx, rect: inset, phase: phase)
        case .cyberGrid:
            drawCyberGridBG(ctx: ctx, rect: inset, phase: phase)
        case .pulseRadar:
            drawPulseRadarBG(ctx: ctx, rect: inset, phase: phase, statusColor: overallStatusColor(metrics: metrics, config: config))
        case .sunsetNeon:
            drawSunsetNeonBG(ctx: ctx, rect: inset, phase: phase)
        case .customPhoto:
            imageLock.lock()
            let img = customBackgroundImage
            imageLock.unlock()
            if let img {
                drawAspectFillImage(ctx: ctx, image: img, in: inset)
                // Dark scrim keeps monospace telemetry crisp over bright photos.
                ctx.setFillColor(UIColor(red: 6/255, green: 8/255, blue: 14/255, alpha: config.backgroundDimOpacity).cgColor)
                ctx.fill(inset)
            } else {
                drawAuroraBG(ctx: ctx, rect: inset, phase: 0)
            }
        }

        // Subtle top glass sheen highlight
        drawLinearGradient(
            ctx: ctx,
            rect: CGRect(x: inset.minX, y: inset.maxY - 26, width: inset.width, height: 26),
            colors: [
                UIColor(white: 1.0, alpha: 0.11).cgColor,
                UIColor(white: 1.0, alpha: 0.0).cgColor
            ],
            start: CGPoint(x: inset.midX, y: inset.maxY),
            end: CGPoint(x: inset.midX, y: inset.maxY - 26)
        )

        ctx.restoreGState()

        // Outer neon/glass hairline border
        let strokeColor: CGColor
        switch config.theme {
        case .cyberGrid:
            strokeColor = cyanColor.withAlphaComponent(0.36).cgColor
        case .sunsetNeon:
            strokeColor = purpleColor.withAlphaComponent(0.38).cgColor
        case .aurora:
            strokeColor = cyanColor.withAlphaComponent(0.28).cgColor
        case .pulseRadar:
            strokeColor = overallStatusColor(metrics: metrics, config: config).withAlphaComponent(0.38).cgColor
        case .obsidian, .customPhoto:
            strokeColor = outerBorderColor
        }

        ctx.addPath(clipPath)
        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
    }

    private func drawObsidianBG(ctx: CGContext, rect: CGRect) {
        drawLinearGradient(
            ctx: ctx,
            rect: rect,
            colors: [
                UIColor(red: 16/255, green: 20/255, blue: 28/255, alpha: 0.96).cgColor,
                obsidianBase.cgColor
            ],
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY)
        )
    }

    private func drawAuroraBG(ctx: CGContext, rect: CGRect, phase: Double) {
        ctx.setFillColor(UIColor(red: 8/255, green: 11/255, blue: 19/255, alpha: 0.96).cgColor)
        ctx.fill(rect)

        let p1 = CGPoint(
            x: rect.width * CGFloat(0.25 + 0.20 * sin(phase * 0.7)),
            y: rect.height * CGFloat(0.75 + 0.14 * cos(phase * 0.5))
        )
        let p2 = CGPoint(
            x: rect.width * CGFloat(0.76 + 0.18 * cos(phase * 0.6)),
            y: rect.height * CGFloat(0.35 + 0.22 * sin(phase * 0.8))
        )
        let p3 = CGPoint(
            x: rect.width * CGFloat(0.55 + 0.22 * sin(phase * 0.4 + 1.4)),
            y: rect.height * CGFloat(0.82 - 0.18 * cos(phase * 0.6))
        )

        let radius = max(rect.width, rect.height) * 0.58
        drawRadialGlow(ctx: ctx, center: p1, radius: radius, color: UIColor(red: 0/255, green: 198/255, blue: 255/255, alpha: 0.28).cgColor)
        drawRadialGlow(ctx: ctx, center: p2, radius: radius * 0.95, color: UIColor(red: 142/255, green: 68/255, blue: 255/255, alpha: 0.28).cgColor)
        drawRadialGlow(ctx: ctx, center: p3, radius: radius * 0.85, color: UIColor(red: 48/255, green: 209/255, blue: 88/255, alpha: 0.20).cgColor)
    }

    private func drawCyberGridBG(ctx: CGContext, rect: CGRect, phase: Double) {
        drawLinearGradient(
            ctx: ctx,
            rect: rect,
            colors: [
                UIColor(red: 5/255, green: 10/255, blue: 22/255, alpha: 0.97).cgColor,
                UIColor(red: 8/255, green: 24/255, blue: 42/255, alpha: 0.97).cgColor
            ],
            start: CGPoint(x: rect.midX, y: rect.maxY),
            end: CGPoint(x: rect.midX, y: rect.minY)
        )

        let spacing: CGFloat = 18
        let offset = CGFloat((phase * 9.0).truncatingRemainder(dividingBy: Double(spacing)))

        ctx.setStrokeColor(cyanColor.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(0.6)

        // Vertical grid lines
        var x = rect.minX + offset
        while x < rect.maxX {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: rect.minY))
            ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
            ctx.strokePath()
            x += spacing
        }

        // Horizontal grid lines
        var y = rect.minY + offset
        while y < rect.maxY {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            ctx.strokePath()
            y += spacing
        }

        // Subtle sweeping scanline glow
        let scanY = rect.minY + CGFloat((phase * 0.18).truncatingRemainder(dividingBy: 1.0)) * rect.height
        drawLinearGradient(
            ctx: ctx,
            rect: CGRect(x: rect.minX, y: scanY - 10, width: rect.width, height: 20),
            colors: [
                cyanColor.withAlphaComponent(0.0).cgColor,
                cyanColor.withAlphaComponent(0.18).cgColor,
                cyanColor.withAlphaComponent(0.0).cgColor
            ],
            start: CGPoint(x: rect.midX, y: scanY - 10),
            end: CGPoint(x: rect.midX, y: scanY + 10)
        )
    }

    private func drawPulseRadarBG(ctx: CGContext, rect: CGRect, phase: Double, statusColor: UIColor) {
        ctx.setFillColor(UIColor(red: 9/255, green: 11/255, blue: 17/255, alpha: 0.96).cgColor)
        ctx.fill(rect)

        let center = CGPoint(x: rect.midX, y: rect.midY)
        let pulse = 0.22 + 0.12 * sin(phase * 1.4)
        let maxR = max(rect.width, rect.height) * 0.62

        drawRadialGlow(
            ctx: ctx,
            center: center,
            radius: maxR,
            color: statusColor.withAlphaComponent(CGFloat(pulse)).cgColor
        )

        // Concentric animated radar rings
        ctx.setLineWidth(0.8)
        for i in 0..<3 {
            let norm = (phase * 0.28 + Double(i) * 0.33).truncatingRemainder(dividingBy: 1.0)
            let r = CGFloat(norm) * maxR
            let alpha = CGFloat((1.0 - norm) * 0.24)
            ctx.setStrokeColor(statusColor.withAlphaComponent(alpha).cgColor)
            ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }
    }

    private func drawSunsetNeonBG(ctx: CGContext, rect: CGRect, phase: Double) {
        let shift = CGFloat(0.25 * sin(phase * 0.6))
        drawLinearGradient(
            ctx: ctx,
            rect: rect,
            colors: [
                UIColor(red: 28/255, green: 12/255, blue: 48/255, alpha: 0.97).cgColor,
                UIColor(red: 78/255, green: 20/255, blue: 62/255, alpha: 0.97).cgColor,
                UIColor(red: 120/255, green: 42/255, blue: 38/255, alpha: 0.95).cgColor
            ],
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY + rect.height * shift)
        )

        let orbCenter = CGPoint(
            x: rect.width * CGFloat(0.5 + 0.24 * cos(phase * 0.5)),
            y: rect.height * CGFloat(0.2 + 0.12 * sin(phase * 0.7))
        )
        drawRadialGlow(
            ctx: ctx,
            center: orbCenter,
            radius: rect.width * 0.45,
            color: UIColor(red: 255/255, green: 126/255, blue: 64/255, alpha: 0.24).cgColor
        )
    }

    private func drawAspectFillImage(ctx: CGContext, image: CGImage, in rect: CGRect) {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        guard imgW > 0, imgH > 0 else { return }

        let scale = max(rect.width / imgW, rect.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawRect = CGRect(
            x: rect.midX - drawW * 0.5,
            y: rect.midY - drawH * 0.5,
            width: drawW,
            height: drawH
        )
        ctx.draw(image, in: drawRect)
    }

    // MARK: - 4-Tile Grid Layout (320 × 160 — Biểu đồ 4 ô)

    private func drawGrid4Layout(ctx: CGContext, size: CGSize, metrics: HUDMetrics, config: HUDRenderConfig) {
        let bounds = CGRect(origin: .zero, size: size)
        drawThemedContainer(ctx: ctx, rect: bounds, cornerRadius: 14, metrics: metrics, config: config)

        let padX: CGFloat = 10
        let headerY: CGFloat = size.height - 19

        // Header left: status dot + title + self footprint
        let statusColor = overallStatusColor(metrics: metrics, config: config)
        drawDot(ctx: ctx, center: CGPoint(x: padX + 3.5, y: headerY + 4), radius: 3.0, color: statusColor.cgColor)
        drawText("SYSHUD", font: fontTitle, color: textPrimary, at: CGPoint(x: padX + 10, y: headerY), ctx: ctx)

        let fpText = String(format: "APP %.1fM", metrics.appFootprintMB)
        let fpColor = metrics.appFootprintMB < 15 ? greenColor : (metrics.appFootprintMB < 25 ? amberColor : redColor)
        drawText(fpText, font: fontTiny, color: fpColor.withAlphaComponent(0.95), at: CGPoint(x: padX + 54, y: headerY + 0.5), ctx: ctx)

        // Header right: Thermal/LPM + Battery
        var rightCursor = size.width - padX
        if config.showBattery {
            let bat = batteryText(metrics: metrics)
            let w = measureWidth(bat, font: fontValueSM)
            drawText(bat, font: fontValueSM, color: batteryColor(metrics: metrics), at: CGPoint(x: rightCursor - w, y: headerY - 0.5), ctx: ctx)
            rightCursor -= (w + 9)
        }
        if config.showThermal {
            let tText = metrics.isLowPowerMode ? "\(metrics.thermalState.label)·LPM" : metrics.thermalState.label
            let w = measureWidth(tText, font: fontValueSM)
            drawText(tText, font: fontValueSM, color: thermalColor(metrics: metrics), at: CGPoint(x: rightCursor - w, y: headerY - 0.5), ctx: ctx)
        }

        drawLine(
            ctx: ctx,
            from: CGPoint(x: padX, y: size.height - 25),
            to: CGPoint(x: size.width - padX, y: size.height - 25),
            color: dividerColor
        )

        // 2×2 chart grid
        let gap: CGFloat = 7
        let gridTop: CGFloat = size.height - 31
        let gridBottom: CGFloat = 9
        let gridHeight = gridTop - gridBottom
        let tileW = (size.width - padX * 2 - gap) * 0.5
        let tileH = (gridHeight - gap) * 0.5

        let tl = CGRect(x: padX, y: gridBottom + tileH + gap, width: tileW, height: tileH)
        let tr = CGRect(x: padX + tileW + gap, y: gridBottom + tileH + gap, width: tileW, height: tileH)
        let bl = CGRect(x: padX, y: gridBottom, width: tileW, height: tileH)
        let br = CGRect(x: padX + tileW + gap, y: gridBottom, width: tileW, height: tileH)

        // Tile 1: CPU
        if config.showCPU {
            let cColor = cpuColor(percent: metrics.cpuPercent)
            drawTileBox(ctx: ctx, rect: tl, accent: cColor)
            drawText("CPU \(metrics.cpuSource.rawValue)", font: fontLabel, color: textMuted, at: CGPoint(x: tl.minX + 7, y: tl.maxY - 13), ctx: ctx)
            let coreText = "\(metrics.cpuCores)C"
            let coreW = measureWidth(coreText, font: fontTiny)
            drawText(coreText, font: fontTiny, color: textMuted.withAlphaComponent(0.8), at: CGPoint(x: tl.maxX - 7 - coreW, y: tl.maxY - 12.5), ctx: ctx)

            let cpuVal = String(format: "%.0f%%", metrics.cpuPercent)
            drawText(cpuVal, font: fontValueXL, color: cColor, at: CGPoint(x: tl.minX + 7, y: tl.maxY - 32), ctx: ctx)
            drawFilledSparkline(
                ctx: ctx,
                rect: CGRect(x: tl.minX + 6, y: tl.minY + 5, width: tl.width - 12, height: 19),
                buffer: metrics.cpuSparkline,
                fixedPeak: 100.0,
                strokeColor: cColor.cgColor
            )
            drawProgressBar(
                ctx: ctx,
                rect: CGRect(x: tl.maxX - 58, y: tl.maxY - 26, width: 50, height: 4),
                progress: CGFloat(metrics.cpuPercent / 100.0),
                color: cColor.cgColor
            )
        } else {
            drawDisabledTile(ctx: ctx, rect: tl, title: "CPU OFF")
        }

        // Tile 2: Accurate RAM
        if config.showRAM {
            let rColor = ramPercentColor(percent: metrics.usedRAMPercent)
            drawTileBox(ctx: ctx, rect: tr, accent: rColor)
            drawText("RAM", font: fontLabel, color: textMuted, at: CGPoint(x: tr.minX + 7, y: tr.maxY - 13), ctx: ctx)
            let ratioText = "\(HUDMetrics.formatMemoryShort(metrics.usedRAMMB))/\(HUDMetrics.formatMemoryShort(metrics.totalRAMMB))"
            let rw = measureWidth(ratioText, font: fontTiny)
            drawText(ratioText, font: fontTiny, color: textMuted.withAlphaComponent(0.85), at: CGPoint(x: tr.maxX - 7 - rw, y: tr.maxY - 12.5), ctx: ctx)

            let pctText = String(format: "%.0f%%", metrics.usedRAMPercent)
            drawText(pctText, font: fontValueXL, color: rColor, at: CGPoint(x: tr.minX + 7, y: tr.maxY - 32), ctx: ctx)

            let jetsamText = "J:\(HUDMetrics.formatMemoryShort(metrics.availableRAMMB))"
            let jw = measureWidth(jetsamText, font: fontTiny)
            drawText(jetsamText, font: fontTiny, color: textPrimary.withAlphaComponent(0.75), at: CGPoint(x: tr.maxX - 7 - jw, y: tr.maxY - 29), ctx: ctx)

            drawFilledSparkline(
                ctx: ctx,
                rect: CGRect(x: tr.minX + 6, y: tr.minY + 5, width: tr.width - 12, height: 19),
                buffer: metrics.ramSparkline,
                fixedPeak: 100.0,
                strokeColor: rColor.cgColor
            )
        } else {
            drawDisabledTile(ctx: ctx, rect: tr, title: "RAM OFF")
        }

        // Tile 3: Network RX/TX
        if config.showNetwork {
            drawTileBox(ctx: ctx, rect: bl, accent: cyanColor)
            drawText("NET", font: fontLabel, color: textMuted, at: CGPoint(x: bl.minX + 7, y: bl.maxY - 13), ctx: ctx)
            let rx = "↓\(HUDMetrics.formatBytesPerSec(metrics.rxBytesPerSec))"
            let tx = "↑\(HUDMetrics.formatBytesPerSec(metrics.txBytesPerSec))"
            drawText(rx, font: fontValueSM, color: cyanColor, at: CGPoint(x: bl.minX + 7, y: bl.maxY - 27), ctx: ctx)
            let txW = measureWidth(tx, font: fontTiny)
            drawText(tx, font: fontTiny, color: textPrimary.withAlphaComponent(0.82), at: CGPoint(x: bl.maxX - 7 - txW, y: bl.maxY - 12.5), ctx: ctx)

            drawFilledSparkline(
                ctx: ctx,
                rect: CGRect(x: bl.minX + 6, y: bl.minY + 5, width: bl.width - 12, height: 22),
                buffer: metrics.netSparkline,
                fixedPeak: nil,
                strokeColor: cyanColor.cgColor
            )
        } else {
            drawDisabledTile(ctx: ctx, rect: bl, title: "NET OFF")
        }

        // Tile 4: TCP Ping
        if config.showPing {
            let pColor = pingColor(metrics: metrics)
            drawTileBox(ctx: ctx, rect: br, accent: pColor)
            drawText("PING", font: fontLabel, color: textMuted, at: CGPoint(x: br.minX + 7, y: br.maxY - 13), ctx: ctx)
            let shortHost = config.pingHost.count > 12 ? String(config.pingHost.prefix(11)) + "…" : config.pingHost
            let hw = measureWidth(shortHost, font: fontTiny)
            drawText(shortHost, font: fontTiny, color: textMuted.withAlphaComponent(0.75), at: CGPoint(x: br.maxX - 7 - hw, y: br.maxY - 12.5), ctx: ctx)

            let pText = pingText(metrics: metrics)
            drawText(pText, font: fontValueXL, color: pColor, at: CGPoint(x: br.minX + 7, y: br.maxY - 32), ctx: ctx)
            if let ping = metrics.pingMS, ping >= 0 {
                let unitX = br.minX + 9 + measureWidth(pText, font: fontValueXL)
                drawText("ms", font: fontTiny, color: textMuted, at: CGPoint(x: unitX, y: br.maxY - 30), ctx: ctx)
            }

            drawFilledSparkline(
                ctx: ctx,
                rect: CGRect(x: br.minX + 6, y: br.minY + 5, width: br.width - 12, height: 19),
                buffer: metrics.pingSparkline,
                fixedPeak: nil,
                strokeColor: pColor.cgColor
            )
        } else {
            // If Ping is off, show compact Thermal & Power tile instead of dead space.
            let tColor = thermalColor(metrics: metrics)
            drawTileBox(ctx: ctx, rect: br, accent: tColor)
            drawText("THERMAL", font: fontLabel, color: textMuted, at: CGPoint(x: br.minX + 7, y: br.maxY - 13), ctx: ctx)
            drawText(metrics.thermalState.fullLabel, font: fontValueMD, color: tColor, at: CGPoint(x: br.minX + 7, y: br.maxY - 31), ctx: ctx)
            let sub = metrics.isLowPowerMode ? "Low Power: ON" : "Low Power: OFF"
            drawText(sub, font: fontTiny, color: textMuted, at: CGPoint(x: br.minX + 7, y: br.minY + 8), ctx: ctx)
        }
    }

    // MARK: - Wide Bar Layout (320 × 110)

    private func drawWideBar(ctx: CGContext, size: CGSize, metrics: HUDMetrics, config: HUDRenderConfig) {
        let bounds = CGRect(origin: .zero, size: size)
        drawThemedContainer(ctx: ctx, rect: bounds, cornerRadius: 12, metrics: metrics, config: config)

        let padX: CGFloat = 11
        let headerY: CGFloat = size.height - 19

        let statusColor = overallStatusColor(metrics: metrics, config: config)
        drawDot(ctx: ctx, center: CGPoint(x: padX + 3, y: headerY + 4), radius: 3, color: statusColor.cgColor)
        drawText("SYSHUD", font: fontTitle, color: textPrimary, at: CGPoint(x: padX + 10, y: headerY), ctx: ctx)

        let fpText = String(format: "APP %.1fM", metrics.appFootprintMB)
        let fpColor = metrics.appFootprintMB < 15 ? greenColor : (metrics.appFootprintMB < 25 ? amberColor : redColor)
        drawText(fpText, font: fontTiny, color: fpColor, at: CGPoint(x: padX + 54, y: headerY + 0.5), ctx: ctx)

        var rightCursor = size.width - padX
        if config.showBattery {
            let bat = batteryText(metrics: metrics)
            let w = measureWidth(bat, font: fontValueSM)
            drawText(bat, font: fontValueSM, color: batteryColor(metrics: metrics), at: CGPoint(x: rightCursor - w, y: headerY - 0.5), ctx: ctx)
            rightCursor -= (w + 9)
        }
        if config.showThermal {
            let tText = metrics.isLowPowerMode ? "\(metrics.thermalState.label)·LPM" : metrics.thermalState.label
            let w = measureWidth(tText, font: fontValueSM)
            drawText(tText, font: fontValueSM, color: thermalColor(metrics: metrics), at: CGPoint(x: rightCursor - w, y: headerY - 0.5), ctx: ctx)
        }

        drawLine(
            ctx: ctx,
            from: CGPoint(x: padX, y: size.height - 25),
            to: CGPoint(x: size.width - padX, y: size.height - 25),
            color: dividerColor
        )

        var columns: [String] = []
        if config.showCPU { columns.append("cpu") }
        if config.showRAM { columns.append("ram") }
        if config.showNetwork { columns.append("net") }
        if config.showPing { columns.append("ping") }

        let bodyRect = CGRect(x: padX, y: 9, width: size.width - padX * 2, height: size.height - 40)
        if columns.isEmpty {
            let msg = "ALL METRICS OFF"
            let w = measureWidth(msg, font: fontLabel)
            drawText(msg, font: fontLabel, color: textMuted, at: CGPoint(x: (size.width - w) * 0.5, y: bodyRect.midY - 4), ctx: ctx)
            return
        }

        let colGap: CGFloat = 6
        let colWidth = (bodyRect.width - colGap * CGFloat(columns.count - 1)) / CGFloat(columns.count)

        for (index, key) in columns.enumerated() {
            let x = bodyRect.minX + CGFloat(index) * (colWidth + colGap)
            let card = CGRect(x: x, y: bodyRect.minY, width: colWidth, height: bodyRect.height)

            switch key {
            case "cpu":
                let c = cpuColor(percent: metrics.cpuPercent)
                drawTileBox(ctx: ctx, rect: card, accent: c)
                drawText("CPU", font: fontLabel, color: textMuted, at: CGPoint(x: card.minX + 6, y: card.maxY - 13), ctx: ctx)
                drawText(String(format: "%.0f%%", metrics.cpuPercent), font: fontValueLG, color: c, at: CGPoint(x: card.minX + 6, y: card.minY + 28), ctx: ctx)
                drawFilledSparkline(ctx: ctx, rect: CGRect(x: card.minX + 5, y: card.minY + 5, width: card.width - 10, height: 18), buffer: metrics.cpuSparkline, fixedPeak: 100, strokeColor: c.cgColor)

            case "ram":
                let r = ramPercentColor(percent: metrics.usedRAMPercent)
                drawTileBox(ctx: ctx, rect: card, accent: r)
                drawText("RAM", font: fontLabel, color: textMuted, at: CGPoint(x: card.minX + 6, y: card.maxY - 13), ctx: ctx)
                drawText(String(format: "%.0f%%", metrics.usedRAMPercent), font: fontValueLG, color: r, at: CGPoint(x: card.minX + 6, y: card.minY + 28), ctx: ctx)
                drawText(HUDMetrics.formatMemoryShort(metrics.usedRAMMB), font: fontTiny, color: textMuted, at: CGPoint(x: card.minX + 6, y: card.minY + 18), ctx: ctx)
                drawFilledSparkline(ctx: ctx, rect: CGRect(x: card.minX + 5, y: card.minY + 4, width: card.width - 10, height: 12), buffer: metrics.ramSparkline, fixedPeak: 100, strokeColor: r.cgColor)

            case "net":
                drawTileBox(ctx: ctx, rect: card, accent: cyanColor)
                drawText("NET", font: fontLabel, color: textMuted, at: CGPoint(x: card.minX + 6, y: card.maxY - 13), ctx: ctx)
                drawText("↓\(HUDMetrics.formatBytesPerSec(metrics.rxBytesPerSec))", font: fontTiny, color: cyanColor, at: CGPoint(x: card.minX + 6, y: card.minY + 34), ctx: ctx)
                drawText("↑\(HUDMetrics.formatBytesPerSec(metrics.txBytesPerSec))", font: fontTiny, color: textPrimary.withAlphaComponent(0.85), at: CGPoint(x: card.minX + 6, y: card.minY + 22), ctx: ctx)
                drawFilledSparkline(ctx: ctx, rect: CGRect(x: card.minX + 5, y: card.minY + 4, width: card.width - 10, height: 14), buffer: metrics.netSparkline, fixedPeak: nil, strokeColor: cyanColor.cgColor)

            case "ping":
                let p = pingColor(metrics: metrics)
                drawTileBox(ctx: ctx, rect: card, accent: p)
                drawText("PING", font: fontLabel, color: textMuted, at: CGPoint(x: card.minX + 6, y: card.maxY - 13), ctx: ctx)
                let pt = pingText(metrics: metrics)
                drawText(pt, font: fontValueLG, color: p, at: CGPoint(x: card.minX + 6, y: card.minY + 28), ctx: ctx)
                drawFilledSparkline(ctx: ctx, rect: CGRect(x: card.minX + 5, y: card.minY + 5, width: card.width - 10, height: 18), buffer: metrics.pingSparkline, fixedPeak: nil, strokeColor: p.cgColor)

            default:
                break
            }
        }
    }

    // MARK: - Compact Box Layout (200 × 140)

    private func drawCompactBox(ctx: CGContext, size: CGSize, metrics: HUDMetrics, config: HUDRenderConfig) {
        let bounds = CGRect(origin: .zero, size: size)
        drawThemedContainer(ctx: ctx, rect: bounds, cornerRadius: 12, metrics: metrics, config: config)

        let padX: CGFloat = 10
        let headerY: CGFloat = size.height - 19

        let statusColor = overallStatusColor(metrics: metrics, config: config)
        drawDot(ctx: ctx, center: CGPoint(x: padX + 3, y: headerY + 4), radius: 2.8, color: statusColor.cgColor)
        drawText("SYSHUD", font: fontTitle, color: textPrimary, at: CGPoint(x: padX + 9, y: headerY), ctx: ctx)

        let fpText = String(format: "%.1fM", metrics.appFootprintMB)
        let fpColor = metrics.appFootprintMB < 15 ? greenColor : (metrics.appFootprintMB < 25 ? amberColor : redColor)
        let fpW = measureWidth(fpText, font: fontTiny)
        drawText(fpText, font: fontTiny, color: fpColor, at: CGPoint(x: size.width - padX - fpW, y: headerY + 0.5), ctx: ctx)

        drawLine(
            ctx: ctx,
            from: CGPoint(x: padX, y: size.height - 25),
            to: CGPoint(x: size.width - padX, y: size.height - 25),
            color: dividerColor
        )

        var y: CGFloat = size.height - 41
        let rowStep: CGFloat = 17.5

        if config.showCPU {
            drawCompactRow(
                ctx: ctx,
                label: "CPU",
                value: String(format: "%.0f%% %@", metrics.cpuPercent, metrics.cpuSource.rawValue),
                valueColor: cpuColor(percent: metrics.cpuPercent),
                y: y,
                width: size.width,
                padX: padX
            )
            y -= rowStep
        }

        if config.showRAM {
            let val = "\(HUDMetrics.formatMemoryShort(metrics.usedRAMMB)) (\(String(format: "%.0f%%", metrics.usedRAMPercent)))"
            drawCompactRow(
                ctx: ctx,
                label: "RAM",
                value: val,
                valueColor: ramPercentColor(percent: metrics.usedRAMPercent),
                y: y,
                width: size.width,
                padX: padX
            )
            y -= rowStep
        }

        if config.showPing {
            let p = pingText(metrics: metrics)
            let suffix = (metrics.pingMS ?? -1) >= 0 ? " ms" : ""
            drawCompactRow(ctx: ctx, label: "PNG", value: "\(p)\(suffix)", valueColor: pingColor(metrics: metrics), y: y, width: size.width, padX: padX)
            y -= rowStep
        }

        if config.showThermal {
            let val = metrics.isLowPowerMode ? "\(metrics.thermalState.label)·LPM" : metrics.thermalState.label
            drawCompactRow(ctx: ctx, label: "TMP", value: val, valueColor: thermalColor(metrics: metrics), y: y, width: size.width, padX: padX)
            y -= rowStep
        }

        if config.showBattery {
            drawCompactRow(ctx: ctx, label: "BAT", value: batteryText(metrics: metrics), valueColor: batteryColor(metrics: metrics), y: y, width: size.width, padX: padX)
            y -= rowStep
        }

        if config.showNetwork && y >= 10 {
            let rx = "↓\(HUDMetrics.formatBytesPerSec(metrics.rxBytesPerSec))"
            let tx = "↑\(HUDMetrics.formatBytesPerSec(metrics.txBytesPerSec))"
            drawCompactRow(ctx: ctx, label: "NET", value: "\(rx) \(tx)", valueColor: cyanColor, y: y, width: size.width, padX: padX)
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
        if w <= width - padX * 2 - 28 {
            drawText(value, font: fontValueMD, color: valueColor, at: CGPoint(x: width - padX - w, y: y - 1), ctx: ctx)
        } else {
            let sw = measureWidth(value, font: fontValueSM)
            drawText(value, font: fontValueSM, color: valueColor, at: CGPoint(x: width - padX - sw, y: y), ctx: ctx)
        }
    }

    // MARK: - Tile & Chart Primitives

    private func drawTileBox(ctx: CGContext, rect: CGRect, accent: UIColor) {
        let path = CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(tileFillColor)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(accent.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(0.85)
        ctx.strokePath()
    }

    private func drawDisabledTile(ctx: CGContext, rect: CGRect, title: String) {
        let path = CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(UIColor(white: 0.0, alpha: 0.28).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(tileStrokeColor)
        ctx.setLineWidth(0.75)
        ctx.strokePath()

        let w = measureWidth(title, font: fontTiny)
        drawText(title, font: fontTiny, color: textMuted.withAlphaComponent(0.6), at: CGPoint(x: rect.midX - w * 0.5, y: rect.midY - 3), ctx: ctx)
    }

    private func drawProgressBar(ctx: CGContext, rect: CGRect, progress: CGFloat, color: CGColor) {
        let bgPath = CGPath(roundedRect: rect, cornerWidth: rect.height * 0.5, cornerHeight: rect.height * 0.5, transform: nil)
        ctx.addPath(bgPath)
        ctx.setFillColor(UIColor(white: 1.0, alpha: 0.12).cgColor)
        ctx.fillPath()

        let clamped = max(0.04, min(1.0, progress))
        let fillRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width * clamped, height: rect.height)
        let fillPath = CGPath(roundedRect: fillRect, cornerWidth: rect.height * 0.5, cornerHeight: rect.height * 0.5, transform: nil)
        ctx.addPath(fillPath)
        ctx.setFillColor(color)
        ctx.fillPath()
    }

    private func drawFilledSparkline(
        ctx: CGContext,
        rect: CGRect,
        buffer: SparklineBuffer16,
        fixedPeak: Float?,
        strokeColor: CGColor
    ) {
        // Subtle baseline
        drawLine(
            ctx: ctx,
            from: CGPoint(x: rect.minX, y: rect.minY),
            to: CGPoint(x: rect.maxX, y: rect.minY),
            color: UIColor(white: 1.0, alpha: 0.08).cgColor
        )

        let count = buffer.count
        guard count > 1 else { return }

        let peak = max(fixedPeak ?? buffer.maxValue, 1.0)
        let stepX = rect.width / CGFloat(SparklineBuffer16.capacity - 1)
        let startSlot = SparklineBuffer16.capacity - count

        var points: [CGPoint] = []
        points.reserveCapacity(count)

        for i in 0..<count {
            let norm = min(1.0, max(0.0, CGFloat(buffer.sample(at: i) / peak)))
            let x = rect.minX + CGFloat(startSlot + i) * stepX
            let y = rect.minY + 1 + norm * (rect.height - 2)
            points.append(CGPoint(x: x, y: y))
        }

        // Filled translucent gradient area beneath the line
        if let first = points.first, let last = points.last {
            ctx.saveGState()
            let areaPath = CGMutablePath()
            areaPath.move(to: CGPoint(x: first.x, y: rect.minY))
            for pt in points {
                areaPath.addLine(to: pt)
            }
            areaPath.addLine(to: CGPoint(x: last.x, y: rect.minY))
            areaPath.closeSubpath()
            ctx.addPath(areaPath)
            ctx.clip()

            let topColor = strokeColor.copy(alpha: 0.34) ?? strokeColor
            let bottomColor = strokeColor.copy(alpha: 0.02) ?? strokeColor
            drawLinearGradient(
                ctx: ctx,
                rect: rect,
                colors: [topColor, bottomColor],
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY)
            )
            ctx.restoreGState()
        }

        // Crisp sparkline stroke
        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(1.3)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.beginPath()
        for (idx, pt) in points.enumerated() {
            if idx == 0 {
                ctx.move(to: pt)
            } else {
                ctx.addLine(to: pt)
            }
        }
        ctx.strokePath()

        // Glowing dot at the latest value
        if let last = points.last {
            drawDot(ctx: ctx, center: last, radius: 1.8, color: strokeColor)
        }
    }

    private func drawLinearGradient(ctx: CGContext, rect: CGRect, colors: [CGColor], start: CGPoint, end: CGPoint) {
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil) else {
            return
        }
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(gradient, start: start, end: end, options: [])
        ctx.restoreGState()
    }

    private func drawRadialGlow(ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor) {
        let clear = color.copy(alpha: 0.0) ?? UIColor.clear.cgColor
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: [color, clear] as CFArray, locations: [0, 1]) else {
            return
        }
        ctx.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: [.drawsAfterEndLocation]
        )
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

    // MARK: - Semantic Colors

    private func cpuColor(percent: Double) -> UIColor {
        if percent >= 80 { return redColor }
        if percent >= 50 { return amberColor }
        return greenColor
    }

    private func ramPercentColor(percent: Double) -> UIColor {
        if percent >= 85 { return redColor }
        if percent >= 70 { return amberColor }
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
        if (config.showThermal && (metrics.thermalState == .serious || metrics.thermalState == .critical)) ||
            (config.showRAM && metrics.usedRAMPercent >= 85) ||
            (config.showCPU && metrics.cpuPercent >= 85) {
            return redColor
        }
        if (config.showThermal && metrics.thermalState == .fair) ||
            (config.showRAM && metrics.usedRAMPercent >= 70) ||
            (config.showCPU && metrics.cpuPercent >= 55) {
            return amberColor
        }
        return greenColor
    }
}
