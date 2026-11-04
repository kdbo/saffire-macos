//
//  ASFWApp.swift
//  ASFW
//
//  Created by Alexander Shabelnikov on 21.09.2025.
//

import SwiftUI
@main
struct ASFWApp: App {
    @StateObject private var snapshotCommands = SaffireSnapshotCommandContext()
    var body: some Scene {
        WindowGroup {
            ModernContentView().environment(\.saffireSnapshotCommands, snapshotCommands)
        }
        .defaultSize(width: 1000, height: 700)
        .commands {SaffireSnapshotCommands(context: snapshotCommands)}
    }
}
