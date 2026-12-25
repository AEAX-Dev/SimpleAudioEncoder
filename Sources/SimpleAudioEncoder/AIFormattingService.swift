//
//  AIFormattingService.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// AI へメタデータの整形を頼む窓口。送信・再試行・ログ・応答の読み取りを受け持ち、ベンダーごとの違いは `AIProvider` に任せる
struct AIFormattingService: Sendable {
    /// 応答は標準の 60 秒を超えることがあるため長めに待つ
    private static let generateTimeout: TimeInterval = 300
    private static let validateTimeout: TimeInterval = 30
    /// サーバーが指定する待ち時間に従う上限（秒）
    private static let maxRetryAfter = 60
    
    /// 失敗した通信の内容。外へは error だけを投げ、diagnostics はログに使う
    private struct RequestFailure: Error {
        let error: AIServiceError
        /// サーバーが指定した待ち時間（秒）
        var retryAfter: Int?
        let diagnostics: String
    }
    
    let provider: any AIProvider
    private let session: URLSession
    /// 混雑などの一時的なエラーのとき、再試行までに待つ時間（この回数だけ再試行する）
    private let retryDelays: [Duration]
    static let defaultRetryDelays: [Duration] = [5, 5, 10, 10, 10].map { .seconds($0) }
    
    init(
        provider: any AIProvider,
        session: URLSession = URLSession(configuration: .ephemeral),
        retryDelays: [Duration] = AIFormattingService.defaultRetryDelays
    ) {
        self.provider = provider
        self.session = session
        self.retryDelays = retryDelays
    }
    
    /// API キーが有効かを確認する（トークンは消費しない）
    func validateAPIKey(_ apiKey: String) async throws {
        do {
            _ = try await send(apiKey: apiKey, timeout: Self.validateTimeout) {
                provider.keyValidationRequest(apiKey: apiKey)
            }
        } catch let failure as RequestFailure {
            throw failure.error
        }
    }
    
    /// 特定した盤の情報を渡し、メタデータの部品に分けて書き方をそろえるよう依頼する。
    /// サーバー側の一時的なエラー（HTTP 5xx）は、数秒おきに再試行する。サーバーが待ち時間を指定したときは、それより早くは送らない。利用上限やキーの誤りは再試行しない
    /// - Parameter onRetry: 再試行を待ち始めるときに、何回目か・全体の回数・待つ時間を知らせる
    /// - Parameter log: 送るたびに、かかった時間と、失敗したときの詳しい内容を知らせる（API キーは含めない）
    func formatMetadata(
        apiKey: String,
        model: AIModel,
        preferences: FormattingPreferences,
        request: MetadataFormattingRequest,
        onRetry: @Sendable (_ attempt: Int, _ total: Int, _ delay: Duration) async -> Void = { _, _, _ in },
        log: @Sendable (_ message: String) async -> Void = { _ in }
    ) async throws -> AIResponse {
        let userText = try request.dataJSON()
        var attempt = 0
        while true {
            let start = ContinuousClock.now
            func summary() -> String {
                let seconds = String(format: "%.1f", (ContinuousClock.now - start) / .seconds(1))
                return L10n.tr(
                    "\(provider.name) へ送信（\(attempt + 1) 回目・モデル: \(model.name)・\(seconds) 秒）",
                    "Sent to \(provider.name) (Attempt \(attempt + 1), Model: \(model.name), \(seconds) sec)"
                )
            }
            do {
                let response = try await generate(
                    apiKey: apiKey,
                    model: model,
                    systemInstruction: request.systemInstruction(preferences: preferences),
                    userText: userText,
                    responseSchema: request.responseSchema
                )
                await log(summary() + ": HTTP 200")
                return response
            } catch let failure as RequestFailure {
                await log(summary() + ": " + failure.diagnostics)
                guard failure.error.isTemporary, attempt < retryDelays.count else { throw failure.error }
                var delay = retryDelays[attempt]
                // サーバーの指定の方が長ければ従う（長すぎる指定は待たずに、利用者に任せる）
                if let retryAfter = failure.retryAfter {
                    guard retryAfter <= Self.maxRetryAfter else { throw failure.error }
                    delay = max(delay, .seconds(retryAfter))
                }
                attempt += 1
                await onRetry(attempt, retryDelays.count, delay)
                try await Task.sleep(for: delay)
            }
        }
    }
    
