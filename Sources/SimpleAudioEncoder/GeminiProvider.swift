//
//  GeminiProvider.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// Google の Gemini（generateContent API）
struct GeminiProvider: AIProvider {
    private static let baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!
    
    let name = "Gemini"
    let consoleName = "Google AI Studio"
    let apiKeyURL = URL(string: "https://aistudio.google.com/apikey")!
    let usageURL = URL(string: "https://aistudio.google.com/usage")!
    let storageName = "Gemini"
    
    /// Google が最新版へ差し替えるエイリアスを使う
    let models = [
        AIModel(name: "gemini-pro-latest", japaneseName: "Pro", englishName: "Pro"),
        AIModel(name: "gemini-flash-latest", japaneseName: "Flash", englishName: "Flash"),
        Self.flashLite
    ]
    let recommendedModel = Self.flashLite
    let alternativeModelName = "Flash"
    
    private static let flashLite = AIModel(
        name: "gemini-flash-lite-latest",
        japaneseName: "Flash Lite (推奨)",
        englishName: "Flash Lite (Recommended)"
    )
    
    /// モデル一覧を 1 件だけ取得する
    func keyValidationRequest(apiKey: String) -> URLRequest {
        var components = URLComponents(
            url: Self.baseURL.appendingPathComponent("models"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "pageSize", value: "1")]
        return Self.request(url: components.url!, apiKey: apiKey)
    }
    
    func generationRequest(
        apiKey: String,
        model: AIModel,
        systemInstruction: String,
        userText: String,
        responseSchema: [String: Any]?
    ) throws -> URLRequest {
        let url = Self.baseURL.appendingPathComponent("models/\(model.name):generateContent")
        var request = Self.request(url: url, apiKey: apiKey)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "system_instruction": ["parts": [["text": systemInstruction]]],
            "contents": [["role": "user", "parts": [["text": userText]]]]
        ]
        if let responseSchema {
            body["generationConfig"] = [
                "responseMimeType": "application/json",
                "responseJsonSchema": responseSchema
            ] as [String: Any]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    
    private static func request(url: URL, apiKey: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        return request
    }
    
    func decodeResponse(_ data: Data) throws -> AIResponse {
        try JSONDecoder().decode(GenerateContentBody.self, from: data).response
    }
    
    /// キーが無効なときも 400 が返るので、HTTP 番号だけでなく reason も見る
    func readError(statusCode: Int, data: Data) -> (kind: AIServiceError.Kind, message: String) {
        let body = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
        let reasons = body?.details?.compactMap(\.reason) ?? []
        let isKeyInvalid = reasons.contains { $0 == "API_KEY_INVALID" || $0 == "API_KEY_EXPIRED" }
        return (isKeyInvalid ? .invalidAPIKey : .init(statusCode: statusCode), body?.message ?? "")
    }
}

// MARK: - 応答の形

private struct ErrorBody: Decodable {
    struct APIError: Decodable {
        struct Detail: Decodable {
            let reason: String?
        }
        let message: String?
        let details: [Detail]?
    }
    let error: APIError
}

private struct GenerateContentBody: Decodable {
    struct Candidate: Decodable {
        struct Content: Decodable {
            struct Part: Decodable {
                let text: String?
                let thought: Bool?
            }
            let parts: [Part]?
        }
        let content: Content?
        let finishReason: String?
    }
    struct UsageMetadata: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let thoughtsTokenCount: Int?
    }
    struct PromptFeedback: Decodable {
        let blockReason: String?
    }
    
    let candidates: [Candidate]?
    let usageMetadata: UsageMetadata?
    let promptFeedback: PromptFeedback?
    
    var response: AIResponse {
        let candidate = candidates?.first
        let text = (candidate?.content?.parts ?? [])
            .filter { $0.thought != true }
            .compactMap(\.text)
            .joined()
        return AIResponse(
            text: text,
            usage: AIUsage(
                inputTokens: usageMetadata?.promptTokenCount ?? 0,
                outputTokens: (usageMetadata?.candidatesTokenCount ?? 0) + (usageMetadata?.thoughtsTokenCount ?? 0)
            ),
            finishReason: candidate?.finishReason,
            blockReason: promptFeedback?.blockReason
        )
    }
}
