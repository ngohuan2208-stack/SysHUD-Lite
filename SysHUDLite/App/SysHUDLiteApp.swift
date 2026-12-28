//
//  SysHUDLiteApp.swift
//  SysHUD Lite
//
//  BY WIOOS28 / Huân Ngô
//

import SwiftUI

@main
struct SysHUDLiteApp: App {
    @StateObject private var settings: HUDSettings
    @StateObject private var pipManager: PiPManager

    init() {
        let initialSettings = HUDSettings()
        _settings = StateObject(wrappedValue: initialSettings)
        _pipManager = StateObject(wrappedValue: PiPManager(initialConfig: initialSettings.makeRenderConfig()))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(settings: settings, pipManager: pipManager)
        }
    }
}
