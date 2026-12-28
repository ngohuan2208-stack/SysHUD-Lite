//
//  PiPViewRepresentable.swift
//  SysHUD Lite
//
//  BY WIOOS28 / Huân Ngô
//

import AVFoundation
import SwiftUI
import UIKit

/// Lightweight UIView backed directly by AVSampleBufferDisplayLayer.
final class SampleBufferDisplayView: UIView {
    override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    var displayLayer: AVSampleBufferDisplayLayer {
        // Guaranteed by layerClass override above.
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }
}

/// Hosts the AVSampleBufferDisplayLayer inside SwiftUI so AVPictureInPictureController
/// can present the exact CoreGraphics HUD preview inline and in floating PiP.
struct PiPViewRepresentable: UIViewRepresentable {
    let onLayerReady: (AVSampleBufferDisplayLayer) -> Void

    func makeUIView(context: Context) -> SampleBufferDisplayView {
        let view = SampleBufferDisplayView()
        DispatchQueue.main.async {
            onLayerReady(view.displayLayer)
        }
        return view
    }

    func updateUIView(_ uiView: SampleBufferDisplayView, context: Context) {
        uiView.displayLayer.videoGravity = .resizeAspect
    }
}
