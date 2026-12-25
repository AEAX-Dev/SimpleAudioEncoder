//
//  AISettingsStore.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// AI の累積利用状況
struct AIUsageStats: Codable, Equatable, Sendable {
    /// 集計を始めた日時（API キー未設定なら nil）
    var startDate: Date? = nil
    var inputTokens = 0
    var outputTokens = 0
    /// 「メタデータを自動取得 (AIを利用)」ボタンを押して、盤が決まった回数（そのあとの整形が成功したかどうかは問わない）
    var fetchButtonPresses = 0
    
    var totalTokens: Int { inputTokens + outputTokens }
}

extension AIUsageStats {
    /// 回数の項目がない、以前のバージョンで保存した統計も読めるようにする
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        startDate = try container.decodeIfPresent(Date.self, forKey: .startDate)
        inputTokens = try container.decode(Int.self, forKey: .inputTokens)
        outputTokens = try container.decode(Int.self, forKey: .outputTokens)
        fetchButtonPresses = try container.decodeIfPresent(Int.self, forKey: .fetchButtonPresses) ?? 0
    }
}

/// AI 機能の設定・API キー・累積利用状況を管理する
@MainActor
final class AISettingsStore: ObservableObject {
    static let shared = AISettingsStore()
    
    /// ベンダーを問わず共通の設定の保存名（"Gemini" を含むものも、保存済みの値を読めるように変えない）
    private enum Key {
        static let isEnabled = "SimpleAudioEncoder.Gemini.Enabled"
        static let preferences = "SimpleAudioEncoder.Formatting.Preferences"
    }
    
    enum Activity: Equatable {
        case savingKey
        case deletingKey
    }
    
    private let defaults: UserDefaults
    private let keychain: KeychainService
    let api: AIFormattingService
    
    var provider: any AIProvider { api.provider }
    
    // モデルと累積利用状況は、ベンダーごとに保存する
    private static func modelKey(for provider: any AIProvider) -> String {
        "SimpleAudioEncoder.\(provider.storageName).Model"
    }
    private static func usageStatsKey(for provider: any AIProvider) -> String {
        "SimpleAudioEncoder.\(provider.storageName).UsageStats"
    }
    
    @Published var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Key.isEnabled) }
    }
    @Published var model: AIModel {
        didSet { defaults.set(model.name, forKey: Self.modelKey(for: provider)) }
    }
    /// 書き方と値の選び方の好み
    @Published var preferences: FormattingPreferences {
        didSet { defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.preferences) }
    }
    @Published private(set) var hasAPIKey: Bool
    @Published private(set) var stats: AIUsageStats
    /// 設定画面で実行中の処理
    @Published private(set) var activity: Activity? = nil
    
    /// キーを差し替え・削除するたびに変わる番号。前のキーで送ったリクエストの消費量を、新しいキーの統計へ混ぜないために使う
    private(set) var keyGeneration = 0
    
    init(
        defaults: UserDefaults = .standard,
        keychain: KeychainService? = nil,
        api: AIFormattingService = AIFormattingService(provider: GeminiProvider())
    ) {
        self.defaults = defaults
        let provider = api.provider
        let keychain = keychain ?? .apiKey(for: provider)
        self.keychain = keychain
        self.api = api
        self.isEnabled = defaults.bool(forKey: Key.isEnabled)
        let savedModel = defaults.string(forKey: Self.modelKey(for: provider))
        self.model = provider.models.first { $0.name == savedModel } ?? provider.recommendedModel
        self.preferences = defaults.data(forKey: Key.preferences)
            .flatMap { try? JSONDecoder().decode(FormattingPreferences.self, from: $0) } ?? FormattingPreferences()
        self.hasAPIKey = keychain.exists()
        self.stats = Self.loadStats(from: defaults, provider: provider)
    }
    
    /// メイン画面に「メタデータを自動取得 (AIを利用)」を出すか
    var isAIFetchAvailable: Bool { isEnabled && hasAPIKey }
    
    // MARK: - API キー
    
    /// 保存されている API キーを返す。キーチェーンの確認ダイアログで待つことがあるため、別スレッドで読む
    func loadAPIKey() async throws -> String {
        let keychain = self.keychain
        guard let key = try await Task.detached(operation: { try keychain.read() }).value else {
            hasAPIKey = false
            throw AIServiceError(provider: provider, kind: .missingAPIKey)
        }
        return key
    }
    
    /// キーが有効かベンダーに確認してから保存する。無効・通信エラーの場合は今のキーと統計を変えない
    func validateAndSaveAPIKey(_ rawKey: String) async throws {
        let newKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard activity == nil, !newKey.isEmpty else { return }
        activity = .savingKey
        defer { activity = nil }
        
        try await api.validateAPIKey(newKey)
        let keychain = self.keychain
        let isSameKey = try await Task.detached {
            // 以前のキーを読めない場合は、別のキーとして扱う
            let isSame = (try? keychain.read()) == newKey
            if !isSame {
                try keychain.save(newKey)
            }
            return isSame
        }.value
        
        hasAPIKey = true
        if !isSameKey || stats.startDate == nil {
            keyGeneration += 1
            updateStats(AIUsageStats(startDate: Date()))
        }
    }
    
    func deleteAPIKey() async throws {
        guard activity == nil else { return }
        activity = .deletingKey
        defer { activity = nil }
        
        let keychain = self.keychain
        try await Task.detached { try keychain.delete() }.value
        hasAPIKey = false
        keyGeneration += 1
        updateStats(AIUsageStats())
    }
    
    // MARK: - 累積利用状況
    
    /// 消費量を加算して保存する。送信後にキーが変わっていた場合は加算しない
    func recordUsage(_ usage: AIUsage, keyGeneration generation: Int) {
        guard generation == keyGeneration else { return }
        var updated = stats
        updated.inputTokens += usage.inputTokens
        updated.outputTokens += usage.outputTokens
        updateStats(updated)
    }
    
    /// 自動取得で盤が決まった回数を 1 増やして保存する。途中でキーが変わっていた場合は数えない
    func recordFetchButtonPress(keyGeneration generation: Int) {
        guard generation == keyGeneration else { return }
        var updated = stats
        updated.fetchButtonPresses += 1
        updateStats(updated)
    }
    
    /// 保存されている値と API キーの有無を読み直す
    func refresh() {
        stats = Self.loadStats(from: defaults, provider: provider)
        hasAPIKey = keychain.exists()
    }
    
    func resetStats() {
        updateStats(AIUsageStats(startDate: Date()))
    }
    
    private func updateStats(_ newValue: AIUsageStats) {
        stats = newValue
        defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.usageStatsKey(for: provider))
    }
    
    private static func loadStats(from defaults: UserDefaults, provider: any AIProvider) -> AIUsageStats {
        defaults.data(forKey: usageStatsKey(for: provider))
            .flatMap { try? JSONDecoder().decode(AIUsageStats.self, from: $0) } ?? AIUsageStats()
    }
}
