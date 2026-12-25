//
//  WavPackMetadataCodec.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// WavPack ファイルの解析結果（ストリーム情報・APEv2 メタデータ・タグ位置）
struct WavPackFileInfo: Sendable {
    let duration: TimeInterval?
    let sampleRate: Double?
    let bitDepth: Int?
    let channels: Int?
    let isDSD: Bool
    let isFloat: Bool
    let metadata: ExtractedTrackMetadata?
    let detectedSources: [String]
    let appliedSourceLabel: String?
    let inPlaceInspection: WavPackInPlaceInspection
}

/// WavPack の末尾タグ領域の位置（インプレース更新用）
struct WavPackInPlaceInspection: Equatable, Sendable {
    let canUpdateInPlace: Bool
    /// 既存 APEv2 タグ（ヘッダ含む）の開始位置。タグがなければ音声ブロック末尾
    let tagStartOffset: UInt64

    static let unsupported = WavPackInPlaceInspection(canUpdateInPlace: false, tagStartOffset: 0)
}

/// WavPack メタデータ更新結果
struct WavPackMetadataUpdateResult: Sendable {
    let wroteTag: Bool
    let preservedItemCount: Int
}

enum WavPackMetadataError: LocalizedError {
    case invalidFile(String)

    var errorDescription: String? {
        switch self {
        case .invalidFile(let fileName):
            return L10n.tr(
                "有効な WavPack ファイルではありません: \(fileName)",
                "Not a valid WavPack file: \(fileName)"
            )
        }
    }
}

/// WavPack (.wv) のヘッダ解析と、末尾 APEv2 タグの高速インプレース読み書きを行うコーデック
///
/// 音声ブロックには一切触れず、ファイル末尾の APEv2 タグ領域だけを書き換える。
/// このアプリで扱わない項目（カバーアート、ReplayGain 等）は保持する。
struct WavPackMetadataCodec: AudioMetadataCodec {
    let format: AudioSourceFormat = .wavPack
    let supportsLabelAndCatalogNumber = true

    // MARK: - AudioMetadataCodec

    func tagFormatDisplayName(options: MetadataWriteOptions) -> String {
        "APEv2"
    }

    func loadFile(from url: URL) async -> CodecFileLoadResult {
        guard let info = Self.inspectAndExtract(from: url) else {
            return .unmatchedFormat(reason: L10n.tr(
                "有効な WavPack ファイルではありません",
                "Not a valid WavPack file"
            ))
        }
        return .loaded(LoadedAudioFile(
            url: url,
            format: format,
            duration: info.duration,
            sampleRate: info.sampleRate,
            bitDepth: info.bitDepth,
            isFloatPCM: info.isFloat,
            metadata: info.metadata,
            detectedMetadataSources: info.detectedSources,
            appliedMetadataSource: info.appliedSourceLabel,
            inPlaceInfo: MetadataInPlaceInfo(info.inPlaceInspection)
        ))
    }

    func inspectInPlace(at url: URL) -> MetadataInPlaceInfo {
        MetadataInPlaceInfo(Self.inspectAndExtract(from: url)?.inPlaceInspection ?? .unsupported)
    }

    func canUpdateInPlace(
        _ info: MetadataInPlaceInfo,
        metadata: ResolvedTrackMetadata?,
        options: MetadataWriteOptions
    ) -> Bool {
        info.inspection(as: WavPackInPlaceInspection.self)?.canUpdateInPlace ?? false
    }

    func applyMetadata(
        _ metadata: ResolvedTrackMetadata?,
        to url: URL,
        options: MetadataWriteOptions
    ) throws -> AudioMetadataApplyResult {
        let result = try Self.updateMetadata(at: url, metadata: metadata)
        return AudioMetadataApplyResult(
            format: format,
            tagKind: .apeV2,
            wroteTag: result.wroteTag,
            preservedItemCount: result.preservedItemCount,
            usedInPlaceUpdate: true
        )
    }

    // MARK: - WavPack header constants

