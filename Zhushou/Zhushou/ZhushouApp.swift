// ZhushouApp.swift
// 助手：最小入口，SwiftUI App 生命周期。

import SwiftUI

@main
struct ZhushouApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .dynamicTypeSize(.small ... .large)
        }
    }
}
