//
//  ReleaseSearchTests.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import XCTest
@testable import SimpleAudioEncoder

/// MusicBrainz の代役。届いた順に要求を記録し、決めた応答を返す
private final class StubMusicBrainz: URLProtocol {
    enum Request: Equatable {
        case labelSearch
        case nameSearch(offset: Int)
        case lengthSearch
        case release(String)
    }
    nonisolated(unsafe) static var requests: [Request] = []
    /// 応答の JSON（nil なら混雑の 503）
    nonisolated(unsafe) static var respond: (Request) -> [String: Any]? = { _ in nil }
    nonisolated(unsafe) static var busyHeaders: [String: String] = [:]
    
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    
    override func startLoading() {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        let kind: Request
        if url.path.contains("discid") {
            kind = .lengthSearch
        } else if let query = value("query") {
            kind = query.contains("label:") ? .labelSearch : .nameSearch(offset: Int(value("offset") ?? "") ?? 0)
        } else {
            kind = .release(url.lastPathComponent)
        }
        Self.requests.append(kind)
        let body = Self.respond(kind)
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 503 : 200, httpVersion: nil, headerFields: body == nil ? Self.busyHeaders : nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body ?? [:])) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// 使える盤が見つかったところで通信をやめることを確かめる
final class ReleaseSearchTests: XCTestCase {
    private let clue = ReleaseClue(
        artistNames: ["Bernard Haitink"], albumTitle: "Symphony No.1", label: "Philips Classics",
        catalogNumber: "420 537-2", durations: [100, 200], discNumbers: [nil, nil]
    )
    
    private func release(
        _ id: String, lengths: [Int?] = [100, 200], number: String? = nil, otherDiscs: Int = 0
    ) -> [String: Any] {
        func medium(_ position: Int, _ lengths: [Int?]) -> [String: Any] {
            ["position": position, "track-count": lengths.count, "tracks": lengths.enumerated().map { index, length in
                ["position": index + 1, "title": "t", "length": length.map { $0 * 1000 } ?? NSNull()] as [String: Any]
            }]
        }
        return [
            "id": id, "title": "Symphony No. 1",
            "artist-credit": [["name": "Bernard Haitink"]],
            "label-info": [["catalog-number": number ?? "OTHER \(id)", "label": ["name": "Philips"]] as [String: Any]],
            "media": [medium(1, lengths)] + (0..<otherDiscs).map { medium($0 + 2, [1, 2, 3]) }
        ]
    }
    
