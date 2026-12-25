//
//  GeminiRetryTests.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import XCTest
@testable import SimpleAudioEncoder

/// 決めた順番の HTTP 番号を返す代役のサーバー
private final class StubServer: URLProtocol {
    nonisolated(unsafe) static var statusCodes: [Int] = []
    nonisolated(unsafe) static var requestCount = 0
    nonisolated(unsafe) static var retryAfter: String?
    
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    
    override func startLoading() {
        let statusCode = Self.statusCodes[min(Self.requestCount, Self.statusCodes.count - 1)]
        Self.requestCount += 1
        let body = statusCode == 200
            ? #"{"candidates":[{"content":{"parts":[{"text":"OK"}]}}]}"#
            : #"{"error":{"message":"bad key SECRET-KEY","status":"UNAVAILABLE","details":[{"reason":"STUB_REASON"}]}}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: Self.retryAfter.map { ["Retry-After": $0] })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private actor LogRecorder {
    private(set) var lines: [String] = []
    private(set) var retries: [String] = []
    func appendRetry(_ text: String) { retries.append(text) }
    func append(_ line: String) { lines.append(line) }
}

final class GeminiRetryTests: XCTestCase {
    private let logs = LogRecorder()
    
    private func format(_ statusCodes: [Int], delay: Duration = .milliseconds(1), retryAfter: String? = nil) async throws -> String {
        StubServer.statusCodes = statusCodes
        StubServer.requestCount = 0
        StubServer.retryAfter = retryAfter
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        let api = AIFormattingService(
            provider: GeminiProvider(),
            session: URLSession(configuration: configuration),
            retryDelays: Array(repeating: delay, count: AIFormattingService.defaultRetryDelays.count)
        )
        let release = IdentifiedRelease(
            release: ReleaseCandidate(id: "x", title: "x", artistNames: [], releaseYear: nil, media: []),
            assignments: [], maxDurationDifference: 0, isArtistMatched: true, isCatalogNumberMatched: false
        )
        let request = MetadataFormattingRequest(current: .empty(trackCount: 0), release: release, includesClassicalFields: false)
        return try await api.formatMetadata(apiKey: "SECRET-KEY", model: GeminiProvider().models[1], preferences: .init(), request: request, onRetry: {
            await logs.appendRetry("\($0)/\($1) \($2 / .seconds(1))")
        }, log: {
            await logs.append($0)
        }).text
    }
    
    func testTemporaryErrorsAreRetried() async throws {
        let text = try await format([503, 500, 200])
        XCTAssertEqual(text, "OK")
        XCTAssertEqual(StubServer.requestCount, 3)
        
        // 失敗の詳細は残すが、API キーは伏せる
        let lines = await logs.lines
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("HTTP 503") && lines[0].contains("UNAVAILABLE") && lines[0].contains("STUB_REASON"), lines[0])
        XCTAssertFalse(lines.joined().contains("SECRET-KEY"))
    }
    
    func testGivesUpAfterFiveRetries() async {
        XCTAssertEqual(AIFormattingService.defaultRetryDelays, [.seconds(5), .seconds(5), .seconds(10), .seconds(10), .seconds(10)])
        do {
            _ = try await format([503])
            XCTFail("エラーになるはず")
        } catch {
            XCTAssertEqual((error as? AIServiceError)?.isTemporary, true)
        }
        XCTAssertEqual(StubServer.requestCount, 6)
    }
    
    /// サーバーの指定が長ければそれに従い、短ければ決めた間隔のまま待つ
    func testServerDelayIsFollowed() async throws {
        _ = try await format([503, 200], retryAfter: "1")
        _ = try await format([503, 200], delay: .seconds(1.5), retryAfter: "1")
        let retries = await logs.retries
        XCTAssertEqual(retries, ["1/5 1.0", "1/5 1.5"])
    }
    
    func testLimitsAndKeyErrorsAreNotRetried() async {
        for statusCode in [429, 401, 403, 400, 404] {
            do {
                _ = try await format([statusCode, 200])
                XCTFail("HTTP \(statusCode) はエラーになるはず")
            } catch {}
            XCTAssertEqual(StubServer.requestCount, 1, "HTTP \(statusCode)")
        }
    }
    
    func testCancelStopsWaiting() async {
        let task = Task { try await format([503], delay: .seconds(60)) }
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("キャンセルされるはず")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(StubServer.requestCount, 1)
    }
}