    /// 応答の本文を返す。本文がなければ理由つきのエラーにする
    func requireText(of response: AIResponse) throws -> String {
        guard !response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIServiceError(
                provider: provider,
                kind: .emptyResponse,
                detail: response.blockReason ?? response.finishReason ?? ""
            )
        }
        return response.text
    }
    
    // MARK: - 応答からの JSON 抽出
    
    /// 応答テキストから JSON を取り出し、メタデータの部品として読み込む。
    /// 前後に説明文やコードブロックの記号があっても、JSON の部分だけを読む
    static func extractParts(from text: String) throws -> FormattedParts {
        var candidates: [String] = []
        if let fence = text.range(of: "```"),
           let closing = text.range(of: "```", range: fence.upperBound..<text.endIndex),
           let json = outermostObject(in: text[fence.upperBound..<closing.lowerBound]) {
            candidates.append(json)
        }
        if let json = outermostObject(in: text[...]) {
            candidates.append(json)
        }
        
        var firstError: Error?
        for candidate in candidates {
            do {
                return try JSONDecoder().decode(FormattedParts.self, from: Data(candidate.utf8))
            } catch {
                // 頼んだ部品がそろっていない JSON は、依頼への回答ではないので失敗として扱う
                firstError = firstError ?? AIMetadataError.noMetadata
            }
        }
        throw firstError ?? AIMetadataError.noJSON
    }
    
    /// 最初の { から最後の } までを返す
    private static func outermostObject(in text: Substring) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start < end else { return nil }
        return String(text[start...end])
    }
    
    // MARK: - 通信
    
    private func generate(
        apiKey: String,
        model: AIModel,
        systemInstruction: String,
        userText: String,
        responseSchema: [String: Any]?
    ) async throws -> AIResponse {
        let data = try await send(apiKey: apiKey, timeout: Self.generateTimeout) {
            try provider.generationRequest(
                apiKey: apiKey,
                model: model,
                systemInstruction: systemInstruction,
                userText: userText,
                responseSchema: responseSchema
            )
        }
        guard let response = try? provider.decodeResponse(data) else {
            throw failure(.invalidResponse, diagnostics: "HTTP 200, unreadable body")
        }
        return response
    }
    
    private func send(apiKey: String, timeout: TimeInterval, makeRequest: () throws -> URLRequest) async throws -> Data {
        // ヘッダーに入れられない文字を含むキーは送らない
        guard !apiKey.isEmpty, apiKey.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
            throw failure(.invalidAPIKey, diagnostics: "invalid characters in the API key")
        }
        var request = try makeRequest()
        request.timeoutInterval = timeout
        
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled:
                throw CancellationError()
            case .timedOut:
                throw failure(.timedOut, diagnostics: "URLError \(error.code.rawValue)")
            default:
                throw failure(
                    .network,
                    detail: error.localizedDescription,
                    diagnostics: "URLError \(error.code.rawValue): \(error.localizedDescription)"
                )
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw failure(.invalidResponse, diagnostics: "not an HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw failure(response: http, data: data, apiKey: apiKey)
        }
        return data
    }
    
    private func failure(_ kind: AIServiceError.Kind, detail: String = "", diagnostics: String) -> RequestFailure {
        RequestFailure(error: AIServiceError(provider: provider, kind: kind, detail: detail), diagnostics: diagnostics)
    }
    
    private func failure(response: HTTPURLResponse, data: Data, apiKey: String) -> RequestFailure {
        // ベンダーのメッセージにはキーそのものが含まれることがあるので伏せる
        let (kind, message) = provider.readError(statusCode: response.statusCode, data: data)
        let detail = message.replacingOccurrences(of: apiKey, with: "•••")
        
        let retryAfterText = response.value(forHTTPHeaderField: "Retry-After")
        var parts = ["HTTP \(response.statusCode)"]
        if let retryAfterText { parts.append("Retry-After: \(retryAfterText)") }
        // status・reason・details（利用上限の種類や待ち時間）を落とさないよう、本文を 1 行にしてそのまま残す
        let body = (try? JSONSerialization.jsonObject(with: data))
            .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) }
            .map { String(decoding: $0, as: UTF8.self) } ?? String(decoding: data, as: UTF8.self)
        let masked = body.replacingOccurrences(of: apiKey, with: "•••")
        if !masked.isEmpty { parts.append(String(masked.prefix(3000))) }
        return RequestFailure(
            error: AIServiceError(provider: provider, kind: kind, detail: detail),
            retryAfter: retryAfterText.flatMap { Int($0) },
            diagnostics: parts.joined(separator: " / ")
        )
    }
}