    /// 検索結果と詳細を同じ盤の一覧から返す代役で探す
    private func search(
        label: [[String: Any]] = [], name: [[String: Any]] = [], total: Int? = nil, lengths: [[String: Any]] = [],
        clue: ReleaseClue? = nil, busyCount: Int = 0,
        busyHeaders: [String: String] = [:], retryInterval: Duration = .milliseconds(1), failureLog: @escaping @Sendable (String) async -> Void = { _ in }
    ) async throws -> (ids: [String], requests: [StubMusicBrainz.Request], count: MusicBrainzService.RequestCount) {
        var busy = busyCount
        StubMusicBrainz.requests = []
        StubMusicBrainz.busyHeaders = busyHeaders
        StubMusicBrainz.respond = { request in
            if busy > 0 {
                busy -= 1
                return nil
            }
            switch request {
            case .labelSearch: return ["count": label.count, "releases": label]
            case .nameSearch(let offset): return ["count": total ?? name.count, "releases": offset == 0 ? name : []]
            case .lengthSearch: return ["releases": lengths]
            case .release(let id): return (label + name).first { $0["id"] as? String == id }
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubMusicBrainz.self]
        let service = MusicBrainzService(session: URLSession(configuration: configuration), requestInterval: .milliseconds(1), retryInterval: retryInterval)
        await service.setFailureLog(failureLog)
        let result = try await service.searchCandidates(for: clue ?? self.clue)
        return (result.candidates.map(\.id), StubMusicBrainz.requests, await service.requestCount)
    }
    
    func testStopsAtFirstMatchWithLabel() async throws {
        let result = try await search(label: [release("a"), release("b")], name: [release("c")])
        XCTAssertEqual(result.requests, [.labelSearch, .release("a")])
        XCTAssertEqual(result.count, .init(total: 2, failed: 0))
    }
    
    /// 長さが未登録でも、品番が一致すれば終える。一致しなければ広い検索へ進み、調べた盤は取り直さない
    func testReleaseWithoutLengthsNeedsCatalogNumber() async throws {
        let matching = try await search(label: [release("a", lengths: [nil, nil], number: "420537-2")])
        XCTAssertEqual(matching.requests, [.labelSearch, .release("a")])
        
        let unknown = release("a", lengths: [nil, nil])
        let other = try await search(label: [unknown], name: [unknown, release("b")])
        XCTAssertEqual(other.requests, [.labelSearch, .release("a"), .nameSearch(offset: 0), .release("b")])
        XCTAssertEqual(other.ids, ["a", "b"])
    }
    
    func testNextPageIsReadOnlyWhenNeeded() async throws {
        let found = try await search(name: [release("a", lengths: [100, 300]), release("b")], total: 203)
        XCTAssertEqual(found.requests, [.labelSearch, .nameSearch(offset: 0), .release("a"), .release("b")])
        
        // 続きを読む前に調べるのは 3 件まで
        let wrong = (1...5).map { release("\($0)", lengths: [100, 300]) }
        let missed = try await search(name: wrong, total: 203)
        XCTAssertEqual(Array(missed.requests.prefix(6)), [
            .labelSearch, .nameSearch(offset: 0), .release("1"), .release("2"), .release("3"), .nameSearch(offset: 5)
        ])
        XCTAssertEqual(missed.requests.last, .lengthSearch)
        XCTAssertEqual(missed.ids.count, 5)
    }
    
    /// 差が 8 秒を超える盤が先に見つかっても、同じ検索の残りを調べる。8 秒以内の盤があればそこで終え、なければ次の検索には進まない
    func testFartherReleaseDoesNotStopTheLookups() async throws {
        let far = release("far", lengths: [100, 211])
        let closer = try await search(label: [far, release("near", lengths: [100, 207]), release("rest")], name: [release("c")])
        XCTAssertEqual(closer.requests, [.labelSearch, .release("far"), .release("near")])
        
        let wrong = (1...3).map { release("\($0)", lengths: [100, 300]) }
        let onlyFar = try await search(label: [far] + wrong, name: [release("c")])
        XCTAssertEqual(onlyFar.requests, [.labelSearch, .release("far"), .release("1"), .release("2"), .release("3")])
        
        // 続きのページがあっても読まず、読んだページの残りだけを調べる
        let paged = try await search(name: [far] + wrong, total: 203)
        XCTAssertEqual(paged.requests, [
            .labelSearch, .nameSearch(offset: 0), .release("far"), .release("1"), .release("2"), .release("3")
        ])
        
        // 品番が一致しても、差が 8 秒を超える間は残りを調べる
        let numbered = try await search(label: [release("far", lengths: [100, 211], number: "420 537-2"), release("near")])
        XCTAssertEqual(numbered.ids, ["far", "near"])
    }
    
    /// 差が 8 秒以内なら、全集の中の 1 枚に当たる盤でもそこで終える
    func testBoxSetStopsTheSearch() async throws {
        let result = try await search(label: [release("box", otherDiscs: 1), release("single")], name: [release("c")])
        XCTAssertEqual(result.requests, [.labelSearch, .release("box")])
        
        let afterFar = try await search(label: [release("far", lengths: [100, 211]), release("box", otherDiscs: 1), release("rest")])
        XCTAssertEqual(afterFar.requests, [.labelSearch, .release("far"), .release("box")])
    }
    
    func testLengthSearchIsTheLastResort() async throws {
        let unnamed = ReleaseClue(artistNames: [], albumTitle: nil, label: "Philips", durations: [100, 200], discNumbers: [nil, nil])
        let result = try await search(lengths: [release("a")], clue: unnamed)
        XCTAssertEqual(result.requests, [.lengthSearch])
        XCTAssertEqual(result.ids, ["a"])
    }
    
    func testLookupsAreLimitedAndBusyResponsesAreCounted() async throws {
        let wrong = (1...30).map { release("\($0)", lengths: [100, 300]) }
        let result = try await search(label: Array(wrong.prefix(20)), name: wrong)
        XCTAssertEqual(result.ids.count, 10)
        XCTAssertEqual(result.count.total, 13)
        
        let busy = try await search(label: [release("a")], busyCount: 2)
        XCTAssertEqual(busy.count, .init(total: 4, failed: 2))
    }
    
    /// 混雑が続くときは、別の探し方で通信を重ねずにやめる
    func testBusyServerStopsTheSearch() async throws {
        do {
            _ = try await search(label: [release("a")], busyCount: .max)
            XCTFail("混雑のエラーになるはず")
        } catch is MusicBrainzError {
            XCTAssertEqual(StubMusicBrainz.requests, Array(repeating: .labelSearch, count: 7))
        }
    }
    
    func testServerDelayIsFollowedAndLogged() async throws {
        actor Log {
            var messages: [String] = []
            func add(_ message: String) { messages.append(message) }
        }
        let log = Log()
        let start = ContinuousClock.now
        _ = try await search(
            label: [release("a")], busyCount: 1,
            busyHeaders: ["Retry-After": "2", "X-RateLimit-Remaining": "0"], failureLog: { await log.add($0) }
        )
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .seconds(2))
        let messages = await log.messages
        XCTAssertEqual(messages.count, 1)
        for part in ["HTTP 503", "Retry-After: 2", "X-RateLimit-Remaining: 0"] {
            XCTAssertTrue(messages[0].contains(part), messages[0])
        }
        
        // 長すぎる指定なら、待たずに終える
        do {
            _ = try await search(label: [release("a")], busyCount: 1, busyHeaders: ["Retry-After": "3600"])
            XCTFail("混雑のエラーになるはず")
        } catch is MusicBrainzError {
            XCTAssertEqual(StubMusicBrainz.requests, [.labelSearch])
        }
    }
    
