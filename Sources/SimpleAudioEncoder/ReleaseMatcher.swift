//
//  ReleaseMatcher.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

// MARK: - 段階の間で受け渡すデータ

/// 手元のファイルから分かる、盤を探すための手がかり
struct ReleaseClue: Equatable, Sendable {
    /// 演奏者名（重複なし。連名は 1 人ずつに分ける）
    let artistNames: [String]
    let albumTitle: String?
    let label: String?
    let catalogNumber: String?
    /// 各ファイルの長さ（秒・一覧の並び順）
    let durations: [TimeInterval]
    /// 各ファイルのディスク番号（一覧の並び順）
    let discNumbers: [Int?]
    
    init(
        artistNames: [String],
        albumTitle: String?,
        label: String? = nil,
        catalogNumber: String? = nil,
        durations: [TimeInterval],
        discNumbers: [Int?]
    ) {
        var seen = Set<String>()
        self.artistNames = artistNames.flatMap(Self.splitNames).filter { seen.insert($0).inserted }
        self.albumTitle = albumTitle
        self.label = label
        self.catalogNumber = catalogNumber
        self.durations = durations
        self.discNumbers = discNumbers
    }
    
    /// "A; B"・"A & B" のような連名を分け、"(piano)" のような補足を除く
    private static func splitNames(_ text: String) -> [String] {
        let plain = text.replacingOccurrences(of: #"[(（\[][^)）\]]*[)）\]]"#, with: " ", options: .regularExpression)
        return plain
            .replacingOccurrences(of: " & ", with: ";")
            .components(separatedBy: CharacterSet(charactersIn: ";/、；／"))
            .flatMap { part -> [String] in
                // "Kocsis, Zoltán"（姓, 名）を分けないよう、どちら側も 2 語以上あるときだけカンマで分ける
                let pieces = part.components(separatedBy: ",")
                let isList = pieces.allSatisfy { ReleaseMatcher.words(in: $0).count >= 2 }
                return isList ? pieces : [part]
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// データベースで見つかった盤
struct ReleaseCandidate: Equatable, Sendable, Identifiable {
    struct Label: Equatable, Sendable {
        var name: String?
        var catalogNumber: String?
    }
    
    struct Performer: Equatable, Sendable {
        /// 役割（conductor / orchestra / 楽器名など）
        var role: String
        var name: String
    }
    
    struct Track: Equatable, Sendable {
        var position: Int
        var title: String
        /// 長さ（秒）。未登録なら nil
        var duration: TimeInterval?
        var artist: String? = nil
        /// データベースにある作品の題名（原語の題名や、曲名にない作品番号を含むことがある）
        var works: [String] = []
        var composers: [String] = []
        var performers: [Performer] = []
        /// 録音の開始年と終了年（分からなければ nil）
        var recordingYears: ClosedRange<Int>? = nil
    }
    
    struct Medium: Equatable, Sendable {
        var position: Int
        var trackCount: Int
        /// 詳細を取得するまでは空
        var tracks: [Track] = []
    }
    
    var id: String
    var title: String
    var artistNames: [String]
    /// 照合用の別表記（登録名・並べ替え用の名前）
    var artistAliases: [String] = []
    var releaseYear: Int?
    /// 登録されている発売日（「1993」「1993-05」「1993-05-10」のどれか）
    var releaseDate: String? = nil
    var labels: [Label] = []
    var media: [Medium]
    
    /// ログに出す 1 行の説明（題名・発売年・ディスクごとの曲数・品番）
    var logLabel: String {
        var parts = [title]
        if let releaseYear { parts.append(String(releaseYear)) }
        parts.append(L10n.tr("曲数 ", "tracks ") + media.map { String($0.trackCount) }.joined(separator: "+"))
        parts += labels.compactMap(\.catalogNumber).prefix(1)
        return parts.joined(separator: " / ") + " [\(id)]"
    }
}

extension ReleaseCandidate {
    /// 同じ内容の盤を見分けるための、ログ用の説明（レーベル・発売日・ID）
    var choiceLabel: String {
        let name = labels.compactMap(\.name).first ?? L10n.tr("レーベル不明", "Unknown label")
        return "\(name) / \(releaseDate ?? L10n.tr("発売日不明", "Unknown date")) [\(id)]"
    }
}

/// 長さの照合を通った盤と、ファイルとの対応
struct IdentifiedRelease: Equatable, Sendable, Identifiable {
    /// 1 ファイルに当てる曲（一覧の並び順）
    struct Assignment: Equatable, Sendable {
        /// 複数ディスクにまたがるときだけ入れる（またがらないときは手元のディスク番号を変えない）
        var discNumber: Int?
        var trackNumber: Int
        var mediumIndex: Int
        var trackIndex: Int
    }
    
    var release: ReleaseCandidate
    var assignments: [Assignment]
    /// 全曲のうち最も大きい長さの差（秒）。長さが登録されていない曲があり、確かめられなければ nil
    var maxDurationDifference: Double?
    /// 手元の演奏者名が盤の演奏者名と合ったか
    var isArtistMatched: Bool
    /// 手元の品番が盤の品番と合ったか
    var isCatalogNumberMatched: Bool
    
    var id: String { release.id }
    
    /// 長さの差の説明
    var durationText: String {
        guard let maxDurationDifference else {
            return L10n.tr("長さは未確認", "Lengths not confirmed")
        }
        let seconds = String(format: "%.1f", maxDurationDifference)
        return L10n.tr("長さの差 最大 \(seconds) 秒", "Length difference up to \(seconds) sec")
    }
    
    func track(for assignment: Assignment) -> ReleaseCandidate.Track {
        release.media[assignment.mediumIndex].tracks[assignment.trackIndex]
    }
}

enum ReleaseIdentificationError: LocalizedError {
    case notFound
    
    var errorDescription: String? {
        L10n.tr(
            "曲の長さが合うディスクが MusicBrainz に見つかりませんでした。「AI依頼用JSONをコピー」で JSON をコピーし、検索のできる AI に依頼する方法も使えます。",
            "No release with matching track lengths was found in MusicBrainz. You can also use \"Copy AI Request JSON\" and ask an AI that can search the web."
        )
    }
}

// MARK: - 同定

/// 集めた候補から、手元のファイルと同じ録音の盤を選び出す（通信しない計算だけを行う）
enum ReleaseMatcher {
    /// 同じ録音とみなす長さの差の上限（秒）。曲間の無音の違いなどを見込む
    static let durationTolerance: TimeInterval = 12
    /// 全曲の差がこの秒数以内の盤があれば、それより差の大きい盤は候補にしない
    static let preferredDurationTolerance: TimeInterval = 8
    
    /// 曲数だけを見て、対応するディスクがありうるか
    static func canMatchTrackCount(_ release: ReleaseCandidate, trackCount: Int) -> Bool {
        !mediumRuns(in: release, trackCount: trackCount).isEmpty
    }
    
    /// 候補のうち照合を通った盤を、使われやすい順に返す。
    /// 長さを確かめられた盤があるときは、長さが未確認の盤は品番が一致するものだけを残す。
    /// 差が 8 秒以内の盤があれば、それより差の大きい盤は外す。
    /// ただし、8 秒以内なのが全集の中の 1 枚だけなら、12 秒以内の元の盤（すべてのディスクが手元のファイルに対応する盤）を優先する。
    /// 全体の曲数が手元と同じ盤と違う盤（全集など）は、混ぜて返さない
    static func identify(_ candidates: [ReleaseCandidate], clue: ReleaseClue) -> [IdentifiedRelease] {
        let matches = preferringNumberedBoxSets(candidates.compactMap { identify($0, clue: clue) }, clue: clue)
        let hasConfirmed = matches.contains { $0.maxDurationDifference != nil }
        func isClose(_ match: IdentifiedRelease) -> Bool {
            match.maxDurationDifference.map { $0 <= preferredDurationTolerance } ?? false
        }
        let hasClose = matches.contains(where: isClose)
        let hasWhole = matches.contains(where: isWholeReleaseMatched)
        let hasCloseWhole = matches.contains { isClose($0) && isWholeReleaseMatched($0) }
        let kept = matches
            .filter { match in
                guard hasClose, match.maxDurationDifference != nil else { return true }
                if hasWhole, !isWholeReleaseMatched(match) { return false }
                return isClose(match) || !hasCloseWhole
            }
            .filter { !hasConfirmed || $0.maxDurationDifference != nil || $0.isCatalogNumberMatched }
        return separatingTrackCounts(kept, clue: clue)
            .enumerated()
            .sorted { lhs, rhs in
                let l = lhs.element, r = rhs.element
                if l.isCatalogNumberMatched != r.isCatalogNumberMatched { return l.isCatalogNumberMatched }
                if (l.maxDurationDifference != nil) != (r.maxDurationDifference != nil) { return l.maxDurationDifference != nil }
                if l.isArtistMatched != r.isArtistMatched { return l.isArtistMatched }
                guard let lError = l.maxDurationDifference, let rError = r.maxDurationDifference else {
                    let lScore = titleSimilarity(l.release, clue: clue)
                    let rScore = titleSimilarity(r.release, clue: clue)
                    return lScore != rScore ? lScore > rScore : lhs.offset < rhs.offset
                }
                if l.release.media.count != r.release.media.count {
                    return l.release.media.count < r.release.media.count
                }
                if lError != rError { return lError < rError }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
    
    /// 盤全体の曲数が手元のファイルの数と同じか（全集の中の 1 枚なら false）
    private static func hasSameTrackCount(_ match: IdentifiedRelease, clue: ReleaseClue) -> Bool {
        match.release.media.reduce(0) { $0 + $1.trackCount } == clue.durations.count
    }
    
    /// 手元の品番が全集のものだけと一致するなら、その全集だけにする
    private static func preferringNumberedBoxSets(_ matches: [IdentifiedRelease], clue: ReleaseClue) -> [IdentifiedRelease] {
        let numbered = matches.filter(\.isCatalogNumberMatched)
        return numbered.isEmpty || numbered.contains { hasSameTrackCount($0, clue: clue) } ? matches : numbered
    }
    
    /// 全体の曲数が手元と同じ盤があれば、それだけにする。
    /// ただし、名前か品番が合うのが曲数の違う盤だけなら、そちらだけにする（長さが偶然合った別の演奏者の盤を優先しない）
    private static func separatingTrackCounts(_ matches: [IdentifiedRelease], clue: ReleaseClue) -> [IdentifiedRelease] {
        let same = matches.filter { hasSameTrackCount($0, clue: clue) }
        let different = matches.filter { !hasSameTrackCount($0, clue: clue) }
        guard !same.isEmpty, !different.isEmpty else { return matches }
        func isSupported(_ match: IdentifiedRelease) -> Bool { match.isArtistMatched || match.isCatalogNumberMatched }
        return !same.contains(where: isSupported) && different.contains(where: isSupported) ? different : same
    }
    
    /// 名前と長さが合い、盤のすべてのディスクが手元のファイルに対応するか（全集の中の 1 枚なら false）
    private static func isWholeReleaseMatched(_ match: IdentifiedRelease) -> Bool {
        match.isArtistMatched
            && match.maxDurationDifference != nil
            && Set(match.assignments.map(\.mediumIndex)).count == match.release.media.count
    }
    
    /// 見つかったら、ほかの盤を探すのをやめてよいか。
    /// 名前が合い、全曲の差が 8 秒以内の盤（全集の中の 1 枚でもよい）か、品番の一致する盤（差が 8 秒を超えるものは除く）
    static func isSufficient(_ release: ReleaseCandidate, clue: ReleaseClue) -> Bool {
        guard let match = identify(release, clue: clue),
              (match.maxDurationDifference ?? 0) <= preferredDurationTolerance else { return false }
        return match.isCatalogNumberMatched || (match.isArtistMatched && match.maxDurationDifference != nil)
    }
    
    /// 差が 8 秒を超えていても使える盤か。見つかったら、同じ検索の残りの候補までは調べ、次の検索には進まない
    static func isAcceptable(_ release: ReleaseCandidate, clue: ReleaseClue) -> Bool {
        guard let match = identify(release, clue: clue) else { return false }
        return match.isArtistMatched && match.maxDurationDifference != nil
    }
    
    /// 利用者に確かめず、そのまま使える盤。長さも名前も確かめられた盤が 1 つだけか、
    /// 残った盤がどれも同じ内容（題名・品番・全曲の長さが同じで、発売国やレーベル名だけが違う）のとき
    static func automaticChoice(from matches: [IdentifiedRelease], clue: ReleaseClue) -> AutomaticChoice? {
        guard let first = matches.first,
              matches.allSatisfy({ $0.isArtistMatched && $0.maxDurationDifference != nil && hasSameContent($0, first) })
        else { return nil }
        let sorted = matches.sorted { preference(of: $0.release, clue: clue) < preference(of: $1.release, clue: clue) }
        guard sorted.count > 1 else { return AutomaticChoice(match: first) }
        let best = preference(of: sorted[0].release, clue: clue)
        let next = preference(of: sorted[1].release, clue: clue)
        return AutomaticChoice(
            match: sorted[0],
            others: Array(sorted.dropFirst()),
            reason: best.label != next.label ? .label : best.date != next.date ? .date : .id
        )
    }
    
    struct AutomaticChoice {
        enum Reason {
            case label, date, id
            
            var text: String {
                switch self {
                case .label: L10n.tr("入力済みのレーベルに合う", "it matches the label you entered")
                case .date: L10n.tr("発売日が早い", "it has the earliest release date")
                case .id: L10n.tr("ほかに違いがないため、ID の順", "there is no other difference, so by ID order")
                }
            }
        }
        var match: IdentifiedRelease
        /// 選ばなかった、同じ内容の盤
        var others: [IdentifiedRelease] = []
        var reason: Reason?
    }
    
    /// 同じ内容の盤どうしで選ぶ順（小さい方が先）: 入力済みのレーベルに合う、発売日が早い、ID の順。
    /// 検索結果の並びは、こうした盤の間では意味がなく変わりうるので使わない
    private static func preference(
        of release: ReleaseCandidate, clue: ReleaseClue
    ) -> (label: Int, date: Int, id: String) {
        (isLabelMatched(clue: clue, release: release) ? 0 : 1, dateOrder(release.releaseDate), release.id)
    }
    
    /// 発売日を比べるための数。同じ年なら月日まで分かる盤を先にし、日付のない盤は最後にする
    static func dateOrder(_ date: String?) -> Int {
        let parts = (date ?? "").split(separator: "-", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        func part(_ index: Int, unknown: Int) -> Int {
            parts.indices.contains(index) && parts[index] > 0 ? parts[index] : unknown
        }
        return part(0, unknown: 9999) * 10000 + part(1, unknown: 99) * 100 + part(2, unknown: 99)
    }
    
    /// 題名・品番・ディスクごとの曲数が同じか（品番のない盤は、同じとはみなさない）
    private static func hasSameListing(_ lhs: ReleaseCandidate, _ rhs: ReleaseCandidate) -> Bool {
        func numbers(_ release: ReleaseCandidate) -> Set<String> {
            Set(release.labels.map { normalizedCatalogNumber($0.catalogNumber) }.filter { !$0.isEmpty })
        }
        return lhs.id == rhs.id
            || words(in: lhs.title) == words(in: rhs.title)
            && !numbers(lhs).isEmpty && numbers(lhs) == numbers(rhs)
            && lhs.media.map(\.trackCount) == rhs.media.map(\.trackCount)
    }
    
    /// 題名・品番・曲数が同じで、対応する全曲の長さの違いが 1 秒未満か
    private static func hasSameContent(_ lhs: IdentifiedRelease, _ rhs: IdentifiedRelease) -> Bool {
        func durations(_ match: IdentifiedRelease) -> [TimeInterval] {
            match.assignments.map { match.track(for: $0).duration ?? 0 }
        }
        return hasSameListing(lhs.release, rhs.release)
            && zip(durations(lhs), durations(rhs)).allSatisfy { abs($0 - $1) < 1 }
    }
    
    /// レーベル名の中で、どの会社かの手がかりにならない語
    static let genericLabelWords: Set<String> = [
        "classics", "classical", "digital", "music", "record", "records", "recordings", "label", "the"
    ]
    
    /// 手元のレーベル名の単語が、盤のいずれかのレーベル名にすべて含まれるか（「London」は「London Classics」に合う）
    static func isLabelMatched(clue: ReleaseClue, release: ReleaseCandidate) -> Bool {
        let all = Set(words(in: clue.label ?? ""))
        let distinctive = all.subtracting(genericLabelWords)
        let own = distinctive.isEmpty ? all : distinctive
        return !own.isEmpty && release.labels.contains { own.isSubset(of: words(in: $0.name ?? "")) }
    }
    
    /// 長さを調べる順に並べる（品番の一致、アルバム名の近さ、検索結果の順）。
    /// 題名・品番・曲数が同じ盤どうしは、検索結果の並びによらず、自動で選ぶときと同じ順にする。
    /// 合う盤が見つかると残りは調べないので、並びが変わっても同じ盤に決まるようにするため
    static func sortedForLookup(_ releases: [ReleaseCandidate], clue: ReleaseClue) -> [ReleaseCandidate] {
        releases.enumerated()
            .map { (offset: releases.firstIndex(where: { [release = $0.element] in hasSameListing($0, release) }) ?? $0.offset,
                    release: $0.element,
                    catalog: isCatalogNumberMatched(clue: clue, release: $0.element),
                    title: titleSimilarity($0.element, clue: clue),
                    preference: preference(of: $0.element, clue: clue)) }
            .sorted { l, r in
                if l.catalog != r.catalog { return l.catalog }
                if l.title != r.title { return l.title > r.title }
                return l.offset != r.offset ? l.offset < r.offset : l.preference < r.preference
            }
            .map(\.release)
    }
    
    /// ファイルとの対応を返す。長さが 12 秒を超えて違う曲が 1 つでもあれば nil。
    /// 長さが登録されていない曲があるときは、演奏者名が合い、対応するディスクが 1 通りに決まる場合だけ「長さは未確認」として返す
    static func identify(_ release: ReleaseCandidate, clue: ReleaseClue) -> IdentifiedRelease? {
        guard !clue.durations.isEmpty else { return nil }
        var confirmed: (run: Range<Int>, error: Double)?
        var unconfirmed: [Range<Int>] = []
        for run in mediumRuns(in: release, trackCount: clue.durations.count) {
            switch compareDurations(files: clue.durations, tracks: release.media[run].flatMap(\.tracks)) {
            case .matched(let error) where error < (confirmed?.error ?? .infinity):
                confirmed = (run, error)
            case .unconfirmed:
                unconfirmed.append(run)
            case .matched, .mismatched:
                break
            }
        }
        let isArtistMatched = isArtistMatched(clue: clue, release: release)
        let best: (run: Range<Int>, error: Double?)
        if let confirmed {
            best = (confirmed.run, confirmed.error)
        } else if isArtistMatched, unconfirmed.count == 1 {
            best = (unconfirmed[0], nil)
        } else {
            return nil
        }
        
        let discNumbers = discNumbers(for: best.run, in: release, clue: clue)
        var assignments: [IdentifiedRelease.Assignment] = []
        for (offset, mediumIndex) in best.run.enumerated() {
            for (trackIndex, track) in release.media[mediumIndex].tracks.enumerated() {
                assignments.append(.init(
                    discNumber: discNumbers?[offset],
                    trackNumber: track.position,
                    mediumIndex: mediumIndex,
                    trackIndex: trackIndex
                ))
            }
        }
        return IdentifiedRelease(
            release: release,
            assignments: assignments,
            maxDurationDifference: best.error,
            isArtistMatched: isArtistMatched,
            isCatalogNumberMatched: isCatalogNumberMatched(clue: clue, release: release)
        )
    }
    
    /// 照合の結果と、外れた理由をログ用の文にする
    static func matchReport(_ release: ReleaseCandidate, clue: ReleaseClue) -> String {
        if let match = identify(release, clue: clue) {
            var parts = [L10n.tr("候補", "Candidate"), match.durationText]
            if match.isCatalogNumberMatched { parts.append(L10n.tr("品番が一致", "Catalog number matches")) }
            if !match.isArtistMatched { parts.append(L10n.tr("名前は未確認", "Name not confirmed")) }
            return parts.joined(separator: L10n.tr("・", ", "))
        }
        let runs = mediumRuns(in: release, trackCount: clue.durations.count)
            .map { release.media[$0].flatMap(\.tracks) }
            .filter { $0.count == clue.durations.count }
        guard !runs.isEmpty else {
            return L10n.tr("除外: 曲数が合わない", "Excluded: different track count")
        }
        // 最も近い並びについて、どの曲がどれだけ違ったかを示す
        let worst = runs.compactMap { tracks -> (row: Int, file: TimeInterval, track: TimeInterval, error: Double)? in
            var result: (row: Int, file: TimeInterval, track: TimeInterval, error: Double)?
            for (index, (file, track)) in zip(clue.durations, tracks).enumerated() {
                guard let duration = track.duration, duration > 0 else { continue }
                let error = abs(file - duration)
                if error > (result?.error ?? -1) { result = (index + 1, file, duration, error) }
            }
            return result
        }.min { $0.error < $1.error }
        guard let worst, worst.error > durationTolerance else {
            return L10n.tr(
                "除外: 長さが登録されておらず、名前かディスクの対応も確かめられない",
                "Excluded: lengths are not registered, and the name or the disc could not be confirmed"
            )
        }
        let difference = String(format: "%.1f", worst.error)
        let lengths = String(format: "%.0f / %.0f", worst.file, worst.track)
        return L10n.tr(
            "除外: 長さの差が最大 \(difference) 秒（\(worst.row) 曲目、手元 / 登録 = \(lengths) 秒）",
            "Excluded: length differs by up to \(difference) sec (track \(worst.row), yours / registered = \(lengths) sec)"
        )
    }
    
    /// 複数ディスクにまたがるときの番号。手元の番号が盤の分かれ方と合っていればそれを使い、なければ 1 から付ける
    private static func discNumbers(for run: Range<Int>, in release: ReleaseCandidate, clue: ReleaseClue) -> [Int]? {
        guard run.count > 1 else { return nil }
        var numbers: [Int] = []
        var rest = clue.discNumbers[...]
        for medium in release.media[run] {
            let own = Set(rest.prefix(medium.trackCount))
            rest = rest.dropFirst(medium.trackCount)
            if own.count == 1, let number = own.first ?? nil { numbers.append(number) }
        }
        return Set(numbers).count == run.count ? numbers : Array(1...run.count)
    }
    
    /// 合計がファイル数と等しくなる、連続したディスクの範囲
    private static func mediumRuns(in release: ReleaseCandidate, trackCount: Int) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        for start in release.media.indices {
            var total = 0
            for end in start..<release.media.count {
                total += release.media[end].trackCount
                if total == trackCount { runs.append(start..<(end + 1)) }
                if total >= trackCount { break }
            }
        }
        return runs
    }
    
    private enum DurationComparison {
        /// 全曲が許容範囲（値は最も大きい誤差）
        case matched(Double)
        /// 違う曲はないが、長さが登録されていない曲がある
        case unconfirmed
        case mismatched
    }
    
    private static func compareDurations(files: [TimeInterval], tracks: [ReleaseCandidate.Track]) -> DurationComparison {
        guard files.count == tracks.count else { return .mismatched }
        var maxError = 0.0
        var hasUnknown = false
        for (file, track) in zip(files, tracks) {
            guard let duration = track.duration, duration > 0 else {
                hasUnknown = true
                continue
            }
            let error = abs(file - duration)
            guard error <= durationTolerance else { return .mismatched }
            maxError = max(maxError, error)
        }
        return hasUnknown ? .unconfirmed : .matched(maxError)
    }
    
    // MARK: - 品番・アルバム名
    
    /// 品番が一致するか（空白やハイフンの違いは問わない）
    static func isCatalogNumberMatched(clue: ReleaseClue, release: ReleaseCandidate) -> Bool {
        let own = normalizedCatalogNumber(clue.catalogNumber)
        return !own.isEmpty && release.labels.contains { normalizedCatalogNumber($0.catalogNumber) == own }
    }
    
    static func normalizedCatalogNumber(_ text: String?) -> String {
        words(in: text ?? "").joined()
    }
    
    /// 手元のアルバム名の単語が、盤の題名と演奏者・作曲家名にどれだけ含まれるか（同じなら題名に余分な語の少ない方が高い）
    static func titleSimilarity(_ release: ReleaseCandidate, clue: ReleaseClue) -> Double {
        // 番号でない 1〜2 文字の語（No など）は比べず、symphony と symphonies のような語尾の違いは先頭だけで比べる
        func stems(_ text: String) -> Set<String> {
            Set(words(in: text).filter { $0.count > 2 || Int($0) != nil || !$0.allSatisfy(\.isASCII) }
                .map { String($0.prefix(6)) })
        }
        let own = stems(clue.albumTitle ?? "")
        guard !own.isEmpty else { return 0 }
        let title = stems(release.title)
        let names = stems((release.artistNames + release.artistAliases).joined(separator: " "))
        let found = own.intersection(title.union(names)).count
        return Double(found) / Double(own.count) - 0.001 * Double(title.subtracting(own).count)
    }
    
    // MARK: - 演奏者名
    
    /// 手元のいずれかの名前の単語が、盤のいずれかの名前にすべて含まれていれば一致とみなす（語順・大文字小文字・アクセント記号は問わない）
    static func isArtistMatched(clue: ReleaseClue, release: ReleaseCandidate) -> Bool {
        let releaseNames = (release.artistNames + release.artistAliases).map { Set(words(in: $0)) }
        return clue.artistNames.contains { name in
            let own = Set(words(in: name))
            return !own.isEmpty && releaseNames.contains { own.isSubset(of: $0) }
        }
    }
    
    /// 照合に使う単語へ分ける
    static func words(in text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
