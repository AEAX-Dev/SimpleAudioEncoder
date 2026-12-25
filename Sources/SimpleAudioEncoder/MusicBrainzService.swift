//
//  MusicBrainzService.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

enum MusicBrainzError: LocalizedError {
    /// 混雑などで、再試行しても応答が得られなかった
    case busy
    case network(detail: String)
    case badResponse(statusCode: Int)
    
    var errorDescription: String? {
        switch self {
        case .busy:
            return L10n.tr(
                "MusicBrainz が混雑しています。しばらく時間をおいて、もう一度試してください。",
                "MusicBrainz is busy. Wait a while and try again."
            )
        case .network(let detail):
            return L10n.tr(
                "MusicBrainz に接続できませんでした。\n詳細: \(detail)",
                "Could not connect to MusicBrainz.\nDetails: \(detail)"
            )
        case .badResponse(let statusCode):
            return L10n.tr(
                "MusicBrainz の応答を読み取れませんでした（HTTP \(statusCode)）。",
                "Could not read the response from MusicBrainz (HTTP \(statusCode))."
            )
        }
    }
}

/// 音楽データベース MusicBrainz から盤の候補を集める。
/// アクセスは 1 秒に 1 回までという決まりがあるため、すべての通信をこの actor で順番に行う
actor MusicBrainzService {
    struct SearchResult: Sendable {
        /// 曲の長さまで分かっている候補
        var candidates: [ReleaseCandidate]
        /// 混雑などで調べきれなかった候補があるか
        var isIncomplete: Bool
    }
    
    private static let baseURL = URL(string: "https://musicbrainz.org/ws/2/")!
    /// 連絡先を含む名乗りが求められている
    private static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "SimpleAudioEncoder/\(version) ( https://github.com/AEAX-Dev )"
    }()
    private static let maxAttempts = 7
    /// 曲の長さを調べる盤の上限（1 件ごとに 1 秒以上かかるため）
    private static let maxLookups = 10
    /// そのうち、レーベルで絞った検索で調べる数の上限
    private static let maxLabelLookups = 5
    /// 検索結果に続きがあるとき、読む前に長さを調べる盤の数
    private static let maxEarlyLookups = 3
    /// 検索結果を読む回数の上限（1 回の通信で 100 件まで）
    private static let maxSearchPages = 3
    /// 長さを調べるときに、詳細もまとめて取得するディスク枚数の上限
    private static let maxMediaForDetails = 3
    /// サーバーが指定した待ち時間に従う上限。これより長ければ、送らずに終える
    private static let maxServerDelay: Duration = .seconds(60)
    /// CD 1 枚に収まる長さの上限（秒）
    private static let maxDiscDuration: TimeInterval = 80 * 60
    
    private let session: URLSession
    private let requestInterval: Duration
    /// 断られたあと、次に送るまでに空ける時間。混雑しているサーバーへの配慮として、通常の間隔より長くする
    private let retryInterval: Duration
    static let defaultRetryInterval: Duration = .seconds(3)
    /// 実際に通信した回数と、そのうち混雑などで応答が得られなかった回数
    struct RequestCount: Equatable, Sendable {
        var total = 0
        var failed = 0
    }
    private(set) var requestCount = RequestCount()
    /// 応答が得られなかったときに、その理由を受け取る
    private var failureLog: @Sendable (_ message: String) async -> Void = { _ in }
    private var lastRequestTime: ContinuousClock.Instant?
    private var nextRequestTime: ContinuousClock.Instant?
    /// 届いた応答を少しの間とっておき、途中で失敗したあとのやり直しを速くする
    private var cache: [URL: (data: Data, time: ContinuousClock.Instant)] = [:]
    private static let cacheLifetime: Duration = .seconds(15 * 60)
    
    init(
        session: URLSession = URLSession(configuration: .ephemeral),
        requestInterval: Duration = .milliseconds(1100),
        retryInterval: Duration = MusicBrainzService.defaultRetryInterval
    ) {
        self.session = session
        self.requestInterval = requestInterval
        self.retryInterval = retryInterval
    }
    
    func setFailureLog(_ log: @escaping @Sendable (_ message: String) async -> Void) {
        failureLog = log
    }
    
    // MARK: - 候補を集める
    
    /// 盤の候補を、通信の少ない探し方から順に集める。使える盤が見つかったところで終える。
    /// 1. レーベルで絞った名前の検索 2. レーベルを外した名前の検索 3. 曲の長さの並びでの検索
    func searchCandidates(
        for clue: ReleaseClue,
        log: @Sendable (_ message: String) async -> Void = { _ in }
    ) async throws -> SearchResult {
        var found: [ReleaseCandidate] = []
        var firstError: Error?
        
        if let query = Self.searchQuery(for: clue, usesLabel: true) {
            await log(L10n.tr("レーベルも使った検索条件: \(query)", "Search by name and label: \(query)"))
            do {
                try await search(query, for: clue, maxPages: 1, maxLookups: Self.maxLabelLookups, found: &found, log: log)
            } catch let error as MusicBrainzError {
                firstError = error
            }
        }
        if Self.canContinue(after: firstError), !Self.isSatisfied(by: found, clue: clue) {
            if let query = Self.searchQuery(for: clue) {
                await log(L10n.tr("名前での検索条件: \(query)", "Search by name: \(query)"))
                do {
                    try await search(
                        query, for: clue, maxPages: Self.maxSearchPages, maxLookups: Self.maxLookups - found.count,
                        found: &found, log: log
                    )
                } catch let error as MusicBrainzError {
                    firstError = firstError ?? error
                }
            } else {
                await log(L10n.tr(
                    "名前での検索は省略（アーティスト名が空欄のため）",
                    "Skipped the search by name (no artist name)"
                ))
            }
        }
        if Self.canContinue(after: firstError), ReleaseMatcher.identify(found, clue: clue).isEmpty {
            do {
                try await searchByLengths(for: clue, found: &found, log: log)
            } catch let error as MusicBrainzError {
                firstError = firstError ?? error
            }
        }
        
        if found.isEmpty, let firstError { throw firstError }
        return SearchResult(candidates: found, isIncomplete: firstError != nil)
    }
    
    /// 次の探し方へ進んでよいか。混雑や通信の失敗なら、続けても通信が増えるだけなのでやめる
    private static func canContinue(after error: Error?) -> Bool {
        switch error as? MusicBrainzError {
        case .busy, .network: false
        default: true
        }
    }
    
    /// 次の検索へ進まなくてよい盤が見つかったか
    private static func isSatisfied(by found: [ReleaseCandidate], clue: ReleaseClue) -> Bool {
        found.contains { ReleaseMatcher.isSufficient($0, clue: clue) || ReleaseMatcher.isAcceptable($0, clue: clue) }
    }
    
    /// 名前で探し、曲数の合う盤の長さを、見込みの高い順に調べる。調べた盤は `found` に加える。
    /// 差が 8 秒を超える盤しか見つからないうちは、より近い盤がないか、読み込んだ結果の残りも調べる
    private func search(
        _ query: String,
        for clue: ReleaseClue,
        maxPages: Int,
        maxLookups: Int,
        found: inout [ReleaseCandidate],
        log: @Sendable (_ message: String) async -> Void
    ) async throws {
        var results: [ReleaseCandidate] = []
        var total = 0
        var lookupCount = 0
        for pageIndex in 0..<maxPages {
            do {
                let data = try await get("release", ["query": query, "limit": "100", "offset": String(results.count)])
                let page = try Self.decode(MBReleaseList.self, from: data)
                results += page.releases.map(\.candidate)
                total = page.releases.isEmpty ? results.count : page.count ?? results.count
            } catch let error as MusicBrainzError {
                // 続きだけが読めなかったときは、読めた分で進める
                if results.isEmpty { throw error }
                total = results.count
            }
            var isLastPage = results.count >= total || pageIndex == maxPages - 1
            
            let matching = results.filter { ReleaseMatcher.canMatchTrackCount($0, trackCount: clue.durations.count) }
            let known = Set(found.map(\.id))
            let sorted = ReleaseMatcher.sortedForLookup(matching.filter { !known.contains($0.id) }, clue: clue)
            var targets: [ReleaseCandidate]
            if isLastPage {
                targets = Array(sorted.prefix(maxLookups - lookupCount))
            } else {
                // 続きを読む前に、見込みの高い盤だけを先に調べる（品番の合う盤は必ず先頭に並ぶ）
                let early = pageIndex == 0 ? Self.maxEarlyLookups : 0
                targets = sorted.prefix(maxLookups - lookupCount).enumerated()
                    .filter { $0.offset < early || ReleaseMatcher.isCatalogNumberMatched(clue: clue, release: $0.element) }
                    .map(\.element)
            }
            await log(L10n.tr(
                "検索結果: \(total) 件（うち \(results.count) 件を確認）、\(clue.durations.count) 曲に合うディスク: \(matching.count) 件、長さを調べるディスク: 最大 \(targets.count) 件",
                "Results: \(total) release(s) (\(results.count) checked), \(matching.count) fit \(clue.durations.count) track(s), checking lengths of up to \(targets.count)"
            ))
            if matching.isEmpty, isLastPage {
                for release in results.prefix(10) {
                    await log(L10n.tr(
                        "  曲数が合わないディスク: \(release.logLabel)",
                        "  Different track count: \(release.logLabel)"
                    ))
                }
            }
            var index = 0
            while index < targets.count {
                let target = targets[index]
                // 選ばれたときに取り直さなくて済むよう、詳細まで取っておく（何枚組もの盤は応答が大きすぎるので除く）
                let release = try await fetchRelease(
                    id: target.id,
                    includes: target.media.count <= Self.maxMediaForDetails ? Self.detailIncludes : Self.basicIncludes
                )
                found.append(release)
                lookupCount += 1
                index += 1
                if ReleaseMatcher.isSufficient(release, clue: clue) { return }
                if !isLastPage, index == targets.count, Self.isSatisfied(by: found, clue: clue) {
                    // 使える盤はあるので続きのページは読まず、このページの残りだけを調べて終える
                    isLastPage = true
                    let checked = Set(found.map(\.id))
                    targets += sorted.filter { !checked.contains($0.id) }.prefix(maxLookups - lookupCount)
                }
            }
            if isLastPage { return }
        }
    }
    
    /// 曲の長さの並びで探す（結果に長さも含まれる）
    private func searchByLengths(
        for clue: ReleaseClue,
        found: inout [ReleaseCandidate],
        log: @Sendable (_ message: String) async -> Void
    ) async throws {
        let tables = Self.tableOfContents(for: clue)
        if tables.isEmpty {
            await log(L10n.tr(
                "曲の長さの並びでの検索は省略（ディスクの分かれ方が不明で、CD 1 枚に収まらない長さのため）",
                "Skipped the search by track lengths (too long for one CD, and the disc split is unknown)"
            ))
        }
        for toc in tables {
            let matches = try await lookUp(toc: toc)
            let known = Set(found.map(\.id))
            found += matches.filter { !known.contains($0.id) }
            await log(L10n.tr(
                "曲の長さの並びで検索: \(matches.count) 件",
                "Search by track lengths: \(matches.count) release(s)"
            ))
            if !ReleaseMatcher.identify(found, clue: clue).isEmpty { return }
        }
    }
    
    /// 特定した盤の作曲家・演奏者・録音年まで含む詳細を取得する
    func fetchDetails(id: String) async throws -> ReleaseCandidate {
        try await fetchRelease(id: id, includes: Self.detailIncludes)
    }
    
    private static let basicIncludes = "recordings+artist-credits+labels"
    private static let detailIncludes = basicIncludes
        + "+recording-level-rels+work-level-rels+artist-rels+work-rels"
    
    private func lookUp(toc: String) async throws -> [ReleaseCandidate] {
        do {
            let data = try await get("discid/-", ["toc": toc, "cdstubs": "no", "media-format": "all", "inc": Self.basicIncludes])
            return try Self.decode(MBReleaseList.self, from: data).releases.map(\.candidate)
        } catch MusicBrainzError.badResponse(statusCode: 404) {
            return []
        }
    }
    
    private func fetchRelease(id: String, includes: String) async throws -> ReleaseCandidate {
        let data = try await get("release/\(id)", ["inc": includes])
        return try Self.decode(MBRelease.self, from: data).candidate
    }
    
    // MARK: - 検索条件
    
    /// 演奏者名は必須、アルバム名は単語のどれかが合えばよいとする検索式。演奏者名がなければ nil。
    /// 規格番号は、再発で変わった盤が見つからなくなるので使わない
    /// - Parameter usesLabel: レーベル名の単語のどれかも条件に加える（レーベルが空欄なら nil）
    static func searchQuery(for clue: ReleaseClue, usesLabel: Bool = false) -> String? {
        let artists = clue.artistNames
            .map(searchWords)
            .filter { !$0.isEmpty }
            .prefix(4)
            .map { "(" + $0.map { "\"\($0)\"" }.joined(separator: " AND ") + ")" }
        guard !artists.isEmpty else { return nil }
        var query = "artist:(\(artists.joined(separator: " OR ")))"
        
        // 1〜2 文字の語は、番号でなければ手がかりにならない
        let titleWords = searchWords(in: clue.albumTitle ?? "")
            .filter { $0.count > 2 || Int($0) != nil || !$0.allSatisfy(\.isASCII) }
        if titleWords.isEmpty {
            query += " AND (tracks:\(clue.durations.count) OR tracksmedium:\(clue.durations.count))"
        } else {
            query += " AND release:(" + titleWords.map { "\"\($0)\"" }.joined(separator: " OR ") + ")"
        }
        if usesLabel {
            let words = searchWords(in: clue.label ?? "")
            let distinctive = words.filter { !ReleaseMatcher.genericLabelWords.contains($0.lowercased()) }
            guard !words.isEmpty else { return nil }
            query += " AND label:(" + (distinctive.isEmpty ? words : distinctive).map { "\"\($0)\"" }.joined(separator: " OR ") + ")"
        }
        return query
    }
    
    /// 検索に使う単語へ分ける（表記の違いは MusicBrainz 側で吸収されるので、文字は変えない）
    private static func searchWords(in text: String) -> [String] {
        text.precomposedStringWithCanonicalMapping
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
    
    /// 曲の長さから組み立てた CD の目次。ディスク番号タグがあればディスクごとに作り、1 枚に収まらない長さなら作らない
    static func tableOfContents(for clue: ReleaseClue) -> [String] {
        var discs: [[TimeInterval]] = []
        if clue.discNumbers.allSatisfy({ $0 != nil }) {
            let groups = Dictionary(grouping: zip(clue.discNumbers, clue.durations), by: { $0.0 ?? 0 })
            discs = groups.keys.sorted().compactMap { groups[$0]?.map(\.1) }
        } else {
            discs = [clue.durations]
        }
        return discs.compactMap { durations in
            guard (1...99).contains(durations.count), durations.reduce(0, +) <= maxDiscDuration else { return nil }
            // 1 秒 = 75 セクタ、先頭の曲は 150 セクタから始まる
            var offset = 150.0
            var offsets: [Int] = []
            for duration in durations {
                offsets.append(Int(offset.rounded()))
                offset += duration * 75
            }
            return ([1, durations.count, Int(offset.rounded())] + offsets).map(String.init).joined(separator: " ")
        }
    }
    
    // MARK: - 通信
    
    private func get(_ path: String, _ parameters: [String: String]) async throws -> Data {
        var components = URLComponents(url: Self.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        // "+" は区切りとして読まれるように、空白へ直してから URL にする
        components.queryItems = (parameters.mapValues { $0.replacingOccurrences(of: "+", with: " ") }
            .merging(["fmt": "json"]) { $1 })
            .sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        let url = components.url!
        let oldest = ContinuousClock.now - Self.cacheLifetime
        cache = cache.filter { $0.value.time > oldest }
        if let cached = cache[url] { return cached.data }
        
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        
        for attempt in 0..<Self.maxAttempts {
            if let nextRequestTime, nextRequestTime - .now > Self.maxServerDelay {
                await failureLog(L10n.tr(
                    "MusicBrainz に指定された待ち時間が長いため、送信をやめました（あと \(Self.seconds(nextRequestTime - .now)) 秒）",
                    "Not sent: MusicBrainz asked for a long wait (\(Self.seconds(nextRequestTime - .now)) sec left)"
                ))
                throw MusicBrainzError.busy
            }
            try await waitForTurn()
            let data: Data
            let response: URLResponse
            requestCount.total += 1
            let start = ContinuousClock.now
            let interval = lastRequestTime.map { Self.seconds(start - $0) }
            lastRequestTime = start
            func logFailure(_ reason: String) async {
                let sent = Self.seconds(.now - start)
                await failureLog(L10n.tr(
                    "MusicBrainz から応答なし（\(path)・\(attempt + 1) 回目・前の送信から \(interval ?? "-") 秒・かかった時間 \(sent) 秒）: \(reason)",
                    "No response from MusicBrainz (\(path), attempt \(attempt + 1), \(interval ?? "-") sec after the previous request, took \(sent) sec): \(reason)"
                ))
            }
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                if error.code == .timedOut {
                    requestCount.failed += 1
                    postponeNextRequest(by: retryInterval)
                    await logFailure(L10n.tr("時間切れ", "Timed out"))
                    continue
                }
                throw MusicBrainzError.network(detail: error.localizedDescription)
            }
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch statusCode {
            case 200:
                cache[url] = (data, .now)
                return data
            case 429, 500...599:
                requestCount.failed += 1
                if let response = response as? HTTPURLResponse {
                    let serverDelay = Self.retryDelay(from: response.value(forHTTPHeaderField: "Retry-After"))
                    postponeNextRequest(by: max(retryInterval, serverDelay ?? .zero))
                    await logFailure(Self.failureReason(response, body: data))
                }
                continue
            default:
                throw MusicBrainzError.badResponse(statusCode: statusCode)
            }
        }
        throw MusicBrainzError.busy
    }
    
    /// Retry-After の値（秒数か日時）を待ち時間に直す。指定がないか、待つ必要がなければ nil
    static func retryDelay(from value: String?, now: Date = Date()) -> Duration? {
        guard let value = value?.trimmingCharacters(in: .whitespaces) else { return nil }
        let seconds: TimeInterval
        if let number = TimeInterval(value) {
            seconds = number
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            guard let date = formatter.date(from: value) else { return nil }
            seconds = date.timeIntervalSince(now)
        }
        guard seconds.isFinite, seconds > 0 else { return nil }
        return .seconds(min(seconds, 24 * 60 * 60))
    }
    
    /// 断られた理由の手がかり（番号、待ち時間と回数制限のヘッダー、本文の冒頭）を 1 行にする。IP アドレスは伏せる
    static func failureReason(_ response: HTTPURLResponse, body: Data) -> String {
        let headers = response.allHeaderFields
            .compactMap { key, value -> String? in
                guard let name = key as? String else { return nil }
                let lowercased = name.lowercased()
                guard lowercased == "retry-after" || lowercased.contains("ratelimit") else { return nil }
                return "\(name): \(value)"
            }
            .sorted()
        let text = String(decoding: body.prefix(2000), as: UTF8.self)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        var parts = ["HTTP \(response.statusCode)"]
        parts += headers.isEmpty ? [L10n.tr("待ち時間や回数制限のヘッダーなし", "no wait or rate-limit headers")] : headers
        if !text.isEmpty { parts.append(String(text.prefix(300))) }
        return parts.joined(separator: " / ")
            .replacingOccurrences(of: #"\b\d{1,3}(\.\d{1,3}){3}\b"#, with: "***", options: .regularExpression)
            .replacingOccurrences(of: #"\b[0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{0,4}){3,7}"#, with: "***", options: .regularExpression)
    }
    
    private static func seconds(_ duration: Duration) -> String {
        String(format: "%.1f", duration / .seconds(1))
    }
    
    /// 今から指定の時間が過ぎるまで、次の通信を送らないようにする
    private func postponeNextRequest(by delay: Duration) {
        nextRequestTime = max(nextRequestTime ?? .now, .now + delay)
    }
    
    /// 前の通信から決められた間隔が空くまで待つ
    private func waitForTurn() async throws {
        let now = ContinuousClock.now
        let start = max(nextRequestTime ?? now, now)
        nextRequestTime = start + requestInterval
        try await Task.sleep(until: start, clock: .continuous)
    }
    
    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MusicBrainzError.badResponse(statusCode: 200)
        }
    }
    
    /// 盤の詳細の応答を読み取る
    static func parseRelease(from data: Data) throws -> ReleaseCandidate {
        try decode(MBRelease.self, from: data).candidate
    }
}