    /// 断られたあとは毎回同じ時間を空け、断られていないときは通常の間隔のまま送る
    func testRetriesAreEvenlySpaced() async throws {
        XCTAssertEqual(MusicBrainzService.defaultRetryInterval, .seconds(3))
        let start = ContinuousClock.now
        _ = try await search(label: [release("a")], busyCount: 3, retryInterval: .milliseconds(300))
        let elapsed = ContinuousClock.now - start
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(900))
        XCTAssertLessThan(elapsed, .milliseconds(1700))
    }
    
    func testRetryDelayAndFailureReason() {
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(MusicBrainzService.retryDelay(from: "5"), .seconds(5))
        XCTAssertEqual(MusicBrainzService.retryDelay(from: "Thu, 01 Jan 1970 00:00:07 GMT", now: now), .seconds(7))
        for value in [nil, "0", "-1", "later", "nan"] { XCTAssertNil(MusicBrainzService.retryDelay(from: value)) }
        
        let response = HTTPURLResponse(
            url: URL(string: "https://example.com")!, statusCode: 503, httpVersion: nil, headerFields: ["X-RateLimit-Zone": "ip 192.0.2.10"]
        )!
        let reason = MusicBrainzService.failureReason(response, body: Data("busy\n 2001:db8:1:2:3:4:5:6 at 12:34:56".utf8))
        XCTAssertEqual(reason, "HTTP 503 / X-RateLimit-Zone: ip *** / busy *** at 12:34:56")
    }
    
    func testLabelCondition() {
        func query(_ label: String?) -> String? {
            MusicBrainzService.searchQuery(
                for: ReleaseClue(artistNames: ["A"], albumTitle: "Title", label: label, catalogNumber: "420 537-2", durations: [1], discNumbers: [nil]),
                usesLabel: true
            )
        }
        XCTAssertEqual(query("Philips Digital Classics"), #"artist:(("A")) AND release:("Title") AND label:("Philips")"#)
        XCTAssertEqual(query("Deutsche Grammophon"), #"artist:(("A")) AND release:("Title") AND label:("Deutsche" OR "Grammophon")"#)
        XCTAssertNil(query(nil))
        XCTAssertNil(query(""))
    }
}
