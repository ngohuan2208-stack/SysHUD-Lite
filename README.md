# SysHUD Lite

Zero-dependency native iOS utility app (**iOS 16+**, Swift 5.9, SwiftUI) that displays a real-time floating hardware & system monitor overlay above other apps and games using **Picture-in-Picture (PiP)** via `AVPictureInPictureController` and `AVSampleBufferDisplayLayer`.

**Credit:** BY WIOOS28 / Huân Ngô

## Anti-Jetsam & Performance Design
- **Zero external dependencies** — Apple system frameworks only (`SwiftUI`, `UIKit`, `AVKit`, `AVFoundation`, `CoreMedia`, `CoreVideo`, `CoreGraphics`, `Network`, `Darwin`).
- **Low memory budget** — targets **< 15 MB** resident memory while PiP runs in the background.
- **Direct CoreGraphics rendering** — draws into a reusable `CVPixelBufferPool` (`320×110` Wide / `200×140` Compact), wrapped in `autoreleasepool` on every frame.
- **Low refresh rate** — default `1 fps` (configurable `0.5 fps` / `1 fps` / `2 fps`), paused automatically when PiP is dismissed in background.
- **16-sample ring buffer** — fixed-size `SparklineBuffer16` for network throughput sparkline (no unbounded history arrays).
- **Silent audio keep-alive** — in-memory 16 KB silent WAV looping via `AVAudioSession` (`.playback` + `.mixWithOthers`).

## Build (macOS / Xcode 15+)

```bash
xcodegen generate

# Build unsigned Release .app (for sideloading / IPA packaging)
xcodebuild -project SysHUDLite.xcodeproj \
  -scheme SysHUDLite \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO
```