// MARK: - 応答の形

private struct MBReleaseList: Decodable {
    /// 検索に合った総数（返ってきた件数より多いことがある）
    let count: Int?
    let releases: [MBRelease]
}

private struct MBArtist: Decodable {
    let id: String?
    let name: String
    let sortName: String?
    
    enum CodingKeys: String, CodingKey {
        case id, name
        case sortName = "sort-name"
    }
    
    /// 登録名がラテン文字でなければ、並べ替え用の名前（"姓, 名"）から読める表記を作る
    var latinName: String {
        guard !Self.isLatin(name), let sortName, Self.isLatin(sortName) else { return name }
        let parts = sortName.components(separatedBy: ", ")
        return parts.count == 2 ? "\(parts[1]) \(parts[0])" : sortName
    }
    
    private static func isLatin(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { !$0.properties.isAlphabetic || $0.value < 0x0250 || (0x1E00...0x1EFF).contains($0.value) }
    }
}

private struct MBArtistCredit: Decodable {
    let name: String
    let joinphrase: String?
    let artist: MBArtist?
}

private struct MBRelation: Decodable {
    struct Work: Decodable {
        let title: String?
        let relations: [MBRelation]?
    }
    let type: String
    let begin: String?
    let end: String?
    let attributes: [String]?
    let artist: MBArtist?
    let work: Work?
}

