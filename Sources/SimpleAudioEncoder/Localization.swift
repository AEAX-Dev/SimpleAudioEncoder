//
//  Localization.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import SwiftUI

/// アプリで選択可能な表示言語設定
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case ja
    case en
    
    var id: String { rawValue }
    
    /// 現在の設定を実際に表示する言語（日本語 / 英語）へ解決する
    var resolved: ResolvedLanguage {
        switch self {
        case .ja:
            return .ja
        case .en:
            return .en
        }
    }
    
    /// 保存済みの設定を返す。未設定（または以前の「システム設定」）のときは、macOS の言語から日本語／英語を選ぶ
    static func savedOrDefault(storageKey: String) -> AppLanguage {
        if let raw = UserDefaults.standard.string(forKey: storageKey),
           let saved = AppLanguage(rawValue: raw) {
            return saved
        }
        return detectSystemLanguage() == .ja ? .ja : .en
    }
    
    /// メニューに表示する言語名
    func menuDisplayName(in current: ResolvedLanguage) -> String {
        switch self {
        case .ja:
            return "日本語"
        case .en:
            return "English"
        }
    }
    
    /// macOS のシステム優先言語から日本語／英語を判定する
    private static func detectSystemLanguage() -> ResolvedLanguage {
        systemLanguageIdentifier.lowercased().hasPrefix("ja") ? .ja : .en
    }
    
    /// macOS で最も優先されている言語（例: "ja-JP"）
    private static var systemLanguageIdentifier: String {
        // アプリ固有の AppleLanguages 上書きに影響されないよう、まずグローバルドメインを参照する
        let globalLanguages = UserDefaults.standard
            .persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        return globalLanguages?.first ?? Locale.preferredLanguages.first ?? "en"
    }
    
    /// macOS の言語の英語名（例: "Japanese"）。AI への指示に使う
    static var systemLanguageEnglishName: String {
        Locale(identifier: "en").localizedString(forLanguageCode: systemLanguageCode) ?? "English"
    }
    
    /// macOS の言語のコード（例: "ja"）
    static var systemLanguageCode: String {
        Locale(identifier: systemLanguageIdentifier).language.languageCode?.identifier ?? "en"
    }
}

/// 解決済みの表示言語
enum ResolvedLanguage: String, Sendable {
    case ja
    case en
    
    var locale: Locale {
        Locale(identifier: rawValue)
    }
}

/// アプリ全体の表示言語を管理し、リアルタイム切替と永続化を行うマネージャ
@MainActor
final class LocalizationManager: ObservableObject {
    static let shared = LocalizationManager()
    
    private static let storageKey = "SimpleAudioEncoder.AppLanguage"
    
    @Published var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            persistAndApply(language)
        }
    }
    
    var resolvedLanguage: ResolvedLanguage {
        language.resolved
    }
    
    private init() {
        let initial = AppLanguage.savedOrDefault(storageKey: Self.storageKey)
        self.language = initial
        L10n.setCurrentLanguage(initial.resolved)
        applyAppleLanguages(for: initial)
    }
    
    private func persistAndApply(_ newLanguage: AppLanguage) {
        UserDefaults.standard.set(newLanguage.rawValue, forKey: Self.storageKey)
        applyAppleLanguages(for: newLanguage)
        L10n.setCurrentLanguage(newLanguage.resolved)
    }
    
    /// 次回起動時にシステム標準メニューやダイアログにも言語が反映されるよう AppleLanguages を同期する
    private func applyAppleLanguages(for language: AppLanguage) {
        switch language {
        case .ja:
            UserDefaults.standard.set(["ja"], forKey: "AppleLanguages")
        case .en:
            UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        }
    }
}

/// スレッドセーフなローカライズ文字列ヘルパー
enum L10n {
    private static let lock = NSLock()
    private static var _current: ResolvedLanguage = {
        AppLanguage.savedOrDefault(storageKey: "SimpleAudioEncoder.AppLanguage").resolved
    }()
    
    static var current: ResolvedLanguage {
        lock.lock()
        defer { lock.unlock() }
        return _current
    }
    
    static func setCurrentLanguage(_ language: ResolvedLanguage) {
        lock.lock()
        _current = language
        lock.unlock()
    }
    
    /// 現在の表示言語に応じて日本語または英語の文字列を返す
    static func tr(_ ja: String, _ en: String) -> String {
        current == .ja ? ja : en
    }
    
    // MARK: - 共通ラベル・メニュー
    
    static var menuLanguage: String {
        tr("言語", "Language")
    }
    
    static var fieldTitle: String { tr("タイトル", "Title") }
    static var fieldTrackNumber: String { tr("トラック番号", "Track #") }
    static var fieldTrackTotal: String { tr("トラック数", "Track Count") }
    static var fieldArtist: String { tr("アーティスト", "Artist") }
    static var fieldAlbum: String { tr("アルバム", "Album") }
    static var fieldAlbumTitle: String { tr("アルバム・タイトル", "Album Title") }
    static var fieldAlbumArtist: String { tr("アルバム・アーティスト", "Album Artist") }
    static var fieldComposer: String { tr("作曲家", "Composer") }
    static var fieldConductor: String { tr("指揮者", "Conductor") }
    static var fieldOrchestra: String { tr("オーケストラ", "Orchestra") }
    static var fieldGenre: String { tr("ジャンル", "Genre") }
    static var fieldYear: String { tr("年", "Year") }
    static var fieldComment: String { tr("コメント", "Comment") }
    static var fieldDiscNumber: String { tr("ディスク番号", "Disc #") }
    static var fieldLabel: String { tr("レーベル", "Label") }
    static var fieldCatalogNumber: String { tr("規格番号", "Catalog #") }
    static var classicalDisplayMode: String { tr("クラシック音楽用表示", "Classical Music Mode") }
}