    private static let monoFlag: UInt32 = 0x4
    private static let floatData: UInt32 = 0x80
    private static let shiftLSB: UInt32 = 13
    private static let shiftMask: UInt32 = 0x1f << 13
    private static let srateLSB: UInt32 = 23
    private static let srateMask: UInt32 = 0xf << 23
    private static let dsdFlag: UInt32 = 0x80000000

    private static let standardSampleRates: [UInt32] = [
        6000, 8000, 9600, 11025, 12000, 16000, 22050,
        24000, 32000, 44100, 48000, 64000, 88200, 96000, 192000
    ]

    // MARK: - APEv2 constants

    private static let apePreamble = Data("APETAGEX".utf8)
    private static let apeFooterSize = 32
    private static let flagContainsHeader: UInt32 = 0x80000000
    private static let flagIsHeader: UInt32 = 0x20000000
    private static let itemTypeMask: UInt32 = 0x6 // 0: UTF-8 テキスト, 1: バイナリ, 2: 外部参照

    /// このアプリが管理するタグ項目のキー（小文字）。書き込み時はこれらを置き換え、それ以外は保持する
    private static let managedKeys: Set<String> = [
        "title", "artist", "album", "album artist", "albumartist",
        "composer", "conductor", "orchestra", "genre", "year", "date", "comment",
        "track", "tracknumber", "tracktotal", "totaltracks",
        "disc", "discnumber", "disctotal", "totaldiscs",
        "label", "catalognumber"
    ]

    // MARK: - Reading