private struct MBRelease: Decodable {
    struct LabelInfo: Decodable {
        struct Label: Decodable {
            let name: String?
        }
        let catalogNumber: String?
        let label: Label?
        
        enum CodingKeys: String, CodingKey {
            case label
            case catalogNumber = "catalog-number"
        }
    }
    struct Medium: Decodable {
        struct Track: Decodable {
            struct Recording: Decodable {
                let length: Int?
                let relations: [MBRelation]?
            }
            let position: Int?
            let title: String?
            let length: Int?
            let artistCredit: [MBArtistCredit]?
            let recording: Recording?
            
            enum CodingKeys: String, CodingKey {
                case position, title, length, recording
                case artistCredit = "artist-credit"
            }
        }
        let position: Int?
        let trackCount: Int?
        let tracks: [Track]?
        
        enum CodingKeys: String, CodingKey {
            case position, tracks
            case trackCount = "track-count"
        }
    }
    
    let id: String
    let title: String
    let date: String?
    let artistCredit: [MBArtistCredit]?
    let labelInfo: [LabelInfo]?
    let media: [Medium]?
    
    enum CodingKeys: String, CodingKey {
        case id, title, date, media
        case artistCredit = "artist-credit"
        case labelInfo = "label-info"
    }
    
    var candidate: ReleaseCandidate {
        let credits = artistCredit ?? []
        // 盤に印刷された表記を、登録名より優先する（楽団名は改称後の名前で登録されていることがあるため）
        var creditedNames: [String: String] = [:]
        for credit in credits {
            if let id = credit.artist?.id { creditedNames[id] = credit.name }
        }
        return ReleaseCandidate(
            id: id,
            title: title,
            artistNames: credits.map(\.name),
            artistAliases: credits.flatMap { [$0.artist?.name, $0.artist?.sortName].compactMap { $0 } },
            releaseYear: Self.year(from: date),
            releaseDate: date,
            labels: (labelInfo ?? []).map { .init(name: $0.label?.name, catalogNumber: $0.catalogNumber) },
            media: (media ?? []).enumerated().map { index, medium in
                ReleaseCandidate.Medium(
                    position: medium.position ?? index + 1,
                    trackCount: medium.trackCount ?? medium.tracks?.count ?? 0,
                    tracks: (medium.tracks ?? []).enumerated().map { trackIndex, track in
                        Self.track(track, fallbackPosition: trackIndex + 1, creditedNames: creditedNames)
                    }
                )
            }
        )
    }
    
