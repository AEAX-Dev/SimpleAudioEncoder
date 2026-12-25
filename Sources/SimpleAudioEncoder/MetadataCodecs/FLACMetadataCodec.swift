//
//  FLACMetadataCodec.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// FLAC のインプレース更新可否を事前判定するための検査結果
struct FLACInPlaceInspection: Equatable, Sendable {
    /// 既存 VORBIS_COMMENT + PADDING ブロックの合計バイト数
    let availableCommentBytes: Int
    /// 更新時に保持する既存の vendor 文字列（必要サイズの計算に使う）
    let vendor: String?
}

/// FLAC メタデータ更新結果
struct FLACMetadataUpdateResult: Sendable {
    let usedInPlaceUpdate: Bool
    /// 書き込み後の VORBIS_COMMENT の vendor 文字列（タグを削除した場合は nil）
    let vendor: String?
}

enum FLACMetadataError: LocalizedError {
    case writeFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .writeFailed(let detail):
            return L10n.tr(
                "FLAC メタデータの書き込みに失敗しました: \(detail)",
                "Failed to write FLAC metadata: \(detail)"
            )
        }
    }
}

/// FLAC の STREAMINFO 解析と VORBIS_COMMENT / PADDING ブロックの読み書きを行うコーデック
struct FLACMetadataCodec: AudioMetadataCodec {
    let format: AudioSourceFormat = .flac
    let supportsLabelAndCatalogNumber = true
    
    // MARK: - AudioMetadataCodec
    
    func tagFormatDisplayName(options: MetadataWriteOptions) -> String {
        "Vorbis Comment"
    }
    
    func loadFile(from url: URL) async -> CodecFileLoadResult {
        let flacInfo = Self.extractFLACInfo(from: url)
        let duration = await Self.extractDuration(from: url)
        return .loaded(LoadedAudioFile(
            url: url,
            format: format,
            duration: duration,
            sampleRate: flacInfo.sampleRate,
            bitDepth: flacInfo.bitDepth,
            metadata: flacInfo.metadata,
            detectedMetadataSources: flacInfo.metadata != nil ? ["VORBIS_COMMENT"] : [],
            appliedMetadataSource: flacInfo.metadata != nil
                ? L10n.tr("VORBIS_COMMENT ブロック", "VORBIS_COMMENT block")
                : nil,
            inPlaceInfo: MetadataInPlaceInfo(FLACInPlaceInspection(
                availableCommentBytes: flacInfo.availableCommentBytes,
                vendor: flacInfo.vendor
            )),
            isFLACForAudio: Self.isFLACForAudioVendor(flacInfo.vendor)
        ))
    }
    
    func inspectInPlace(at url: URL) -> MetadataInPlaceInfo {
        let info = Self.extractFLACInfo(from: url)
        return MetadataInPlaceInfo(FLACInPlaceInspection(
            availableCommentBytes: info.availableCommentBytes,
            vendor: info.vendor
        ))
    }
    
    func canUpdateInPlace(
        _ info: MetadataInPlaceInfo,
        metadata: ResolvedTrackMetadata?,
        options: MetadataWriteOptions
    ) -> Bool {
        guard let inspection = info.inspection(as: FLACInPlaceInspection.self) else { return false }
        return Self.canUpdateVorbisCommentInPlace(
            availableRegionBytes: inspection.availableCommentBytes,
            comments: Self.makeVorbisComments(from: metadata),
            vendor: inspection.vendor
        )
    }
    
    func applyMetadata(
        _ metadata: ResolvedTrackMetadata?,
        to url: URL,
        options: MetadataWriteOptions
    ) throws -> AudioMetadataApplyResult {
        let comments = Self.makeVorbisComments(from: metadata)
        let result = try Self.updateVorbisComment(in: url, comments: comments)
        return AudioMetadataApplyResult(
            format: format,
            tagKind: .vorbisComment,
            wroteTag: !comments.isEmpty,
            usedInPlaceUpdate: result.usedInPlaceUpdate,
            isFLACForAudio: Self.isFLACForAudioVendor(result.vendor)
        )
    }
    
    /// VORBIS_COMMENT の vendor から FLAC for Audio 出力と判別する（SimpleDiscToFileEx も同じ扱いにする）
    private static func isFLACForAudioVendor(_ vendor: String?) -> Bool {
        vendor == "SimpleAudioEncoderEx" || vendor == "SimpleDiscToFileEx"
    }
    
