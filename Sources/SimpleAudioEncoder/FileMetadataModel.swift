//
//  FileMetadataModel.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// ファイルに記録されているメタデータの比較用スナップショット
struct TrackMetadataSnapshot: Equatable, Sendable {
    let trackNumber: Int?
    let trackTotal: Int?
    let title: String
    let artist: String?
    let album: String?
    let albumArtist: String?
    let composer: String?
    let conductor: String?
    let orchestra: String?
    let genre: String?
    let year: String?
    let comment: String?
    let discNumber: Int?
    let discTotal: Int?
    /// レーベル（FLAC / ALAC / WavPack のみ）
    let label: String?
    /// 規格番号（FLAC / ALAC / WavPack のみ）
    let catalogNumber: String?
    
    static let empty = TrackMetadataSnapshot(
        trackNumber: nil,
        trackTotal: nil,
        title: "",
        artist: nil,
        album: nil,
        albumArtist: nil,
        composer: nil,
        conductor: nil,
        orchestra: nil,
        genre: nil,
        year: nil,
        comment: nil,
        discNumber: nil,
        discTotal: nil
    )
    
    init(
        trackNumber: Int?,
        trackTotal: Int?,
        title: String,
        artist: String?,
        album: String?,
        albumArtist: String?,
        composer: String?,
        conductor: String? = nil,
        orchestra: String? = nil,
        genre: String?,
        year: String?,
        comment: String?,
        discNumber: Int?,
        discTotal: Int?,
        label: String? = nil,
        catalogNumber: String? = nil
    ) {
        self.trackNumber = trackNumber
        self.trackTotal = trackTotal
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.artist = Self.norm(artist)
        self.album = Self.norm(album)
        self.albumArtist = Self.norm(albumArtist)
        self.composer = Self.norm(composer)
        self.conductor = Self.norm(conductor)
        self.orchestra = Self.norm(orchestra)
        self.genre = Self.norm(genre)
        self.year = Self.norm(year)
        self.comment = Self.norm(comment)
        self.discNumber = discNumber
        self.discTotal = discTotal
        self.label = Self.norm(label)
        self.catalogNumber = Self.norm(catalogNumber)
    }
    
    init(extracted: ExtractedTrackMetadata?) {
        self.init(
            trackNumber: extracted?.trackNumber,
            trackTotal: extracted?.trackTotal,
            title: extracted?.title ?? "",
            artist: extracted?.artist,
            album: extracted?.album,
            albumArtist: extracted?.albumArtist,
            composer: extracted?.composer,
            conductor: extracted?.conductor,
            orchestra: extracted?.orchestra,
            genre: extracted?.genre,
            year: extracted?.year,
            comment: extracted?.comment,
            discNumber: extracted?.discNumber,
            discTotal: extracted?.discTotal,
            label: extracted?.label,
            catalogNumber: extracted?.catalogNumber
        )
    }
    
    init(resolved: ResolvedTrackMetadata?) {
        self.init(
            trackNumber: resolved?.trackNumber,
            trackTotal: resolved?.trackTotal,
            title: resolved?.title ?? "",
            artist: resolved?.artist,
            album: resolved?.album,
            albumArtist: resolved?.albumArtist,
            composer: resolved?.composer,
            conductor: resolved?.conductor,
            orchestra: resolved?.orchestra,
            genre: resolved?.genre,
            year: resolved?.year,
            comment: resolved?.comment,
            discNumber: resolved?.discNumber,
            discTotal: resolved?.discTotal,
            label: resolved?.label,
            catalogNumber: resolved?.catalogNumber
        )
    }
    
    /// 元ファイルから差分のある項目名一覧を返す（バッジのツールチップ表示用）
    func changedFields(comparedTo baseline: TrackMetadataSnapshot) -> [String] {
        var diffs: [String] = []
        if title != baseline.title { diffs.append(L10n.fieldTitle) }
        if trackNumber != baseline.trackNumber { diffs.append(L10n.fieldTrackNumber) }
        if trackTotal != baseline.trackTotal { diffs.append(L10n.fieldTrackTotal) }
        if artist != baseline.artist { diffs.append(L10n.fieldArtist) }
        if album != baseline.album { diffs.append(L10n.fieldAlbum) }
        if albumArtist != baseline.albumArtist { diffs.append(L10n.fieldAlbumArtist) }
        if composer != baseline.composer { diffs.append(L10n.fieldComposer) }
        if conductor != baseline.conductor { diffs.append(L10n.fieldConductor) }
        if orchestra != baseline.orchestra { diffs.append(L10n.fieldOrchestra) }
        if genre != baseline.genre { diffs.append(L10n.fieldGenre) }
        if year != baseline.year { diffs.append(L10n.fieldYear) }
        if comment != baseline.comment { diffs.append(L10n.fieldComment) }
        if discNumber != baseline.discNumber || discTotal != baseline.discTotal { diffs.append(L10n.fieldDiscNumber) }
        if label != baseline.label { diffs.append(L10n.fieldLabel) }
        if catalogNumber != baseline.catalogNumber { diffs.append(L10n.fieldCatalogNumber) }
        return diffs
    }
    
