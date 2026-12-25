//
//  SimpleAudioEncoderApp.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import SwiftUI
import AppKit

/// アプリ機能の有効／無効フラグ
enum AppFeatures {
    /// 実行ログの表示エリアを出すか。隠していてもログの記録は続く。出すには `true` に変更する
    static let isLogDisplayEnabled = false
}

// アプリのライフサイクルを制御するためのDelegate
class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 通常のアプリケーションとして動作させ、ドックにアイコンを表示し、ウィンドウをフォアグラウンドに持ってくる
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // すべてのウィンドウが閉じられたらアプリを終了する
        return true
    }
}

@main
struct SimpleAudioEncoderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = AudioEncoderStore(aiSettings: .shared)
    @ObservedObject private var localization = LocalizationManager.shared
    
    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .environment(\.locale, localization.resolvedLanguage.locale)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                Divider()
                Menu(L10n.menuLanguage) {
                    Picker(L10n.menuLanguage, selection: $localization.language) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.menuDisplayName(in: localization.resolvedLanguage))
                                .tag(lang)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
        }
        
        Settings {
            SettingsView(settings: .shared)
                .environment(\.locale, localization.resolvedLanguage.locale)
        }
    }
}