    /// FLAC (Vorbis Comment) 埋め込み用のキー・値ペア配列を生成する
    static func makeVorbisComments(from metadata: ResolvedTrackMetadata?) -> [(key: String, value: String)] {
        guard let metadata, metadata.hasAnyTag else { return [] }
        var comments: [(key: String, value: String)] = []
        
        func append(_ key: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            comments.append((key: key, value: value))
        }
        
        append("TITLE", metadata.title)
        append("ARTIST", metadata.artist)
        append("ALBUM", metadata.album)
        append("ALBUMARTIST", metadata.albumArtist)
        append("COMPOSER", metadata.composer)
        append("CONDUCTOR", metadata.conductor)
        append("ORCHESTRA", metadata.orchestra)
        append("GENRE", metadata.genre)
        append("DATE", metadata.year)
        append("COMMENT", metadata.comment)
        if let trackNumber = metadata.trackNumber {
            append("TRACKNUMBER", String(trackNumber))
        }
        if let trackTotal = metadata.trackTotal, trackTotal > 0 {
            append("TRACKTOTAL", String(trackTotal))
        }
        if let discNumber = metadata.discNumber {
            append("DISCNUMBER", String(discNumber))
            if let discTotal = metadata.discTotal {
                append("DISCTOTAL", String(discTotal))
            }
        }
        append("LABEL", metadata.label)
        append("CATALOGNUMBER", metadata.catalogNumber)
        
        return comments
    }
    
    // MARK: - Reading
    
