//
//  GeminiUsageStatsTests.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import XCTest
@testable import SimpleAudioEncoder

@MainActor
final class GeminiUsageStatsTests: XCTestCase {
    /// 並列で実行しても混ざらないよう、テストごとに保存先を分ける
    private var suiteName: String {
        "SimpleAudioEncoderTests." + name.filter { $0.isLetter }
    }
    private let statsKey = "SimpleAudioEncoder.Gemini.UsageStats"
    private var defaults: UserDefaults!
    
    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }
    
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }
    
    private func makeStore() -> AISettingsStore {
        AISettingsStore(
            defaults: defaults,
            keychain: KeychainService(service: suiteName, account: "none")
        )
    }
    
    /// 回数の項目がない以前の統計を読んでも、トークン数と統計開始日が消えない
    func testKeepsStatsSavedBeforePressCountExisted() {
        defaults.set(Data(#"{"startDate":804000000,"inputTokens":28012,"outputTokens":25266}"#.utf8), forKey: statsKey)
        
        let store = makeStore()
        XCTAssertEqual(store.stats.startDate, Date(timeIntervalSinceReferenceDate: 804_000_000))
        XCTAssertEqual(store.stats.totalTokens, 53278)
        XCTAssertEqual(store.stats.fetchButtonPresses, 0)
        
        store.recordFetchButtonPress(keyGeneration: store.keyGeneration)
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.stats.startDate, Date(timeIntervalSinceReferenceDate: 804_000_000))
        XCTAssertEqual(reloaded.stats.totalTokens, 53278)
        XCTAssertEqual(reloaded.stats.fetchButtonPresses, 1)
    }
    
    /// 未選択なら推奨のモデルを使い、選択済みのモデルは変えない
    func testDefaultModelDoesNotReplaceSavedModel() {
        XCTAssertEqual(makeStore().model.name, "gemini-flash-lite-latest")
        for name in ["gemini-pro-latest", "gemini-flash-latest", "gemini-flash-lite-latest"] {
            defaults.set(name, forKey: "SimpleAudioEncoder.Gemini.Model")
            XCTAssertEqual(makeStore().model.name, name)
        }
    }
    
    /// 保存済みのキーを読めるよう、キーチェーンの項目名を変えない
    func testKeychainItemIsUnchanged() {
        let keychain = KeychainService.apiKey(for: GeminiProvider())
        XCTAssertEqual(keychain.service, "com.simpleaudioencoder.SimpleAudioEncoder")
        XCTAssertEqual(keychain.account, "GeminiAPIKey")
    }
    
    /// リセットすると、回数もトークン数と一緒に 0 へ戻る
    func testResetClearsPressCount() {
        let store = makeStore()
        store.recordFetchButtonPress(keyGeneration: store.keyGeneration)
        store.recordFetchButtonPress(keyGeneration: store.keyGeneration)
        store.recordFetchButtonPress(keyGeneration: store.keyGeneration + 1)
        XCTAssertEqual(store.stats.fetchButtonPresses, 2)
        
        store.resetStats()
        XCTAssertEqual(store.stats.fetchButtonPresses, 0)
        XCTAssertEqual(store.stats.totalTokens, 0)
        XCTAssertNotNil(store.stats.startDate)
        XCTAssertEqual(makeStore().stats.fetchButtonPresses, 0)
    }
}
