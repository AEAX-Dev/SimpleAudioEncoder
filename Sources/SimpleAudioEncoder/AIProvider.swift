//
//  AIProvider.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// AI のベンダーごとに違う部分（名前、モデル、送り先、送受信の形、エラーの読み方）。
/// 送信・再試行・ログ・エラーの文章は `AIFormattingService` と `AIServiceError` が受け持つ
protocol AIProvider: Sendable {
    /// 画面とログに出す名前
    var name: String { get }
    /// キーや利用上限を管理するページの名前
    var consoleName: String { get }
    var apiKeyURL: URL { get }
    var usageURL: URL { get }
    /// 設定の保存名と、キーチェーンの項目名に使う名前。変えると保存済みの設定が読めなくなる
    var storageName: String { get }
    
    /// 選択できるモデル。設定画面にはこの順で並ぶ
    var models: [AIModel] { get }
    /// まだモデルを選んでいないときに使うモデル
    var recommendedModel: AIModel { get }
    /// 選択中のモデルが使えないときに、例として勧めるモデルの名前
    var alternativeModelName: String { get }
    
    /// トークンを消費せずに、API キーが有効かを確かめるリクエスト
    func keyValidationRequest(apiKey: String) -> URLRequest
    /// - Parameter responseSchema: 応答の JSON の形（JSON Schema）。nil なら文章のまま受け取る
    func generationRequest(
        apiKey: String,
        model: AIModel,
        systemInstruction: String,
        userText: String,
        responseSchema: [String: Any]?
    ) throws -> URLRequest
    func decodeResponse(_ data: Data) throws -> AIResponse
    /// エラー応答の種類と、ベンダーからのメッセージを読み取る
    func readError(statusCode: Int, data: Data) -> (kind: AIServiceError.Kind, message: String)
}

/// 選択できるモデル
struct AIModel: Hashable, Sendable {
    /// API に渡すモデル名（設定にもこの名前で保存する）
    let name: String
    let japaneseName: String
    let englishName: String
    
    var displayName: String { L10n.tr(japaneseName, englishName) }
}

/// 1 回のリクエストで消費した量
struct AIUsage: Equatable, Sendable {
    var inputTokens: Int
    /// 思考トークンを含む
    var outputTokens: Int
}

/// AI の応答。本文が空でもトークンは消費されているため、使用量は本文と分けて受け取る
struct AIResponse: Sendable {
    let text: String
    let usage: AIUsage
    let finishReason: String?
    let blockReason: String?
}

/// AI との通信で起きたエラー
struct AIServiceError: LocalizedError {
    enum Kind: Equatable, Sendable {
        case missingAPIKey
        case invalidAPIKey
        case badRequest
        case permissionDenied
        case modelNotFound
        case quotaExceeded
        case serverError(statusCode: Int)
        case timedOut
        case network
        case emptyResponse
        case invalidResponse
        
        /// HTTP 番号だけから決まる種類
        init(statusCode: Int) {
            switch statusCode {
            case 400: self = .badRequest
            case 401: self = .invalidAPIKey
            case 402, 429: self = .quotaExceeded
            case 403: self = .permissionDenied
            case 404: self = .modelNotFound
            default: self = .serverError(statusCode: statusCode)
            }
        }
    }
    
    let provider: any AIProvider
    let kind: Kind
    /// ベンダーからのメッセージなど（API キーは含めない）
    var detail = ""
    
    /// 設定を変えずにもう一度送って、直る見込みがあるか（キーの誤りや使えないモデルは、設定を直す必要がある）
    var isWorthRetrying: Bool {
        switch kind {
        case .missingAPIKey, .invalidAPIKey, .badRequest, .permissionDenied, .modelNotFound:
            return false
        case .quotaExceeded, .serverError, .timedOut, .network, .emptyResponse, .invalidResponse:
            return true
        }
    }
    
    /// 時間をおけば直る見込みのある、サーバー側のエラーか
    var isTemporary: Bool {
        if case .serverError(let statusCode) = kind { return (500...599).contains(statusCode) }
        return false
    }
    
    var errorDescription: String? {
        switch kind {
        case .missingAPIKey:
            return L10n.tr(
                "\(provider.name) API キーが設定されていません。設定画面で API キーを保存してください。",
                "No \(provider.name) API key is set. Save an API key in Settings."
            )
        case .invalidAPIKey:
            return L10n.tr(
                "\(provider.name) API キーが無効です。キーが正しいか、\(provider.consoleName) で削除・停止されていないかを確認してください。",
                "The \(provider.name) API key is invalid. Check that it is correct and has not been deleted or disabled in \(provider.consoleName)."
            )
        case .badRequest:
            return L10n.tr(
                "リクエストが受け付けられませんでした。選択中のモデルが対応していない可能性があります。設定画面で別のモデル（\(provider.alternativeModelName) など）を試してください。",
                "The request was rejected. The selected model may not support this request. Try another model (such as \(provider.alternativeModelName)) in Settings."
            ) + detailSuffix
        case .permissionDenied:
            return L10n.tr(
                "この API キーでは利用が許可されていません。選択中のモデルが契約の対象外か、キーに制限がかかっている可能性があります。別のモデル（\(provider.alternativeModelName) など）を試すか、\(provider.consoleName) でキーの設定を確認してください。",
                "This API key is not allowed to make the request. The selected model may not be included in your plan, or the key may be restricted. Try another model (such as \(provider.alternativeModelName)), or check the key in \(provider.consoleName)."
            ) + detailSuffix
        case .modelNotFound:
            return L10n.tr(
                "選択中のモデルは利用できません（未提供または廃止）。設定画面で別のモデルを選択してください。",
                "The selected model is not available (not offered or retired). Choose another model in Settings."
            ) + detailSuffix
        case .quotaExceeded:
            return L10n.tr(
                "無料枠または選択中のモデルの利用上限に達しました。時間をおいて再試行するか、別のモデルを選択してください。課金設定と上限は \(provider.consoleName) で確認できます。",
                "The free tier or the selected model's limit has been reached. Try again later or choose another model. Billing and limits can be checked in \(provider.consoleName)."
            ) + detailSuffix
        case .serverError(let statusCode):
            return L10n.tr(
                "\(provider.name) のサーバーでエラーが発生しました（HTTP \(statusCode)）。時間をおいて再試行してください。",
                "The \(provider.name) server returned an error (HTTP \(statusCode)). Try again later."
            ) + detailSuffix
        case .timedOut:
            return L10n.tr(
                "\(provider.name) からの応答が時間内に届きませんでした。もう一度試すか、別のモデルを選択してください。",
                "\(provider.name) did not respond in time. Try again or choose another model."
            )
        case .network:
            return L10n.tr("\(provider.name) に接続できませんでした。", "Could not connect to \(provider.name).") + detailSuffix
        case .emptyResponse:
            return L10n.tr(
                "\(provider.name) の応答に本文がありませんでした。",
                "\(provider.name) returned no text."
            ) + detailSuffix
        case .invalidResponse:
            return L10n.tr(
                "\(provider.name) の応答を読み取れませんでした。",
                "Could not read the response from \(provider.name)."
            )
        }
    }
    
    private var detailSuffix: String {
        detail.isEmpty ? "" : L10n.tr("\n詳細: \(detail)", "\nDetails: \(detail)")
    }
}