    /// FLAC の STREAMINFO・VORBIS_COMMENT・PADDING メタデータブロックを解析してストリーム情報・メタデータ・空き領域サイズ・vendor を読み取る
    private static func extractFLACInfo(from url: URL) -> (sampleRate: Double?, bitDepth: Int?, metadata: ExtractedTrackMetadata?, availableCommentBytes: Int, vendor: String?) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return (nil, nil, nil, 0, nil)
        }
        defer {
            try? handle.close()
        }
        
        guard let magicData = try? handle.read(upToCount: 4),
              magicData.count == 4,
              Array(magicData) == [0x66, 0x4C, 0x61, 0x43] else { // "fLaC"
            return (nil, nil, nil, 0, nil)
        }
        
        var sampleRate: Double? = nil
        var bitDepth: Int? = nil
        var metadata: ExtractedTrackMetadata? = nil
        var availableCommentBytes = 0
        var vendor: String? = nil
        
        var isLast = false
        while !isLast {
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else {
                break
            }
            let headerByte = header[0]
            isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            
            if blockType == 0, length >= 18 { // STREAMINFO
                guard let payload = try? handle.read(upToCount: length), payload.count == length else {
                    break
                }
                let sr = (UInt32(payload[10]) << 12) | (UInt32(payload[11]) << 4) | (UInt32(payload[12]) >> 4)
                let bps = (((Int(payload[12]) & 0x01) << 4) | (Int(payload[13]) >> 4)) + 1
                if sr > 0 { sampleRate = Double(sr) }
                if bps > 0 { bitDepth = bps }
            } else if blockType == 4 { // VORBIS_COMMENT
                availableCommentBytes += 4 + length
                guard let payload = try? handle.read(upToCount: length), payload.count == length else {
                    break
                }
                if vendor == nil {
                    vendor = parseVorbisCommentVendor(from: payload)
                }
                metadata = parseVorbisComment(payload)
            } else if blockType == 1 { // PADDING
                availableCommentBytes += 4 + length
                guard let currentOffset = try? handle.offset() else { break }
                do {
                    try handle.seek(toOffset: currentOffset + UInt64(length))
                } catch {
                    break
                }
            } else {
                guard let currentOffset = try? handle.offset() else { break }
                do {
                    try handle.seek(toOffset: currentOffset + UInt64(length))
                } catch {
                    break
                }
            }
        }
        
        return (sampleRate, bitDepth, metadata, availableCommentBytes, vendor)
    }
    
    private static func parseVorbisComment(_ data: Data) -> ExtractedTrackMetadata? {
        var offset = 0
        
        func readUInt32LE() -> UInt32? {
            guard offset + 4 <= data.count else { return nil }
            let b0 = UInt32(data[offset])
            let b1 = UInt32(data[offset + 1]) << 8
            let b2 = UInt32(data[offset + 2]) << 16
            let b3 = UInt32(data[offset + 3]) << 24
            offset += 4
            return b0 | b1 | b2 | b3
        }
        
        // Vendor string をスキップ
        guard let vendorLength = readUInt32LE(),
              offset + Int(vendorLength) <= data.count else {
            return nil
        }
        offset += Int(vendorLength)
        
        guard let commentCount = readUInt32LE() else {
            return nil
        }
        
        var meta = ExtractedTrackMetadata()
        var foundLabelKey = false
        
        for _ in 0..<commentCount {
            guard let entryLength = readUInt32LE(),
                  offset + Int(entryLength) <= data.count else {
                break
            }
            let entryData = data.subdata(in: offset..<(offset + Int(entryLength)))
            offset += Int(entryLength)
            
            guard let entry = String(data: entryData, encoding: .utf8),
                  let eqIndex = entry.firstIndex(of: "=") else {
                continue
            }
            
            let key = String(entry[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let rawValue = String(entry[entry.index(after: eqIndex)...])
            guard let value = nonEmpty(rawValue) else { continue }
            
            switch key {
            case "TITLE":
                meta.title = value
            case "ARTIST":
                meta.artist = value
            case "ALBUM":
                meta.album = value
            case "ALBUMARTIST", "ALBUM ARTIST":
                meta.albumArtist = value
            case "COMPOSER":
                meta.composer = value
            case "CONDUCTOR":
                meta.conductor = value
            case "ORCHESTRA":
                meta.orchestra = value
            case "GENRE":
                meta.genre = value
            case "DATE", "YEAR":
                if meta.year == nil || key == "DATE" {
                    meta.year = value
                }
            case "COMMENT", "DESCRIPTION":
                if meta.comment == nil || key == "COMMENT" {
                    meta.comment = value
                }
            case "TRACKNUMBER":
                let parts = value.split(separator: "/")
                if let first = parts.first.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), first > 0 {
                    meta.trackNumber = first
                }
                if parts.count >= 2,
                   let second = Int(parts[1].trimmingCharacters(in: .whitespaces)), second > 0 {
                    meta.trackTotal = second
                }
            case "TRACKTOTAL", "TOTALTRACKS":
                if let parsed = parseLeadingInt(value) {
                    meta.trackTotal = parsed
                }
            case "DISCNUMBER":
                let parts = value.split(separator: "/")
                if let first = parts.first.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), first > 0 {
                    meta.discNumber = first
                }
                if parts.count >= 2,
                   let second = Int(parts[1].trimmingCharacters(in: .whitespaces)), second > 0 {
                    meta.discTotal = second
                }
            case "DISCTOTAL", "TOTALDISCS":
                if let parsed = parseLeadingInt(value) {
                    meta.discTotal = parsed
                }
            case "LABEL":
                // 同じキーが複数ある場合は最初の値を使う（ORGANIZATION より LABEL を優先）
                if !foundLabelKey {
                    meta.label = value
                    foundLabelKey = true
                }
            case "ORGANIZATION":
                if !foundLabelKey && meta.label == nil {
                    meta.label = value
                }
            case "CATALOGNUMBER":
                if meta.catalogNumber == nil {
                    meta.catalogNumber = value
                }
            default:
                break
            }
        }
        
        return meta.hasAnyTag ? meta : nil
    }
    
    // MARK: - Writing
    
    /// 新規エンコード / 再構成時に確保するデフォルトの PADDING サイズ（2 KB）
    static let defaultPaddingSize: Int = 2048
    
    /// VORBIS_COMMENT ブロックのペイロードを構築する
    static func makeVorbisCommentPayload(
        comments: [(key: String, value: String)],
        vendor: String = "SimpleAudioEncoder"
    ) -> Data {
        func appendUInt32LE(_ value: UInt32, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        
        var payload = Data()
        let vendorData = Data(vendor.utf8)
        appendUInt32LE(UInt32(vendorData.count), to: &payload)
        payload.append(vendorData)
        appendUInt32LE(UInt32(comments.count), to: &payload)
        for (key, value) in comments {
            let entryData = Data("\(key)=\(value)".utf8)
            appendUInt32LE(UInt32(entryData.count), to: &payload)
            payload.append(entryData)
        }
        return payload
    }
    
    /// VORBIS_COMMENT ペイロードから vendor 文字列を読み取る（空または不正な場合は nil）
    static func parseVorbisCommentVendor(from payload: Data) -> String? {
        guard payload.count >= 4 else { return nil }
        let vendorLength = Int(
            UInt32(payload[payload.startIndex])
            | (UInt32(payload[payload.startIndex + 1]) << 8)
            | (UInt32(payload[payload.startIndex + 2]) << 16)
            | (UInt32(payload[payload.startIndex + 3]) << 24)
        )
        guard vendorLength > 0, 4 + vendorLength <= payload.count else { return nil }
        let start = payload.startIndex + 4
        let end = start + vendorLength
        guard let vendor = String(data: payload[start..<end], encoding: .utf8),
              !vendor.isEmpty else {
            return nil
        }
        return vendor
    }
    
    /// 指定された空き領域（既存 VORBIS_COMMENT + PADDING の合計バイト数）に対して、
    /// ファイル再構成なしでインプレース更新できるか判定する
    static func canUpdateVorbisCommentInPlace(
        availableRegionBytes: Int,
        comments: [(key: String, value: String)],
        vendor: String? = nil
    ) -> Bool {
        let neededBytes: Int
        if comments.isEmpty {
            neededBytes = 0
        } else {
            let effectiveVendor = (vendor?.isEmpty == false) ? vendor! : "SimpleAudioEncoder"
            let payload = makeVorbisCommentPayload(comments: comments, vendor: effectiveVendor)
            guard payload.count <= 0xFFFFFF else { return false }
            neededBytes = 4 + payload.count
        }
        let remaining = availableRegionBytes - neededBytes
        return remaining == 0 || remaining >= 4
    }
    
    /// FLAC ファイルの VORBIS_COMMENT メタデータブロックを更新（または空なら削除）する。
    /// 既存の VORBIS_COMMENT + PADDING 領域内に収まる場合は音声フレームに触れず先頭領域のみインプレース更新し、
    /// 収まらない場合のみローカル一時ファイルへストリーミング再構成してから置換する。
    /// `vendor` が `nil` の場合は既存 VORBIS_COMMENT の vendor 文字列を保持し、存在しない場合は `"SimpleAudioEncoder"` を使用する。
    /// - Returns: インプレース更新で行ったか（ファイル全体を再構成した場合は `false`）と、書き込み後の vendor 文字列
    @discardableResult
    static func updateVorbisComment(
        in flacURL: URL,
        comments: [(key: String, value: String)],
        vendor: String? = nil,
        ensurePadding: Int = defaultPaddingSize
    ) throws -> FLACMetadataUpdateResult {
        let flacMagic: [UInt8] = [0x66, 0x4C, 0x61, 0x43] // "fLaC"
        
        let readHandle = try FileHandle(forReadingFrom: flacURL)
        defer { try? readHandle.close() }
        
        guard let magicData = try readHandle.read(upToCount: 4),
              magicData.count == 4,
              Array(magicData) == flacMagic else {
            throw FLACMetadataError.writeFailed(flacURL.lastPathComponent)
        }
        
        // 先頭メタデータブロック群のみを走査（音声フレームは読み込まない）
        var otherBlocks: [(type: UInt8, payload: Data)] = []
        var availableRegionBytes = 0
        var firstTagInsertIndex: Int? = nil
        var existingVendor: String? = nil
        var isLast = false
        while !isLast {
            guard let header = try readHandle.read(upToCount: 4), header.count == 4 else {
                throw FLACMetadataError.writeFailed(flacURL.lastPathComponent)
            }
            let headerByte = header[0]
            isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let length = (Int(header[1]) << 16)
                | (Int(header[2]) << 8)
                | Int(header[3])
            
            if blockType == 4 || blockType == 1 { // VORBIS_COMMENT or PADDING
                if firstTagInsertIndex == nil {
                    firstTagInsertIndex = otherBlocks.count
                }
                availableRegionBytes += 4 + length
                let blockStartOffset = try readHandle.offset()
                if blockType == 4, vendor == nil, existingVendor == nil, length >= 4 {
                    if let vendorLenData = try readHandle.read(upToCount: 4), vendorLenData.count == 4 {
                        let vendorLength = Int(
                            UInt32(vendorLenData[0])
                            | (UInt32(vendorLenData[1]) << 8)
                            | (UInt32(vendorLenData[2]) << 16)
                            | (UInt32(vendorLenData[3]) << 24)
                        )
                        if vendorLength > 0, 4 + vendorLength <= length,
                           let vendorBytes = try readHandle.read(upToCount: vendorLength),
                           vendorBytes.count == vendorLength,
                           let parsed = String(data: vendorBytes, encoding: .utf8),
                           !parsed.isEmpty {
                            existingVendor = parsed
                        }
                    }
                }
                try readHandle.seek(toOffset: blockStartOffset + UInt64(length))
            } else {
                let payload: Data
                if length > 0 {
                    guard let data = try readHandle.read(upToCount: length), data.count == length else {
                        throw FLACMetadataError.writeFailed(flacURL.lastPathComponent)
                    }
                    payload = data
                } else {
                    payload = Data()
                }
                otherBlocks.append((type: blockType, payload: payload))
            }
        }
        let audioFramesOffset = try readHandle.offset()
        
        let vorbisPayload: Data?
        let writtenVendor: String?
        if comments.isEmpty {
            vorbisPayload = nil
            writtenVendor = nil
        } else {
            let effectiveVendor = vendor ?? existingVendor ?? "SimpleAudioEncoder"
            let payload = makeVorbisCommentPayload(comments: comments, vendor: effectiveVendor)
            guard payload.count <= 0xFFFFFF else {
                throw FLACMetadataError.writeFailed(flacURL.lastPathComponent)
            }
            vorbisPayload = payload
            writtenVendor = effectiveVendor
        }
        
        let neededBytes = vorbisPayload.map { 4 + $0.count } ?? 0
        let remaining = availableRegionBytes - neededBytes
        let canInPlace = (remaining == 0 || remaining >= 4)
        
        func serializeBlocks(_ blocks: [(type: UInt8, payload: Data)]) -> Data {
            var data = Data()
            for (index, block) in blocks.enumerated() {
                let isLastBlock = (index == blocks.count - 1)
                let headerByte: UInt8 = (isLastBlock ? 0x80 : 0x00) | (block.type & 0x7F)
                let len = block.payload.count
                data.append(headerByte)
                data.append(UInt8((len >> 16) & 0xFF))
                data.append(UInt8((len >> 8) & 0xFF))
                data.append(UInt8(len & 0xFF))
                data.append(block.payload)
            }
            return data
        }
        
        if canInPlace {
            var tagBlocks: [(type: UInt8, payload: Data)] = []
            if let vorbisPayload {
                tagBlocks.append((type: 4, payload: vorbisPayload))
            }
            if remaining >= 4 {
                tagBlocks.append((type: 1, payload: Data(count: remaining - 4)))
            }
            var blocks = otherBlocks
            let insertAt = min(firstTagInsertIndex ?? blocks.count, blocks.count)
            blocks.insert(contentsOf: tagBlocks, at: insertAt)
            let metadataBytes = serializeBlocks(blocks)
            guard UInt64(4 + metadataBytes.count) == audioFramesOffset else {
                throw FLACMetadataError.writeFailed(flacURL.lastPathComponent)
            }
            
            // 元のメタデータ領域を読み取り、実際にバイトが異なる最小範囲だけを上書きする
            try readHandle.seek(toOffset: 4)
            guard let originalMetadataBytes = try readHandle.read(upToCount: metadataBytes.count),
                  originalMetadataBytes.count == metadataBytes.count else {
                throw FLACMetadataError.writeFailed(flacURL.lastPathComponent)
            }
            
            try? readHandle.close()
            let writeHandle = try FileHandle(forUpdating: flacURL)
            defer { try? writeHandle.close() }
            try FileIOUtilities.writeChangedRange(
                to: writeHandle,
                baseOffset: 4,
                original: originalMetadataBytes,
                updated: metadataBytes
            )
            return FLACMetadataUpdateResult(usedInPlaceUpdate: true, vendor: writtenVendor)
        }
        
        // 再構成が必要な場合: ローカル一時ファイルへストリーミング書き出ししてから安全に置換
        var blocks = otherBlocks
        if let vorbisPayload {
            blocks.append((type: 4, payload: vorbisPayload))
        }
        if ensurePadding > 0 {
            blocks.append((type: 1, payload: Data(count: ensurePadding)))
        }
        
        let fileManager = FileManager.default
        let localTempURL = fileManager.temporaryDirectory
            .appendingPathComponent("simpleaudioencoder_\(UUID().uuidString).flac")
        defer { try? fileManager.removeItem(at: localTempURL) }
        
        guard fileManager.createFile(atPath: localTempURL.path, contents: nil) else {
            throw FLACMetadataError.writeFailed(flacURL.lastPathComponent)
        }
        let outHandle = try FileHandle(forWritingTo: localTempURL)
        do {
            try outHandle.write(contentsOf: Data(flacMagic))
            try outHandle.write(contentsOf: serializeBlocks(blocks))
            
            // 音声フレーム部分を 1 MB チャンクでストリーミングコピー
            try readHandle.seek(toOffset: audioFramesOffset)
            let chunkSize = 1024 * 1024
            while true {
                guard let chunk = try readHandle.read(upToCount: chunkSize), !chunk.isEmpty else {
                    break
                }
                try outHandle.write(contentsOf: chunk)
            }
            try outHandle.synchronize()
            try outHandle.close()
        } catch {
            try? outHandle.close()
            throw error
        }
        try? readHandle.close()
        
        try FileIOUtilities.replaceFileSafely(at: flacURL, withLocalFileAt: localTempURL)
        return FLACMetadataUpdateResult(usedInPlaceUpdate: false, vendor: writtenVendor)
    }
}