    /// 先頭ブロックヘッダと末尾 APEv2 タグのみを読み込む（音声データ本体は読み込まない）
    static func inspectAndExtract(from url: URL) -> WavPackFileInfo? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), fileSize >= 32 else { return nil }

        // 1. 先頭ブロック（通常はファイル先頭だが、念のため先頭 1 MB 内で "wvpk" を探す）
        try? handle.seek(toOffset: 0)
        guard let head = try? handle.read(upToCount: Int(min(fileSize, firstBlockSearchBytes))),
              let stream = parseFirstBlock(head) else {
            return nil
        }

        // 2. 末尾の APEv2 タグ
        let tag = locateAPETag(handle: handle, fileSize: fileSize)
        var metadata: ExtractedTrackMetadata? = nil
        var detectedSources: [String] = []
        var appliedSourceLabel: String? = nil
        if let tag {
            detectedSources.append(tag.version == 2000 ? "APEv2" : "APEv1")
            let parsed = makeMetadata(from: tag.items)
            if parsed.hasAnyTag {
                metadata = parsed
                let versionLabel = tag.version == 2000 ? "APEv2" : "APEv1"
                appliedSourceLabel = L10n.tr("\(versionLabel) タグ", "\(versionLabel) tag")
            }
        }

        let tagStart = tag?.startOffset ?? (fileSize - (hasID3v1(handle: handle, fileSize: fileSize) ? 128 : 0))

        return WavPackFileInfo(
            duration: stream.duration,
            sampleRate: stream.sampleRate,
            bitDepth: stream.bitDepth,
            channels: stream.channels,
            isDSD: stream.isDSD,
            isFloat: stream.isFloat,
            metadata: metadata,
            detectedSources: detectedSources,
            appliedSourceLabel: appliedSourceLabel,
            inPlaceInspection: WavPackInPlaceInspection(canUpdateInPlace: true, tagStartOffset: tagStart)
        )
    }

    // MARK: - Writing (In-Place Tail Update)

    /// WavPack ファイルの末尾 APEv2 タグをインプレースで更新する（音声ブロックには一切触れない）
    @discardableResult
    static func updateMetadata(at url: URL, metadata: ResolvedTrackMetadata?) throws -> WavPackMetadataUpdateResult {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()

        // 読み込み時と同じく、先頭 1 MB 内で最初の "wvpk" ブロックを探す（先頭に ID3v2 等が付いたファイルにも対応）
        try handle.seek(toOffset: 0)
        guard let head = try handle.read(upToCount: Int(min(fileSize, firstBlockSearchBytes))),
              let first = findFirstBlock(head) else {
            throw WavPackMetadataError.invalidFile(url.lastPathComponent)
        }
        let firstBlockEnd = UInt64(first.offset) + UInt64(first.header.blockSize)

        let existing = locateAPETag(handle: handle, fileSize: fileSize)
        let hasV1 = hasID3v1(handle: handle, fileSize: fileSize)
        var id3v1 = Data()
        if hasV1 {
            try handle.seek(toOffset: fileSize - 128)
            id3v1 = try handle.read(upToCount: 128) ?? Data()
        }
        let tagStart = existing?.startOffset ?? (fileSize - UInt64(id3v1.count))
        // 安全装置: 書き換え開始位置が先頭ブロックの内側を指す場合（タグ情報が壊れている等）は書き込まない
        guard tagStart >= firstBlockEnd else {
            throw WavPackMetadataError.invalidFile(url.lastPathComponent)
        }

        // 管理外の項目（カバーアート等）はそのまま残し、管理対象の項目を新しい値で置き換える
        let preserved = (existing?.items ?? []).filter { !managedKeys.contains($0.key.lowercased()) }
        var items: [APEItem] = []
        if let metadata, metadata.hasAnyTag {
            items = metadata.makeAPEv2Items().map { APEItem(key: $0.key, flags: 0, value: Data($0.value.utf8)) }
        }
        items.append(contentsOf: preserved)
        let newTag = buildTag(items: items)

        // タグ開始位置に新しいタグ（+ 既存の ID3v1）を書き込み、余分な末尾を切り詰める
        try handle.seek(toOffset: tagStart)
        var tail = newTag
        tail.append(id3v1)
        if !tail.isEmpty {
            try handle.write(contentsOf: tail)
        }
        try handle.truncate(atOffset: tagStart + UInt64(tail.count))
        try handle.synchronize()

        return WavPackMetadataUpdateResult(wroteTag: !newTag.isEmpty, preservedItemCount: preserved.count)
    }

    // MARK: - WavPack block header

    private struct StreamInfo {
        let sampleRate: Double?
        let bitDepth: Int?
        let channels: Int?
        let duration: TimeInterval?
        let isDSD: Bool
        let isFloat: Bool
    }

    private struct BlockHeader {
        let blockSize: Int // ckSize + 8
        let version: UInt16
        let totalSamples: Int64? // nil = 不明
        let blockSamples: UInt32
        let flags: UInt32
    }

    private static func parseBlockHeader(_ d: Data, at o: Int) -> BlockHeader? {
        guard o + 32 <= d.count,
              d[d.startIndex + o] == 0x77, d[d.startIndex + o + 1] == 0x76,
              d[d.startIndex + o + 2] == 0x70, d[d.startIndex + o + 3] == 0x6b else { // "wvpk"
            return nil
        }
        let ckSize = readUInt32LE(d, o + 4)
        let version = UInt16(d[d.startIndex + o + 8]) | UInt16(d[d.startIndex + o + 9]) << 8
        guard ckSize >= 24, ckSize & 1 == 0, version >= 0x402, version <= 0x410 else { return nil }
        let totalU8 = Int64(d[d.startIndex + o + 11])
        let totalLow = readUInt32LE(d, o + 12)
        let total: Int64? = totalLow == 0xffffffff
            ? nil
            : Int64(totalLow) + (totalU8 << 32) - totalU8
        return BlockHeader(
            blockSize: Int(ckSize) + 8,
            version: version,
            totalSamples: total,
            blockSamples: readUInt32LE(d, o + 20),
            flags: readUInt32LE(d, o + 24)
        )
    }

    /// 先頭ブロックを探索する範囲（libwavpack と同じく先頭 1 MB）
    private static let firstBlockSearchBytes: UInt64 = 1024 * 1024

    /// データ先頭から最初の有効な "wvpk" ブロックヘッダを探す
    private static func findFirstBlock(_ d: Data) -> (offset: Int, header: BlockHeader)? {
        var offset = 0
        while offset + 32 <= d.count {
            if let h = parseBlockHeader(d, at: offset) {
                return (offset, h)
            }
            offset += 1
        }
        return nil
    }

    private static func parseFirstBlock(_ d: Data) -> StreamInfo? {
        guard let (offset, header) = findFirstBlock(d) else { return nil }

        let flags = header.flags
        let isDSD = flags & dsdFlag != 0
        let isFloat = flags & floatData != 0
        var channels = flags & monoFlag != 0 ? 1 : 2
        var sampleRate: UInt32? = nil
        let srateIndex = Int((flags & srateMask) >> srateLSB)
        if srateIndex < standardSampleRates.count {
            sampleRate = standardSampleRates[srateIndex]
        }
        var dsdMultiplier: UInt32 = 1

        // サブブロックから ID_SAMPLE_RATE / ID_CHANNEL_INFO / ID_DSD_BLOCK を拾う
        let blockEnd = min(d.count, offset + header.blockSize)
        var p = offset + 32
        while p + 2 <= blockEnd {
            let rawID = d[d.startIndex + p]
            var size = Int(d[d.startIndex + p + 1]) << 1
            var headerLength = 2
            if rawID & 0x80 != 0 {
                guard p + 4 <= blockEnd else { break }
                size += Int(d[d.startIndex + p + 2]) << 9 + Int(d[d.startIndex + p + 3]) << 17
                headerLength = 4
            }
            let dataStart = p + headerLength
            let dataLength = size - (rawID & 0x40 != 0 ? 1 : 0)
            guard dataStart + size <= blockEnd, dataLength >= 0 else { break }

            switch rawID & 0x3f {
            case 0x27: // ID_SAMPLE_RATE
                if dataLength >= 3 {
                    var rate = UInt32(d[d.startIndex + dataStart])
                        | UInt32(d[d.startIndex + dataStart + 1]) << 8
                        | UInt32(d[d.startIndex + dataStart + 2]) << 16
                    if dataLength >= 4 {
                        rate |= UInt32(d[d.startIndex + dataStart + 3] & 0x7f) << 24
                    }
                    sampleRate = rate
                }
            case 0x0d: // ID_CHANNEL_INFO
                if dataLength >= 1 {
                    if dataLength >= 6 {
                        channels = Int(d[d.startIndex + dataStart]) + 1
                            + (Int(d[d.startIndex + dataStart + 2] & 0x0f) << 8)
                    } else {
                        channels = Int(d[d.startIndex + dataStart])
                    }
                }
            case 0x0e: // ID_DSD_BLOCK: 先頭バイトが dsd_power
                if dataLength >= 1 {
                    let power = d[d.startIndex + dataStart]
                    if power <= 31 { dsdMultiplier = 1 << UInt32(power) }
                }
            default:
                break
            }
            p = dataStart + size
        }

        var effectiveRate: Double? = nil
        var duration: TimeInterval? = nil
        if let sampleRate, sampleRate > 0 {
            let samplesPerSecond = Double(sampleRate) * Double(dsdMultiplier)
            // DSD は 1 サンプル = 8 ビット（1 バイト）なので、DSD レートはその 8 倍
            effectiveRate = isDSD ? samplesPerSecond * 8 : samplesPerSecond
            if let total = header.totalSamples {
                duration = Double(total) / samplesPerSecond
            }
        }

        let bitDepth: Int
        if isDSD {
            bitDepth = 1
        } else {
            let bytes = Int(flags & 0x3) + 1
            let shift = Int((flags & shiftMask) >> shiftLSB)
            bitDepth = isFloat ? 32 : bytes * 8 - shift
        }

        return StreamInfo(
            sampleRate: effectiveRate,
            bitDepth: bitDepth,
            channels: channels,
            duration: duration,
            isDSD: isDSD,
            isFloat: isFloat
        )
    }

    // MARK: - APE tag

    struct APEItem: Equatable, Sendable {
        let key: String
        let flags: UInt32
        let value: Data

        var isText: Bool { flags & WavPackMetadataCodec.itemTypeMask == 0 }
        var text: String? { isText ? String(data: value, encoding: .utf8) : nil }
    }

    private struct LocatedTag {
        let startOffset: UInt64
        let version: UInt32
        let items: [APEItem]
    }

    private static func hasID3v1(handle: FileHandle, fileSize: UInt64) -> Bool {
        guard fileSize >= 128 else { return false }
        guard (try? handle.seek(toOffset: fileSize - 128)) != nil,
              let tag = try? handle.read(upToCount: 3) else { return false }
        return tag == Data("TAG".utf8)
    }

    /// 末尾（ID3v1 があればその直前）の APE タグを探して解析する
    private static func locateAPETag(handle: FileHandle, fileSize: UInt64) -> LocatedTag? {
        var footerEnd = fileSize
        if hasID3v1(handle: handle, fileSize: fileSize) {
            footerEnd -= 128
        }
        guard footerEnd >= UInt64(apeFooterSize) else { return nil }
        guard (try? handle.seek(toOffset: footerEnd - UInt64(apeFooterSize))) != nil,
              let footer = try? handle.read(upToCount: apeFooterSize),
              footer.count == apeFooterSize,
              footer.prefix(8) == apePreamble else {
            return nil
        }
        let version = readUInt32LE(footer, 8)
        let tagSize = UInt64(readUInt32LE(footer, 12)) // 項目 + フッタ
        let itemCount = Int(readUInt32LE(footer, 16))
        let flags = readUInt32LE(footer, 20)
        guard tagSize >= UInt64(apeFooterSize), tagSize <= footerEnd, tagSize <= 64 * 1024 * 1024 else {
            return nil
        }
        let hasHeader = version >= 2000 && flags & flagContainsHeader != 0
        let itemsStart = footerEnd - tagSize
        var startOffset = itemsStart
        // フラグだけでなく、実際に "APETAGEX" ヘッダ（同じタグサイズ・ヘッダフラグ付き）があるときだけヘッダ分を含める。
        // 不正なフラグを信じると、ヘッダのない位置（音声ブロックの末尾）を削ってしまうため
        if hasHeader, itemsStart >= UInt64(apeFooterSize),
           (try? handle.seek(toOffset: itemsStart - UInt64(apeFooterSize))) != nil,
           let header = try? handle.read(upToCount: apeFooterSize),
           header.count == apeFooterSize,
           header.prefix(8) == apePreamble,
           readUInt32LE(header, 12) == UInt32(tagSize),
           readUInt32LE(header, 20) & flagIsHeader != 0 {
            startOffset = itemsStart - UInt64(apeFooterSize)
        }

        guard (try? handle.seek(toOffset: itemsStart)) != nil,
              let body = try? handle.read(upToCount: Int(tagSize) - apeFooterSize) else {
            return nil
        }

        var items: [APEItem] = []
        var p = 0
        for _ in 0..<itemCount {
            guard p + 8 < body.count else { break }
            let valueSize = Int(readUInt32LE(body, p))
            let itemFlags = readUInt32LE(body, p + 4)
            var keyEnd = p + 8
            while keyEnd < body.count && body[body.startIndex + keyEnd] != 0 { keyEnd += 1 }
            guard keyEnd < body.count, keyEnd + 1 + valueSize <= body.count else { break }
            let key = String(decoding: body[(body.startIndex + p + 8)..<(body.startIndex + keyEnd)], as: UTF8.self)
            let value = body.subdata(in: (body.startIndex + keyEnd + 1)..<(body.startIndex + keyEnd + 1 + valueSize))
            items.append(APEItem(key: key, flags: itemFlags, value: value))
            p = keyEnd + 1 + valueSize
        }
        return LocatedTag(startOffset: startOffset, version: version, items: items)
    }

    private static func makeMetadata(from items: [APEItem]) -> ExtractedTrackMetadata {
        var meta = ExtractedTrackMetadata()

        func pair(_ s: String) -> (Int?, Int?) {
            let parts = s.split(separator: "/", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            let first = parts.first.flatMap { Int($0) }
            let second = parts.count > 1 ? Int(parts[1]) : nil
            return (first, second)
        }

        for item in items {
            guard let raw = item.text else { continue }
            // APE の複数値は NUL 区切り。先頭の値を使う
            let text = raw.split(separator: "\0", omittingEmptySubsequences: true).first.map(String.init) ?? ""
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }

            switch item.key.lowercased() {
            case "title": meta.title = value
            case "artist": meta.artist = value
            case "album": meta.album = value
            case "album artist", "albumartist": meta.albumArtist = meta.albumArtist ?? value
            case "composer": meta.composer = value
            case "conductor": meta.conductor = value
            case "orchestra": meta.orchestra = value
            case "genre": meta.genre = value
            case "year", "date": meta.year = meta.year ?? value
            case "comment": meta.comment = value
            case "track", "tracknumber":
                let (n, t) = pair(value)
                meta.trackNumber = n ?? meta.trackNumber
                meta.trackTotal = t ?? meta.trackTotal
            case "tracktotal", "totaltracks":
                meta.trackTotal = meta.trackTotal ?? Int(value)
            case "disc", "discnumber":
                let (n, t) = pair(value)
                meta.discNumber = n ?? meta.discNumber
                meta.discTotal = t ?? meta.discTotal
            case "disctotal", "totaldiscs":
                meta.discTotal = meta.discTotal ?? Int(value)
            case "label": meta.label = value
            case "catalognumber": meta.catalogNumber = value
            default:
                break
            }
        }
        return meta
    }

    /// APEv2 タグ（ヘッダ + 項目 + フッタ）を組み立てる。項目がなければ空データ
    static func buildTag(items: [APEItem]) -> Data {
        var body = Data()
        for item in items {
            appendUInt32(UInt32(item.value.count), to: &body)
            appendUInt32(item.flags, to: &body)
            body.append(Data(item.key.utf8))
            body.append(0)
            body.append(item.value)
        }
        guard !items.isEmpty else { return Data() }

        let tagSize = UInt32(body.count + apeFooterSize)
        var tag = Data()
        appendAPEHeader(to: &tag, tagSize: tagSize, count: UInt32(items.count), isHeader: true)
        tag.append(body)
        appendAPEHeader(to: &tag, tagSize: tagSize, count: UInt32(items.count), isHeader: false)
        return tag
    }

    private static func appendAPEHeader(to data: inout Data, tagSize: UInt32, count: UInt32, isHeader: Bool) {
        data.append(apePreamble)
        appendUInt32(2000, to: &data)
        appendUInt32(tagSize, to: &data)
        appendUInt32(count, to: &data)
        appendUInt32(flagContainsHeader | (isHeader ? flagIsHeader : 0), to: &data)
        data.append(Data(count: 8))
    }

    // MARK: - Helpers

    private static func readUInt32LE(_ d: Data, _ o: Int) -> UInt32 {
        let s = d.startIndex + o
        return UInt32(d[s]) | UInt32(d[s + 1]) << 8 | UInt32(d[s + 2]) << 16 | UInt32(d[s + 3]) << 24
    }

    private static func appendUInt32(_ v: UInt32, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}

extension ResolvedTrackMetadata {
    /// APEv2 タグ項目（foobar2000 / Mp3tag 等で一般的なキー名）
    func makeAPEv2Items() -> [(key: String, value: String)] {
        var items: [(key: String, value: String)] = []

        func append(_ key: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            items.append((key: key, value: value))
        }

        append("Title", title)
        append("Artist", artist)
        append("Album", album)
        append("Album Artist", albumArtist)
        append("Composer", composer)
        append("Conductor", conductor)
        append("Orchestra", orchestra)
        append("Genre", genre)
        append("Year", year)
        append("Comment", comment)
        if let trackNumber {
            if let trackTotal, trackTotal > 0 {
                append("Track", "\(trackNumber)/\(trackTotal)")
            } else {
                append("Track", String(trackNumber))
            }
        }
        if let discNumber {
            if let discTotal, discTotal > 0 {
                append("Disc", "\(discNumber)/\(discTotal)")
            } else {
                append("Disc", String(discNumber))
            }
        }
        append("Label", label)
        append("CatalogNumber", catalogNumber)
        return items
    }
}