    private static func track(
        _ track: Medium.Track,
        fallbackPosition: Int,
        creditedNames: [String: String]
    ) -> ReleaseCandidate.Track {
        let relations = track.recording?.relations ?? []
        let composers = relations.compactMap(\.work)
            .flatMap { $0.relations ?? [] }
            .filter { $0.type == "composer" }
            .compactMap { $0.artist?.latinName }
        
        var performers: [ReleaseCandidate.Performer] = []
        var years: [Int] = []
        for relation in relations {
            let isPerformance: Bool
            if let artist = relation.artist, let role = performerRole(of: relation) {
                isPerformance = true
                let name = artist.id.flatMap { creditedNames[$0] } ?? artist.latinName
                performers.append(.init(role: role, name: name))
            } else {
                isPerformance = relation.work != nil && relation.type == "performance"
            }
            // 録音日は演奏に付いた日付だけを使う（編集や制作の日付は録音年ではない）
            if isPerformance {
                years += [year(from: relation.begin), year(from: relation.end)].compactMap { $0 }
            }
        }
        
        let credits = track.artistCredit ?? []
        let artist = credits.map { $0.name + ($0.joinphrase ?? "") }.joined()
        return ReleaseCandidate.Track(
            position: track.position ?? fallbackPosition,
            title: track.title ?? "",
            duration: (track.length ?? track.recording?.length).map { Double($0) / 1000 },
            artist: artist.isEmpty ? nil : artist,
            works: relations.filter { $0.type == "performance" }.compactMap { $0.work?.title },
            composers: composers.reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
            performers: performers,
            recordingYears: years.min().map { $0...(years.max() ?? $0) }
        )
    }
    
    /// 演奏に関わる関係だけを役割名にする（録音技師や制作者は nil）
    private static func performerRole(of relation: MBRelation) -> String? {
        switch relation.type {
        case "conductor":
            return "conductor"
        case "performing orchestra":
            return "orchestra"
        case "instrument", "vocal", "performer":
            let detail = (relation.attributes ?? []).joined(separator: ", ")
            return detail.isEmpty ? relation.type : detail
        case "chorus master", "concertmaster":
            return relation.type
        default:
            return nil
        }
    }
    
    private static func year(from date: String?) -> Int? {
        guard let prefix = date?.prefix(4), prefix.count == 4 else { return nil }
        return Int(prefix)
    }
}