    private static func norm(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// 読み込み済み FLAC / ALAC / WavPack ファイルに記録されているタグ値（レーベル・規格番号）の集約結果
enum FileTagAggregate: Equatable {
    /// どの FLAC / ALAC / WavPack トラックにも値がない（FLAC / ALAC / WavPack がない場合も含む）
    case none
    /// 空でない値が 1 種類だけ（空のトラックは無視する）
    case single(String)
    /// 空でない値が 2 種類以上ある
    case mixed
}

/// トラックのメタデータ適用状態（一番右の列に表示）
enum TrackMetadataApplyStatus: Equatable {
    /// 元ファイルから変更なし（または適用対象外）
    case unchanged
    /// 編集済み・ファイル再構成なしで適用可能
    case pendingInPlace
    /// 編集済み・適用時にファイル再構成が必要
    case requiresRebuild
}

/// メタデータ一覧表示用のトラック行モデル
struct AudioTrackItem: Identifiable, Equatable {
    var id: Int { rowIndex }
    let rowIndex: Int
    let sourceURL: URL?
    let format: AudioSourceFormat?
    let duration: TimeInterval?
    let sampleRate: Double?
    let bitDepth: Int?
    let isFloatPCM: Bool
    let isLoadingMetadata: Bool
    let originalMetadataSnapshot: TrackMetadataSnapshot?
    let inPlaceInfo: MetadataInPlaceInfo?
    /// FLAC for Audio で出力された FLAC と判別できたか
    let isFLACForAudio: Bool
    
    init(
        rowIndex: Int,
        sourceURL: URL? = nil,
        format: AudioSourceFormat? = nil,
        duration: TimeInterval? = nil,
        sampleRate: Double? = nil,
        bitDepth: Int? = nil,
        isFloatPCM: Bool = false,
        isLoadingMetadata: Bool = false,
        originalMetadataSnapshot: TrackMetadataSnapshot? = nil,
        inPlaceInfo: MetadataInPlaceInfo? = nil,
        isFLACForAudio: Bool = false
    ) {
        self.rowIndex = rowIndex
        self.sourceURL = sourceURL
        self.format = format
        self.duration = duration
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.isFloatPCM = isFloatPCM
        self.isLoadingMetadata = isLoadingMetadata
        self.originalMetadataSnapshot = originalMetadataSnapshot
        self.inPlaceInfo = inPlaceInfo
        self.isFLACForAudio = isFLACForAudio
    }
    
    var fileName: String? { sourceURL?.lastPathComponent }
    var isWAV: Bool { format == .wav }
    /// エンコード可能な WAV かどうか（float 形式の WAV は対象外）
    var isEncodableWAV: Bool { format == .wav && !isFloatPCM }
    /// 読み込まれた DSF ファイルかどうか（WavPack 出力時のエンコード対象）
    var isDSF: Bool { format == .dsf && sourceURL != nil }
    
    /// 再生時間の表示文字列（0:00 形式）
    var formattedDuration: String? {
        guard let duration, duration.isFinite, duration >= 0 else { return nil }
        let totalSeconds = Int(duration.rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
    
    /// サンプルレート / ビット深度の表示文字列（例: "44.1 kHz/16 bit", "96 kHz/24 bit", "2.8 MHz/1 bit"）
    var formattedAudioSpec: String? {
        var parts: [String] = []
        if let sampleRate, sampleRate.isFinite, sampleRate > 0 {
            let hz = Int(sampleRate.rounded())
            if hz >= 1_000_000 {
                switch hz {
                case 2_822_400: parts.append("2.8 MHz")
                case 5_644_800: parts.append("5.6 MHz")
                case 11_289_600: parts.append("11.2 MHz")
                case 22_579_200: parts.append("22.5 MHz")
                case 45_158_400: parts.append("45.1 MHz")
                default:
                    parts.append(String(format: "%.1f MHz", Double(hz) / 1_000_000.0))
                }
            } else if hz < 1000 {
                parts.append("\(hz) Hz")
            } else if hz % 1000 == 0 {
                parts.append("\(hz / 1000) kHz")
            } else if hz % 100 == 0 {
                parts.append(String(format: "%.1f kHz", Double(hz) / 1000.0))
            } else if hz % 10 == 0 {
                parts.append(String(format: "%.2f kHz", Double(hz) / 1000.0))
            } else {
                parts.append(String(format: "%.3f kHz", Double(hz) / 1000.0))
            }
        }
        if let bitDepth, bitDepth > 0 {
            parts.append(isFloatPCM ? "\(bitDepth) bit float" : "\(bitDepth) bit")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }
}

/// 読み込み済み全トラックのヘッダー項目（アルバム名・アルバム・アーティスト）の集約結果
enum AlbumHeaderAggregate: Equatable {
    /// どのトラックにも値がない
    case none
    /// 全トラックが同じ非空の値を持っている
    case uniform(String)
    /// トラックによって値が異なる（一部空欄を含む）
    case mixed
}

enum TrackMetadataField {
    case trackNumber
    case title
    case artist
    case composer
    case conductor
    case orchestra
    case genre
    case year
    case comment
    
    var displayName: String {
        switch self {
        case .trackNumber: return L10n.fieldTrackNumber
        case .title: return L10n.fieldTitle
        case .artist: return L10n.fieldArtist
        case .composer: return L10n.fieldComposer
        case .conductor: return L10n.fieldConductor
        case .orchestra: return L10n.fieldOrchestra
        case .genre: return L10n.fieldGenre
        case .year: return L10n.fieldYear
        case .comment: return L10n.fieldComment
        }
    }
    
    /// 右クリックメニューから「全トラックに適用」をサポートする列かどうか
    /// 右クリックの「ファイルの情報に戻す」に対応するか
    var supportsRevertToFile: Bool {
        switch self {
        case .title, .artist:
            return true
        case .trackNumber, .composer, .conductor, .orchestra, .genre, .year, .comment:
            return false
        }
    }
    
    var supportsApplyToAll: Bool {
        switch self {
        case .artist, .composer, .conductor, .orchestra, .genre, .year:
            return true
        case .trackNumber, .title, .comment:
            return false
        }
    }
}

/// トラック番号欄の右クリックメニューに出す「連番をセットする」操作の種類
enum TrackNumberingAction {
    /// 全トラックのトラック番号が空
    case assign
    /// 一部のトラックだけトラック番号が空
    case renumber
    
    var menuTitle: String {
        switch self {
        case .assign:
            return L10n.tr("自動で番号をセットする", "Auto-Assign Track Numbers")
        case .renumber:
            return L10n.tr("リストの順で番号をセットし直す", "Renumber Tracks in List Order")
        }
    }
}

/// JSON メタデータを読み込み済みトラックへ照合した結果
struct JSONMatchResult: Equatable {
    /// JSON のトラックと対応したファイルの曲数
    let matchedCount: Int
    /// 対応するファイルがなく適用されなかった JSON トラックの表示名
    let unmatchedTrackLabels: [String]
}

/// JSON メタデータを反映した結果（ログ出力用）
struct JSONApplyOutcome: Equatable {
    let albumTitle: String?
    let trackCount: Int
    /// ファイルとの照合結果（ファイルが読み込まれていない場合は nil）
    let match: JSONMatchResult?
    /// 1 未満のため無視した値
    let ignoredValues: [String]
    /// 曲名が空のトラックの表示名
    let untitledTrackLabels: [String]
}

/// 読み込み後のメタデータへ引き継ぐ、読み込み前の入力値
struct LoadingCarryOver: Equatable {
    let catalogNumber: String?
    let label: String?
}

/// ファイル読み込みを完了した結果（ログ出力用）
struct LoadedFilesApplyOutcome {
    enum MetadataSource: Equatable {
        /// 適用済み JSON と照合した
        case appliedJSON(JSONMatchResult)
        /// ファイルから抽出した（アルバム名がない場合は nil）
        case files(albumTitle: String?)
    }
    
    /// 並べ替え後のファイル一覧
    let orderedFiles: [(rowIndex: Int, file: LoadedAudioFile)]
    let metadataSource: MetadataSource
}

/// トラック番号を振り直した結果（ログ出力用）
struct TrackNumberingOutcome: Equatable {
    let action: TrackNumberingAction
    let trackCount: Int
    /// ディスクごとに連番を振ったか
    let isPerDisc: Bool
}

/// ファイル情報タブのメタデータモデル。
/// 読み込み済みトラックの一覧と、編集中・JSON 適用中のアルバムメタデータを保持する（UI・ファイル I/O には依存しない）
struct FileMetadataModel {
    private(set) var tracks: [AudioTrackItem] = []
    private(set) var albumMetadata: AlbumMetadata? = nil
    /// JSON タブの「適用」から設定された元の JSON メタデータ（後からファイルをドロップした際の番号照合にも使用）
    private(set) var appliedJSONMetadata: AlbumMetadata? = nil
    
    // MARK: - 一覧の状態
    
    /// トラック・メタデータ・適用済み JSON のいずれも持っていないか
    var isEmpty: Bool {
        tracks.isEmpty && albumMetadata == nil && appliedJSONMetadata == nil
    }
    
    /// アルバム項目またはトラック項目のいずれかに有効なメタデータが存在するか
    var hasMetadata: Bool {
        albumMetadata?.hasAnyMetadata == true
    }
    
    /// 作曲家・指揮者・オーケストラのいずれかに値が設定されているか
    var hasClassicalMetadata: Bool {
        albumMetadata?.hasClassicalMetadata == true
    }
    
    /// 最初に読み込まれたファイルのディレクトリ URL
    var firstLoadedFileDirectory: URL? {
        tracks.first(where: { $0.sourceURL != nil })?.sourceURL?.deletingLastPathComponent()
    }
    
    /// ファイルがドロップされており、かつ現在のメタデータにディスク番号がセットされている場合のみディスク番号列を表示する
    var shouldShowDiscNumberColumn: Bool {
        guard !tracks.isEmpty, let meta = albumMetadata else { return false }
        if meta.discNumber != nil { return true }
        return tracks.contains { meta.track(atRow: $0.rowIndex)?.discNumber != nil }
    }
    
    /// メタデータテーブルに表示するトラック一覧
    /// 読み込み済みトラックがない場合でも、JSON から適用されたトラックを表示する
    var displayTracks: [AudioTrackItem] {
        if !tracks.isEmpty {
            return tracks
        }
        guard let meta = albumMetadata else { return [] }
        return meta.tracks.enumerated().map { index, _ in
            AudioTrackItem(rowIndex: index + 1)
        }
    }
    
    /// メタデータに変更があり「ファイルに適用」の対象となるトラック一覧
    func pendingMetadataTracks(id3TagVersion: ID3TagVersion) -> [AudioTrackItem] {
        tracks.filter {
            $0.sourceURL != nil
                && $0.format != nil
                && trackMetadataApplyStatus(for: $0, id3TagVersion: id3TagVersion) != .unchanged
        }
    }
    
    /// ファイルとメタデータのうち、多い方のトラック数
    var metadataTrackCount: Int {
        max(tracks.count, albumMetadata?.tracks.count ?? 0)
    }
    
    // MARK: - ファイルの読み込み・適用に伴う行の更新
    
    /// 読み込みを開始し、ファイル名だけの仮の行を並べる
    /// - Returns: 読み込み後のメタデータへ引き継ぐ入力値（`finishLoading` へ渡す）
    mutating func beginLoading(candidates: [AudioFileCandidate]) -> LoadingCarryOver {
        // ファイル読み込み前に入力された規格番号・レーベルは、読み込み後のメタデータへ引き継ぐ
        // （既にファイルが読み込まれていた場合は別アルバムへの差し替えとみなして引き継がない）
        let carryOver = LoadingCarryOver(
            catalogNumber: tracks.isEmpty ? albumMetadata?.normalizedCatalogNumber : nil,
            label: tracks.isEmpty ? albumMetadata?.normalizedLabel : nil
        )
        
        // JSON タブから適用中のメタデータ以外は、新しいファイル一覧と混ざらないようクリアする
        if appliedJSONMetadata == nil {
            albumMetadata = nil
        }
        
        tracks = candidates.enumerated().map { index, candidate in
            AudioTrackItem(
                rowIndex: index + 1,
                sourceURL: candidate.url,
                format: candidate.tentativeFormat,
                duration: nil,
                isLoadingMetadata: true
            )
        }
        return carryOver
    }
    
    /// 読み込みが終わった 1 曲の行を、ファイルの情報で更新する
    mutating func updateLoadingTrack(with loadedFile: LoadedAudioFile) {
        guard let index = tracks.firstIndex(where: { $0.sourceURL == loadedFile.url }) else { return }
        tracks[index] = Self.makeLoadedTrack(rowIndex: tracks[index].rowIndex, file: loadedFile)
    }
    
    /// 読み込みをスキップした曲の行を削除する
    mutating func removeLoadingTrack(url: URL) {
        tracks.removeAll { $0.sourceURL == url }
    }
    
    /// 1 曲も読み込めなかった場合に一覧を空へ戻す
    mutating func cancelLoadingAsEmpty() {
        tracks = []
    }
    
    /// 読み込みを完了し、一覧を並べ替えてメタデータを確定する
    mutating func finishLoading(
        loadedFiles: [LoadedAudioFile],
        carryOver: LoadingCarryOver
    ) -> LoadedFilesApplyOutcome {
        let ordered = orderLoadedFiles(loadedFiles)
        tracks = ordered.map { Self.makeLoadedTrack(rowIndex: $0.rowIndex, file: $0.file) }
        
        let metadataSource: LoadedFilesApplyOutcome.MetadataSource
        if let jsonMeta = appliedJSONMetadata {
            let aligned = alignJSONMetadata(jsonMeta, to: tracks)
            albumMetadata = aligned.metadata
            metadataSource = .appliedJSON(aligned.match)
        } else {
            albumMetadata = AudioFileLoader.buildAlbumMetadata(from: ordered)
            metadataSource = .files(albumTitle: albumMetadata?.normalizedAlbum)
        }
        
        if let catalogNumber = carryOver.catalogNumber {
            fillCatalogNumberIfEmpty(catalogNumber)
        }
        if let label = carryOver.label {
            fillLabelIfEmpty(label)
        }
        // FLAC / ALAC / WavPack に記録されたレーベル・規格番号は、空でない値が 1 種類だけのときに欄へ表示する
        // （JSON や読み込み前の入力で値が決まっている場合はそちらを優先）
        if case .single(let value) = fileCatalogNumberAggregate {
            fillCatalogNumberIfEmpty(value)
        }
        if case .single(let value) = fileLabelAggregate {
            fillLabelIfEmpty(value)
        }
        
        return LoadedFilesApplyOutcome(orderedFiles: ordered, metadataSource: metadataSource)
    }
    
    private mutating func fillCatalogNumberIfEmpty(_ value: String) {
        guard albumMetadata?.normalizedCatalogNumber == nil else { return }
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
        meta.catalogNumber = value
        self.albumMetadata = meta
    }
    
    private mutating func fillLabelIfEmpty(_ value: String) {
        guard albumMetadata?.normalizedLabel == nil else { return }
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
        meta.label = value
        self.albumMetadata = meta
    }
    
    /// メタデータの適用が終わった行を、書き込んだ内容と適用後のファイルの状態で更新する
    mutating func markTrackApplied(
        rowIndex: Int,
        resolved: ResolvedTrackMetadata?,
        inPlaceInfo: MetadataInPlaceInfo,
        isFLACForAudio: Bool
    ) {
        guard let index = tracks.firstIndex(where: { $0.rowIndex == rowIndex }) else { return }
        let existing = tracks[index]
        tracks[index] = AudioTrackItem(
            rowIndex: existing.rowIndex,
            sourceURL: existing.sourceURL,
            format: existing.format,
            duration: existing.duration,
            sampleRate: existing.sampleRate,
            bitDepth: existing.bitDepth,
            isFloatPCM: existing.isFloatPCM,
            isLoadingMetadata: false,
            originalMetadataSnapshot: TrackMetadataSnapshot(resolved: resolved),
            inPlaceInfo: inPlaceInfo,
            isFLACForAudio: isFLACForAudio
        )
    }
    
    private static func makeLoadedTrack(rowIndex: Int, file: LoadedAudioFile) -> AudioTrackItem {
        AudioTrackItem(
            rowIndex: rowIndex,
            sourceURL: file.url,
            format: file.format,
            duration: file.duration,
            sampleRate: file.sampleRate,
            bitDepth: file.bitDepth,
            isFloatPCM: file.isFloatPCM,
            isLoadingMetadata: false,
            originalMetadataSnapshot: TrackMetadataSnapshot(extracted: file.metadata),
            inPlaceInfo: file.inPlaceInfo,
            isFLACForAudio: file.isFLACForAudio
        )
    }
    
    private func orderLoadedFiles(_ files: [LoadedAudioFile]) -> [(rowIndex: Int, file: LoadedAudioFile)] {
        // ディスク番号（あれば）→ トラック番号（あれば）→ ファイル名自然順で並べて 1 始まりの行インデックスを割り当てる
        let sorted = files.sorted { lhs, rhs in
            switch (lhs.metadata?.discNumber, rhs.metadata?.discNumber) {
            case let (l?, r?) where l != r:
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                break
            }
            
            switch (lhs.metadata?.trackNumber, rhs.metadata?.trackNumber) {
            case let (l?, r?) where l != r:
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
            }
        }
        
        return sorted.enumerated().map { index, file in
            (rowIndex: index + 1, file: file)
        }
    }
    
    // MARK: - JSON の反映・生成
    
    /// JSON 文字列を解析してメタデータへ反映する（読み込み済みファイルがある場合は番号で照合する）
    mutating func applyJSONMetadata(_ jsonString: String) throws -> JSONApplyOutcome {
        var (parsed, ignoredValues) = try AlbumMetadata.parse(from: jsonString)
        if parsed.tracks.allSatisfy({ $0.trackNumber != nil }) {
            parsed.tracks.sort { lhs, rhs in
                let lDisc = lhs.discNumber ?? parsed.discNumber
                let rDisc = rhs.discNumber ?? parsed.discNumber
                switch (lDisc, rDisc) {
                case let (l?, r?) where l != r:
                    return l < r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return (lhs.trackNumber ?? 0) < (rhs.trackNumber ?? 0)
                }
            }
        }
        // AI などが返した JSON に規格品番・レーベル・総トラック数が含まれていない場合は、入力済みの値を引き継ぐ
        if parsed.normalizedCatalogNumber == nil {
            parsed.catalogNumber = self.albumMetadata?.normalizedCatalogNumber
        }
        if parsed.normalizedLabel == nil {
            parsed.label = self.albumMetadata?.normalizedLabel
        }
        if parsed.trackTotal == nil {
            parsed.trackTotal = self.albumMetadata?.trackTotal
        }
        self.appliedJSONMetadata = parsed
        
        let match: JSONMatchResult?
        if tracks.isEmpty {
            self.albumMetadata = parsed
            match = nil
        } else {
            let aligned = alignJSONMetadata(parsed, to: tracks)
            self.albumMetadata = aligned.metadata
            match = aligned.match
        }
        
        let untitledTracks = parsed.tracks.enumerated()
            .filter { $0.element.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { $0.element.trackNumber.map(String.init) ?? L10n.tr("\($0.offset + 1) 行目", "Row \($0.offset + 1)") }
        return JSONApplyOutcome(
            albumTitle: parsed.normalizedAlbum,
            trackCount: parsed.tracks.count,
            match: match,
            ignoredValues: ignoredValues,
            untitledTrackLabels: untitledTracks
        )
    }
    
    /// JSON メタデータを読み込み済みトラック一覧へ trackNumber（両側にディスク番号がある複数ディスク時は discNumber + trackNumber）で照合・整列する。
    /// JSON 側だけ複数ディスク番号を持つ場合（ファイル側に discNumber タグがない場合）は、
    /// (discNumber, trackNumber) 順の通し番号（1 始まり）で照合する。
    /// 一致しない JSON トラックはどのファイルにも適用しない。
    private func alignJSONMetadata(
        _ jsonMeta: AlbumMetadata,
        to rows: [AudioTrackItem]
    ) -> (metadata: AlbumMetadata, match: JSONMatchResult) {
        struct TrackMatchKey: Hashable, Comparable {
            let discNumber: Int?
            let trackNumber: Int
            
            static func < (lhs: TrackMatchKey, rhs: TrackMatchKey) -> Bool {
                switch (lhs.discNumber, rhs.discNumber) {
                case let (l?, r?) where l != r:
                    return l < r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.trackNumber < rhs.trackNumber
                }
            }
            
            var displayLabel: String {
                if let discNumber {
                    return "Disc \(discNumber)-\(trackNumber)"
                }
                return "\(trackNumber)"
            }
        }
        
        let jsonDiscs = Set(jsonMeta.tracks.compactMap { $0.discNumber ?? jsonMeta.discNumber })
        let fileDiscs = Set(rows.compactMap { $0.originalMetadataSnapshot?.discNumber })
        // 両側にディスク番号があり、少なくとも片方が複数ディスクのときだけ (discNumber, trackNumber) で照合する
        let useDiscMatching = !jsonDiscs.isEmpty && !fileDiscs.isEmpty && (jsonDiscs.count > 1 || fileDiscs.count > 1)
        // JSON 側だけ複数ディスク（ファイル側に discNumber がない）場合は、JSON 内の (discNumber, trackNumber) 順の通し番号で照合する
        let useSequentialJSONIndex = jsonDiscs.count > 1 && fileDiscs.isEmpty
        
        // JSON 側で trackNumber が指定されているエントリをキーマップ化
        var jsonByKey: [TrackMatchKey: TrackMetadata] = [:]
        var allNumberedKeys: [(key: TrackMatchKey, label: String)] = []
        var unnumberedJSON: [TrackMetadata] = []
        var sequentialNumber = 0
        for t in jsonMeta.tracks {
            if let num = t.trackNumber {
                let key: TrackMatchKey
                let label: String
                if useSequentialJSONIndex {
                    sequentialNumber += 1
                    key = TrackMatchKey(discNumber: nil, trackNumber: sequentialNumber)
                    if let disc = t.discNumber ?? jsonMeta.discNumber {
                        label = "Disc \(disc)-\(num)"
                    } else {
                        label = "\(num)"
                    }
                } else {
                    let disc = useDiscMatching ? (t.discNumber ?? jsonMeta.discNumber) : nil
                    key = TrackMatchKey(discNumber: disc, trackNumber: num)
                    label = key.displayLabel
                }
                if jsonByKey[key] == nil {
                    jsonByKey[key] = t
                    allNumberedKeys.append((key: key, label: label))
                }
            } else {
                unnumberedJSON.append(t)
            }
        }
        
        // ディスク番号を使わない照合で、ファイル側のトラック番号に重複がある場合（例: 複数ディスクのファイルに
        // discNumber なし・trackNumber が重複している、または JSON 側に discNumber がない）は並び順（rowIndex）を照合キーとする
        let fileTrackNumbers = rows.compactMap { $0.originalMetadataSnapshot?.trackNumber }
        let hasDuplicateFileTrackNumbers = !useDiscMatching && Set(fileTrackNumbers).count < fileTrackNumbers.count
        
        var usedKeys = Set<TrackMatchKey>()
        var unnumberedCursor = 0
        var matchedCount = 0
        var fallbackIndexByDisc: [Int?: Int] = [:]
        
        let alignedTracks: [TrackMetadata] = rows.map { row in
            let orig = row.originalMetadataSnapshot
            let rowDisc = useDiscMatching ? orig?.discNumber : nil
            let nextFallback = fallbackIndexByDisc[rowDisc, default: 1]
            fallbackIndexByDisc[rowDisc] = nextFallback + 1
            // ファイル側の照合番号: 既存トラック番号タグ（重複時は並び順）、なければディスク内または全体の並び順を照合キーとする
            let rowTrackNumber: Int
            if hasDuplicateFileTrackNumbers {
                rowTrackNumber = row.rowIndex
            } else {
                rowTrackNumber = orig?.trackNumber ?? (useDiscMatching ? nextFallback : row.rowIndex)
            }
            let rowKey = TrackMatchKey(discNumber: rowDisc, trackNumber: rowTrackNumber)
            
            if let matched = jsonByKey[rowKey] {
                usedKeys.insert(rowKey)
                matchedCount += 1
                return matched
            } else if unnumberedCursor < unnumberedJSON.count {
                let matched = unnumberedJSON[unnumberedCursor]
                unnumberedCursor += 1
                matchedCount += 1
                return matched
            } else {
                // 対応する JSON トラックがない行は他曲のデータを入れず、ファイルに記録されている元の値を維持
                return TrackMetadata(
                    trackNumber: orig?.trackNumber,
                    trackTotal: orig?.trackTotal,
                    discNumber: orig?.discNumber,
                    discTotal: orig?.discTotal,
                    title: orig?.title ?? "",
                    artist: orig?.artist,
                    composer: orig?.composer,
                    conductor: orig?.conductor,
                    orchestra: orig?.orchestra,
                    genre: orig?.genre,
                    year: orig?.year,
                    comment: orig?.comment
                )
            }
        }
        
        let unmatchedLabels = allNumberedKeys
            .filter { !usedKeys.contains($0.key) }
            .sorted { $0.key < $1.key }
            .map(\.label)
        
        var result = jsonMeta
        result.tracks = alignedTracks
        return (result, JSONMatchResult(matchedCount: matchedCount, unmatchedTrackLabels: unmatchedLabels))
    }
    
    /// 「JSONに書き出す」用のメタデータを返す（再生時間は AI 依頼用 JSON にだけ入れるので、ここでは付けない）
    func makeExportMetadata() -> AlbumMetadata? {
        albumMetadata
    }
    
    /// AI 依頼用 JSON を作れるか（メタデータがないプレーンな WAV でも、読み込み済みなら作れる）
    var canCopyAIRequestJSON: Bool {
        !tracks.isEmpty && !tracks.contains { $0.isLoadingMetadata }
    }
    
    /// メタデータを自動取得できるか（盤の特定には全曲の長さが必要）
    var canFetchMetadataWithAI: Bool {
        canCopyAIRequestJSON && tracks.allSatisfy { ($0.duration ?? 0) > 0 }
    }
    
    /// 盤を探すための手がかり（手元のアーティスト名・アルバム名・曲の長さ）
    func makeReleaseClue() -> ReleaseClue {
        let resolved = tracks.map { albumMetadata?.resolvedTrack(atRow: $0.rowIndex) }
        return ReleaseClue(
            artistNames: [albumMetadata?.normalizedAlbumArtist].compactMap { $0 } + resolved.compactMap { $0?.artist },
            albumTitle: albumMetadata?.normalizedAlbum,
            label: albumMetadata?.normalizedLabel,
            catalogNumber: albumMetadata?.normalizedCatalogNumber,
            durations: tracks.map { $0.duration ?? 0 },
            discNumbers: resolved.map { $0?.discNumber }
        )
    }
    
    /// 特定した盤を元に作ったメタデータを反映する。盤との対応は行の順番で決まっているので、番号での照合は行わない。
    /// 今のファイルだけの情報なので、次に読み込むファイルへは引き継がない
    mutating func applyIdentifiedMetadata(_ metadata: AlbumMetadata) {
        appliedJSONMetadata = nil
        albumMetadata = metadata
    }
    
    /// AI に空欄を埋めてもらうための JSON を生成する（作れない状態なら nil）。
    /// 値のない文字列項目は "" で出し、トラック番号と長さはファイルから補う（trackTotal は出力しない）
    func makeAIRequestJSONString(includeClassicalFields: Bool) throws -> String? {
        guard canCopyAIRequestJSON else { return nil }
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
        if meta.tracks.count < tracks.count {
            meta.tracks.append(contentsOf: AlbumMetadata.empty(trackCount: tracks.count - meta.tracks.count).tracks)
        }
        for row in tracks {
            let index = row.rowIndex - 1
            guard meta.tracks.indices.contains(index) else { continue }
            if meta.tracks[index].trackNumber == nil {
                // JSON 適用時の照合キー（既存のトラック番号タグ、なければ並び順）と揃える
                meta.tracks[index].trackNumber = row.originalMetadataSnapshot?.trackNumber ?? row.rowIndex
            }
        }
        meta = withTrackLengths(meta)
        return try meta.toJSONString(
            includeEmptyFields: true,
            includeClassicalEmptyFields: includeClassicalFields
        )
    }
    
    /// 各トラックの再生時間を参考情報として付ける（AI 依頼用 JSON だけで使う。JSON を適用するときは無視される）
    private func withTrackLengths(_ meta: AlbumMetadata) -> AlbumMetadata {
        var meta = meta
        for row in tracks {
            let index = row.rowIndex - 1
            guard meta.tracks.indices.contains(index) else { continue }
            meta.tracks[index].length = row.formattedDuration
        }
        return meta
    }
    
    // MARK: - メタデータの編集
    
    mutating func updateAlbumTitle(_ value: String) {
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
        meta.album = value.isEmpty ? nil : value
        self.albumMetadata = meta
    }
    
    mutating func updateAlbumArtist(_ value: String) {
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
        meta.albumArtist = value.isEmpty ? nil : value
        self.albumMetadata = meta
    }
    
    mutating func updateLabel(_ value: String) {
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
        meta.label = value.isEmpty ? nil : value
        self.albumMetadata = meta
    }
    
    mutating func updateCatalogNumber(_ value: String) {
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
        meta.catalogNumber = value.isEmpty ? nil : value
        self.albumMetadata = meta
    }
    
    /// アルバム共通のトラック数（総トラック数）を更新し、全ファイルへ同じ値を反映する
    mutating func updateTrackTotal(_ value: String) {
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
        meta.trackTotal = Self.parsePositiveIntAllowingFullwidth(value)
        // 全ファイル共通のトラック数として扱うため、各曲の個別値はクリアする
        for i in meta.tracks.indices {
            meta.tracks[i].trackTotal = nil
        }
        self.albumMetadata = meta
    }
    
    /// アルバム共通のコメントを更新し、全ファイルへ同じ値を反映する
    mutating func updateComment(_ value: String) {
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
        meta.comment = value.isEmpty ? nil : value
        // アルバム単位のコメントとして扱うため、各曲の個別値はクリアする
        for i in meta.tracks.indices {
            meta.tracks[i].comment = nil
        }
        self.albumMetadata = meta
    }
    
    func trackFieldValue(rowIndex: Int, field: TrackMetadataField) -> String {
        guard let meta = self.albumMetadata else { return "" }
        let track = meta.track(atRow: rowIndex)
        switch field {
        case .trackNumber: return track?.trackNumber.map(String.init) ?? ""
        case .title: return track?.title ?? ""
        case .artist: return track?.artist ?? ""
        case .composer: return track?.composer ?? meta.composer ?? ""
        case .conductor: return track?.conductor ?? meta.conductor ?? ""
        case .orchestra: return track?.orchestra ?? meta.orchestra ?? ""
        case .genre: return track?.genre ?? meta.genre ?? ""
        case .year: return track?.year ?? meta.year ?? ""
        case .comment: return track?.comment ?? meta.comment ?? ""
        }
    }
    
    mutating func updateTrackMetadata(rowIndex: Int, field: TrackMetadataField, value: String) {
        guard rowIndex >= 1 else { return }
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: max(tracks.count, rowIndex))
        let normalized: String? = value.isEmpty ? nil : value
        
        // アルバム共通値が設定されているフィールドを空に上書きする場合は、
        // 他トラックへ共通値を展開してからアルバム共通値を解除する
        if normalized == nil {
            switch field {
            case .composer:
                if let common = meta.normalizedComposer {
                    for i in meta.tracks.indices where meta.tracks[i].composer == nil {
                        meta.tracks[i].composer = common
                    }
                    meta.composer = nil
                }
            case .conductor:
                if let common = meta.normalizedConductor {
                    for i in meta.tracks.indices where meta.tracks[i].conductor == nil {
                        meta.tracks[i].conductor = common
                    }
                    meta.conductor = nil
                }
            case .orchestra:
                if let common = meta.normalizedOrchestra {
                    for i in meta.tracks.indices where meta.tracks[i].orchestra == nil {
                        meta.tracks[i].orchestra = common
                    }
                    meta.orchestra = nil
                }
            case .genre:
                if let common = meta.normalizedGenre {
                    for i in meta.tracks.indices where meta.tracks[i].genre == nil {
                        meta.tracks[i].genre = common
                    }
                    meta.genre = nil
                }
            case .year:
                if let common = meta.normalizedYear {
                    for i in meta.tracks.indices where meta.tracks[i].year == nil {
                        meta.tracks[i].year = common
                    }
                    meta.year = nil
                }
            case .comment:
                if let common = meta.normalizedComment {
                    for i in meta.tracks.indices where meta.tracks[i].comment == nil {
                        meta.tracks[i].comment = common
                    }
                    meta.comment = nil
                }
            case .trackNumber, .title, .artist:
                break
            }
        }
        
        let index = rowIndex - 1
        while meta.tracks.count <= index {
            meta.tracks.append(TrackMetadata(
                trackNumber: nil,
                trackTotal: nil,
                title: "",
                artist: nil,
                composer: nil,
                genre: nil,
                year: nil,
                comment: nil
            ))
        }
        
        switch field {
        case .trackNumber:
            meta.tracks[index].trackNumber = Self.parsePositiveIntAllowingFullwidth(value)
        case .title: meta.tracks[index].title = value
        case .artist: meta.tracks[index].artist = normalized
        case .composer: meta.tracks[index].composer = normalized
        case .conductor: meta.tracks[index].conductor = normalized
        case .orchestra: meta.tracks[index].orchestra = normalized
        case .genre: meta.tracks[index].genre = normalized
        case .year: meta.tracks[index].year = Self.normalizeYearAllowingFullwidth(normalized)
        case .comment: meta.tracks[index].comment = normalized
        }
        
        self.albumMetadata = meta
    }
    
    /// ファイルに入っている値（読み込み時、または最後に「ファイルに適用」で書き込んだ値）
    private func fileFieldValue(for track: AudioTrackItem, field: TrackMetadataField) -> String? {
        guard track.sourceURL != nil, !track.isLoadingMetadata,
              let snapshot = track.originalMetadataSnapshot else { return nil }
        switch field {
        case .title: return snapshot.title
        case .artist: return snapshot.artist ?? ""
        case .trackNumber, .composer, .conductor, .orchestra, .genre, .year, .comment: return nil
        }
    }
    
    /// 「ファイルの情報に戻す」が実行できるか（編集されていて、ファイルの値と違うときだけ true）
    func canRevertTrackFieldToFile(rowIndex: Int, field: TrackMetadataField) -> Bool {
        guard field.supportsRevertToFile,
              let track = tracks.first(where: { $0.rowIndex == rowIndex }),
              let fileValue = fileFieldValue(for: track, field: field) else { return false }
        let current = trackFieldValue(rowIndex: rowIndex, field: field)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return current != fileValue
    }
    
    /// 指定トラックの項目を、ファイルに入っている値へ戻す
    /// - Returns: 値を戻したトラック（戻せない場合は nil）
    mutating func revertTrackFieldToFile(rowIndex: Int, field: TrackMetadataField) -> AudioTrackItem? {
        guard canRevertTrackFieldToFile(rowIndex: rowIndex, field: field),
              let track = tracks.first(where: { $0.rowIndex == rowIndex }),
              let fileValue = fileFieldValue(for: track, field: field) else { return nil }
        updateTrackMetadata(rowIndex: rowIndex, field: field, value: fileValue)
        return track
    }
    
    /// 指定フィールドの値を全トラックへ一括適用する（空文字の場合は何もしない）
    /// - Returns: 実際に適用した値（何もしなかった場合は nil）
    mutating func applyTrackMetadataToAllTracks(field: TrackMetadataField, value: String) -> String? {
        guard field.supportsApplyToAll else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        
        let targetCount = metadataTrackCount
        guard targetCount > 0 else { return nil }
        
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: targetCount)
        while meta.tracks.count < targetCount {
            meta.tracks.append(TrackMetadata(
                trackNumber: nil,
                trackTotal: nil,
                title: "",
                artist: nil,
                composer: nil,
                genre: nil,
                year: nil,
                comment: nil
            ))
        }
        
        let appliedValue: String
        switch field {
        case .artist:
            appliedValue = value
            for i in meta.tracks.indices {
                meta.tracks[i].artist = appliedValue
            }
        case .genre:
            appliedValue = value
            meta.genre = nil
            for i in meta.tracks.indices {
                meta.tracks[i].genre = appliedValue
            }
        case .year:
            appliedValue = Self.normalizeYearAllowingFullwidth(value) ?? value
            meta.year = nil
            for i in meta.tracks.indices {
                meta.tracks[i].year = appliedValue
            }
        case .composer:
            appliedValue = value
            meta.composer = nil
            for i in meta.tracks.indices {
                meta.tracks[i].composer = appliedValue
            }
        case .conductor:
            appliedValue = value
            meta.conductor = nil
            for i in meta.tracks.indices {
                meta.tracks[i].conductor = appliedValue
            }
        case .orchestra:
            appliedValue = value
            meta.orchestra = nil
            for i in meta.tracks.indices {
                meta.tracks[i].orchestra = appliedValue
            }
        case .comment:
            appliedValue = value
            meta.comment = nil
            for i in meta.tracks.indices {
                meta.tracks[i].comment = appliedValue
            }
        case .trackNumber, .title:
            return nil
        }
        
        self.albumMetadata = meta
        return appliedValue
    }
    
    /// 現在のトラック番号の入り具合から、右クリックメニューに出す操作を返す。
    /// 全トラックに番号が入っている場合や、読み込み中は nil（メニューを出さない）
    var trackNumberingAction: TrackNumberingAction? {
        let rows = displayTracks
        guard !rows.isEmpty, !rows.contains(where: { $0.isLoadingMetadata }) else { return nil }
        let filledCount = rows.filter { albumMetadata?.track(atRow: $0.rowIndex)?.trackNumber != nil }.count
        if filledCount == 0 { return .assign }
        if filledCount < rows.count { return .renumber }
        return nil
    }
    
    /// リストの並び順で、全トラックのトラック番号を 1 から振り直す（入力済みの番号も上書きする）。
    /// ディスク番号が設定されている場合はディスク番号ごとに 1 から連番を振り直す。
    mutating func assignTrackNumbersInListOrder() -> TrackNumberingOutcome? {
        guard let action = trackNumberingAction else { return nil }
        let rows = displayTracks
        let requiredCount = max(rows.map(\.rowIndex).max() ?? 0, albumMetadata?.tracks.count ?? 0)
        var meta = self.albumMetadata ?? AlbumMetadata.empty(trackCount: requiredCount)
        while meta.tracks.count < requiredCount {
            meta.tracks.append(TrackMetadata(
                trackNumber: nil,
                trackTotal: nil,
                title: "",
                artist: nil,
                composer: nil,
                genre: nil,
                year: nil,
                comment: nil
            ))
        }
        var nextTrackNumberByDisc: [Int?: Int] = [:]
        for row in rows {
            let discKey = row.originalMetadataSnapshot?.discNumber
                ?? meta.resolvedTrack(atRow: row.rowIndex)?.discNumber
            let nextNumber = nextTrackNumberByDisc[discKey, default: 1]
            meta.tracks[row.rowIndex - 1].trackNumber = nextNumber
            nextTrackNumberByDisc[discKey] = nextNumber + 1
        }
        self.albumMetadata = meta
        return TrackNumberingOutcome(
            action: action,
            trackCount: rows.count,
            isPerDisc: nextTrackNumberByDisc.count > 1
        )
    }
    
    /// メタデータと適用済み JSON を消去する（読み込み済みファイルの一覧は残す）
    mutating func clearAppliedMetadata() {
        albumMetadata = nil
        appliedJSONMetadata = nil
    }
    
    /// 読み込み済みファイル・メタデータ・適用済み JSON をすべて消去する
    mutating func clearAll() {
        tracks.removeAll()
        clearAppliedMetadata()
    }
    
    /// 全角数字を含む文字列を半角へ変換し、正の整数として有効な場合のみ Int を返す
    private static func parsePositiveIntAllowingFullwidth(_ value: String) -> Int? {
        let halfwidth = (value.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !halfwidth.isEmpty,
              halfwidth.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
              let parsed = Int(halfwidth),
              parsed > 0 else {
            return nil
        }
        return parsed
    }
    
    /// 全角数字（およびハイフン）を半角にすることで有効な年/日付（数字または YYYY-MM-DD 形式）になる場合のみ半角化する
    private static func normalizeYearAllowingFullwidth(_ value: String?) -> String? {
        guard let value else { return nil }
        let halfwidth = (value.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? value)
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "ー", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isValidNumericOrDate = !halfwidth.isEmpty
            && halfwidth.unicodeScalars.allSatisfy({ ($0.value >= 0x30 && $0.value <= 0x39) || $0.value == 0x2D })
            && halfwidth.unicodeScalars.contains(where: { $0.value >= 0x30 && $0.value <= 0x39 })
            && !halfwidth.hasPrefix("-") && !halfwidth.hasSuffix("-") && !halfwidth.contains("--")
        return isValidNumericOrDate ? halfwidth : value
    }
    
    // MARK: - 書き込む値の解決と差分判定
    
    /// 指定トラックへ書き込む解決済みメタデータ（混在アルバム名・アルバム・アーティストの元値維持、FLAC / ALAC / WavPack のレーベル・規格番号を含む）
    func resolvedMetadata(for track: AudioTrackItem) -> ResolvedTrackMetadata? {
        guard let meta = albumMetadata else { return nil }
        var result = meta.resolvedTrack(atRow: track.rowIndex)
        
        let resolvedAlbum = Self.resolvedAlbumHeaderValue(
            uiValue: meta.normalizedAlbum,
            aggregate: fileAlbumAggregate,
            originalValue: track.originalMetadataSnapshot?.album
        )
        let resolvedAlbumArtist = Self.resolvedAlbumHeaderValue(
            uiValue: meta.normalizedAlbumArtist,
            aggregate: fileAlbumArtistAggregate,
            originalValue: track.originalMetadataSnapshot?.albumArtist
        )
        if resolvedAlbum != result?.album || resolvedAlbumArtist != result?.albumArtist {
            var updated = result ?? .blank
            updated.album = resolvedAlbum
            updated.albumArtist = resolvedAlbumArtist
            result = updated
        }
        
        guard Self.supportsLabelAndCatalogNumber(track.format) else { return result }
        let label = Self.resolvedFileTagValue(
            uiValue: meta.normalizedLabel,
            aggregate: fileLabelAggregate,
            originalValue: track.originalMetadataSnapshot?.label
        )
        let catalogNumber = Self.resolvedFileTagValue(
            uiValue: meta.normalizedCatalogNumber,
            aggregate: fileCatalogNumberAggregate,
            originalValue: track.originalMetadataSnapshot?.catalogNumber
        )
        guard label != nil || catalogNumber != nil else { return result }
        var withTags = result ?? .blank
        withTags.label = label
        withTags.catalogNumber = catalogNumber
        return withTags
    }
    
    /// 指定トラックで元ファイルから変更されている項目名一覧を返す
    func changedMetadataFields(for track: AudioTrackItem) -> [String] {
        guard track.sourceURL != nil, !track.isLoadingMetadata, albumMetadata != nil else {
            return []
        }
        let resolved = resolvedMetadata(for: track)
        let currentSnapshot = TrackMetadataSnapshot(resolved: resolved)
        let baseline = track.originalMetadataSnapshot ?? .empty
        return currentSnapshot.changedFields(comparedTo: baseline)
    }
    
    /// 各トラックのメタデータ適用状態（変更なし / 適用前 / 再構成が必要）を返す
    func trackMetadataApplyStatus(for track: AudioTrackItem, id3TagVersion: ID3TagVersion) -> TrackMetadataApplyStatus {
        guard track.sourceURL != nil, !track.isLoadingMetadata, albumMetadata != nil else {
            return .unchanged
        }
        let resolved = resolvedMetadata(for: track)
        let currentSnapshot = TrackMetadataSnapshot(resolved: resolved)
        let baseline = track.originalMetadataSnapshot ?? .empty
        guard currentSnapshot != baseline else {
            return .unchanged
        }
        let options = MetadataWriteOptions(id3Version: id3TagVersion)
        if let format = track.format,
           let info = track.inPlaceInfo,
           AudioMetadataWriter.canUpdateInPlace(format: format, info: info, metadata: resolved, options: options) {
            return .pendingInPlace
        }
        return .requiresRebuild
    }
    
    private static func resolvedAlbumHeaderValue(
        uiValue: String?,
        aggregate: AlbumHeaderAggregate,
        originalValue: String?
    ) -> String? {
        switch aggregate {
        case .none, .uniform:
            return uiValue
        case .mixed:
            return uiValue ?? originalValue
        }
    }
    
    /// FLAC / ALAC / WavPack トラックへ書き込むレーベル・規格番号の値を決める（トラックごとの元の値を基準にする）
    /// - どのトラックにも値がない: 欄の値を全トラックへ書き込む
    /// - 値が 1 種類（表示中）: 編集結果は値を持っていたトラックにだけ反映する（空にしたら削除）。値のないトラックは空のまま
    /// - 値がバラバラ（空欄）: 入力されたら値を持っていたトラックにだけ書き込む。空欄のままなら各ファイルの元の値を残す
    private static func resolvedFileTagValue(
        uiValue: String?,
        aggregate: FileTagAggregate,
        originalValue: String?
    ) -> String? {
        switch aggregate {
        case .none:
            return uiValue
        case .single:
            guard originalValue != nil else { return nil }
            return uiValue
        case .mixed:
            guard originalValue != nil else { return nil }
            return uiValue ?? originalValue
        }
    }
    
    // MARK: - ファイルのタグ値の集約と欄のプレースホルダ
    
    /// レーベル・規格番号をタグに書き込める形式か
    private static func supportsLabelAndCatalogNumber(_ format: AudioSourceFormat?) -> Bool {
        guard let format else { return false }
        return AudioMetadataWriter.supportsLabelAndCatalogNumber(for: format)
    }
    
    /// 読み込み済み FLAC / ALAC / WavPack トラックのレーベルの集約結果（ファイルに記録されている値）
    var fileLabelAggregate: FileTagAggregate {
        Self.aggregateFileTag(in: tracks, \.label)
    }
    
    /// 読み込み済み FLAC / ALAC / WavPack トラックの規格番号の集約結果（ファイルに記録されている値）
    var fileCatalogNumberAggregate: FileTagAggregate {
        Self.aggregateFileTag(in: tracks, \.catalogNumber)
    }
    
    /// レーベル欄のプレースホルダ
    var labelFieldPlaceholder: String {
        fileTagFieldPlaceholder(
            uiValue: albumMetadata?.normalizedLabel,
            aggregate: fileLabelAggregate
        )
    }
    
    /// 規格番号欄のプレースホルダ
    var catalogNumberFieldPlaceholder: String {
        fileTagFieldPlaceholder(
            uiValue: albumMetadata?.normalizedCatalogNumber,
            aggregate: fileCatalogNumberAggregate
        )
    }
    
    /// 読み込み済みトラックのアルバム名の集約結果
    var fileAlbumAggregate: AlbumHeaderAggregate {
        Self.aggregateAlbumHeader(in: tracks, \.album)
    }
    
    /// 読み込み済みトラックのアルバム・アーティストの集約結果
    var fileAlbumArtistAggregate: AlbumHeaderAggregate {
        Self.aggregateAlbumHeader(in: tracks, \.albumArtist)
    }
    
    /// アルバム・タイトル欄のプレースホルダ
    var albumFieldPlaceholder: String {
        if albumMetadata?.normalizedAlbum == nil, fileAlbumAggregate == .mixed {
            return L10n.tr("(複数のデータ)", "(Multiple Values)")
        }
        return L10n.tr("アルバム・タイトルを入力", "Enter album title")
    }
    
    /// アルバム・アーティスト欄のプレースホルダ
    var albumArtistFieldPlaceholder: String {
        if albumMetadata?.normalizedAlbumArtist == nil, fileAlbumArtistAggregate == .mixed {
            return L10n.tr("(複数のデータ)", "(Multiple Values)")
        }
        return L10n.tr("アルバム・アーティストを入力", "Enter album artist")
    }
    
    private static func aggregateAlbumHeader(
        in tracks: [AudioTrackItem],
        _ keyPath: KeyPath<TrackMetadataSnapshot, String?>
    ) -> AlbumHeaderAggregate {
        guard !tracks.isEmpty else { return .none }
        let values = tracks.map { $0.originalMetadataSnapshot?[keyPath: keyPath] }
        let nonNilValues = values.compactMap { $0 }
        if nonNilValues.isEmpty { return .none }
        if nonNilValues.count == tracks.count,
           let first = nonNilValues.first,
           nonNilValues.allSatisfy({ $0 == first }) {
            return .uniform(first)
        }
        return .mixed
    }
    
    /// トラック数欄のプレースホルダ（曲ごとに値が異なる混在時は「(複数のデータ)」、それ以外は「設定なし」）
    var trackTotalFieldPlaceholder: String {
        if let meta = albumMetadata,
           meta.trackTotal == nil,
           meta.tracks.contains(where: { $0.trackTotal != nil }) {
            return L10n.tr("(複数のデータ)", "(Multiple Values)")
        }
        return L10n.tr("設定なし", "Not set")
    }
    
    /// コメント欄のプレースホルダ（曲ごとに値が異なる混在時は「(複数のデータ)」）
    var commentFieldPlaceholder: String {
        if let meta = albumMetadata,
           meta.normalizedComment == nil,
           meta.tracks.contains(where: { !($0.comment?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }) {
            return L10n.tr("(複数のデータ)", "(Multiple Values)")
        }
        return L10n.tr("コメントを入力", "Enter comment")
    }
    
    /// 値が表示されていた欄を空にした場合は「(削除)」、それ以外はプレースホルダなし
    private func fileTagFieldPlaceholder(uiValue: String?, aggregate: FileTagAggregate) -> String {
        guard uiValue == nil, albumMetadata != nil, case .single = aggregate else { return "" }
        return L10n.tr("(削除)", "(Delete)")
    }
    
    private static func aggregateFileTag(
        in tracks: [AudioTrackItem],
        _ keyPath: KeyPath<TrackMetadataSnapshot, String?>
    ) -> FileTagAggregate {
        var values: [String] = []
        for track in tracks where supportsLabelAndCatalogNumber(track.format) {
            guard let value = track.originalMetadataSnapshot?[keyPath: keyPath], !values.contains(value) else { continue }
            values.append(value)
        }
        switch values.count {
        case 0: return .none
        case 1: return .single(values[0])
        default: return .mixed
        }
    }
}
