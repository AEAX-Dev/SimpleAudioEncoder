//
//  DSFMetadataCodec.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// DSF ファイルの解析結果（ストリーム情報・メタデータ・インプレース更新可否）
struct DSFFileInfo: Equatable, Sendable {
    let duration: TimeInterval?
    let sampleRate: Double?
    let bitDepth: Int?
    let metadata: ExtractedTrackMetadata?
    let detectedSources: [String]
    let appliedSourceLabel: String?
    let inPlaceInspection: DSFInPlaceInspection
}

/// DSF の末尾インプレース更新可否の検査結果
struct DSFInPlaceInspection: Equatable, Sendable {
    let canUpdateInPlace: Bool
    let dataChunkEndOffset: UInt64
    let dsdChunkSize: UInt64
    
    static let unsupported = DSFInPlaceInspection(
        canUpdateInPlace: false,
        dataChunkEndOffset: 0,
        dsdChunkSize: 0
    )
}

/// DSF メタデータ更新結果
struct DSFMetadataUpdateResult: Sendable {
    let wroteID3Tag: Bool
    let id3Version: ID3TagVersion
}

enum DSFMetadataError: LocalizedError {
    case invalidHeader(String)
    case writeFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .invalidHeader(let fileName):
            return L10n.tr(
                "有効な DSF ファイルではありません: \(fileName)",
                "Not a valid DSF file: \(fileName)"
            )
        case .writeFailed(let detail):
            return L10n.tr(
                "DSF メタデータの書き込みに失敗しました: \(detail)",
                "Failed to write DSF metadata: \(detail)"
            )
        }
    }
}

/// DSF (DSD Stream File) のヘッダ解析および末尾 ID3v2 メタデータの高速インプレース読み書きを行うコーデック
struct DSFMetadataCodec: AudioMetadataCodec {
    let format: AudioSourceFormat = .dsf
    
    // MARK: - AudioMetadataCodec
    
    func tagFormatDisplayName(options: MetadataWriteOptions) -> String {
        options.id3Version.rawValue
    }
    
    func loadFile(from url: URL) async -> CodecFileLoadResult {
        guard let dsfInfo = Self.inspectAndExtract(from: url) else {
            return .unmatchedFormat(reason: L10n.tr(
                "有効な DSF ファイルではありません",
                "Not a valid DSF file"
            ))
        }
        return .loaded(LoadedAudioFile(
            url: url,
            format: format,
            duration: dsfInfo.duration,
            sampleRate: dsfInfo.sampleRate,
            bitDepth: dsfInfo.bitDepth,
            metadata: dsfInfo.metadata,
            detectedMetadataSources: dsfInfo.detectedSources,
            appliedMetadataSource: dsfInfo.appliedSourceLabel,
            inPlaceInfo: MetadataInPlaceInfo(dsfInfo.inPlaceInspection)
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
        info.inspection(as: DSFInPlaceInspection.self)?.canUpdateInPlace ?? false
    }
    
    func applyMetadata(
        _ metadata: ResolvedTrackMetadata?,
        to url: URL,
        options: MetadataWriteOptions
    ) throws -> AudioMetadataApplyResult {
        let result = try Self.updateMetadata(at: url, metadata: metadata, version: options.id3Version)
        return AudioMetadataApplyResult(
            format: format,
            tagKind: .id3(result.id3Version),
            wroteTag: result.wroteID3Tag,
            usedInPlaceUpdate: true
        )
    }
    
    // MARK: - Reading
    
    /// DSF ファイルのヘッダと末尾 ID3v2 タグのみを読み込む（DSD 音声データ本体は読み込まない）
    static func inspectAndExtract(from url: URL) -> DSFFileInfo? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        
        guard let actualFileSize = try? handle.seekToEnd(), actualFileSize >= 92 else {
            return nil
        }
        try? handle.seek(toOffset: 0)
        
        // 1. DSD チャンク (先頭 28 バイト)
        guard let dsdChunk = try? handle.read(upToCount: 28), dsdChunk.count == 28 else {
            return nil
        }
        let dsdID = String(data: dsdChunk.subdata(in: 0..<4), encoding: .ascii)
        let dsdChunkSize = readUInt64LE(from: dsdChunk, at: 4)
        let metadataOffset = readUInt64LE(from: dsdChunk, at: 20)
        guard dsdID == "DSD ", dsdChunkSize >= 28, dsdChunkSize + 52 <= actualFileSize else {
            return nil
        }
        
        // 2. fmt チャンク (52 バイト)
        try? handle.seek(toOffset: dsdChunkSize)
        guard let fmtChunk = try? handle.read(upToCount: 52), fmtChunk.count == 52 else {
            return nil
        }
        let fmtID = String(data: fmtChunk.subdata(in: 0..<4), encoding: .ascii)
        let fmtChunkSize = readUInt64LE(from: fmtChunk, at: 4)
        guard fmtID == "fmt ", fmtChunkSize >= 52 else {
            return nil
        }
        
        let samplingFreq = readUInt32LE(from: fmtChunk, at: 28)
        let bitsPerSample = readUInt32LE(from: fmtChunk, at: 32)
        let sampleCount = readUInt64LE(from: fmtChunk, at: 36)
        
        let sampleRate: Double? = samplingFreq > 0 ? Double(samplingFreq) : nil
        let bitDepth: Int? = bitsPerSample > 0 ? Int(bitsPerSample) : 1
        let duration: TimeInterval? = (samplingFreq > 0) ? (Double(sampleCount) / Double(samplingFreq)) : nil
        
        // 3. data チャンクヘッダ (12 バイト: "data" + 8B size)
        let dataChunkStart = dsdChunkSize + fmtChunkSize
        guard dataChunkStart + 12 <= actualFileSize else {
            return nil
        }
        try? handle.seek(toOffset: dataChunkStart)
        guard let dataHeader = try? handle.read(upToCount: 12), dataHeader.count == 12 else {
            return nil
        }
        let dataID = String(data: dataHeader.subdata(in: 0..<4), encoding: .ascii)
        let dataChunkSize = readUInt64LE(from: dataHeader, at: 4)
        guard dataID == "data", dataChunkSize >= 12 else {
            return nil
        }
        
        let dataChunkEndOffset = dataChunkStart + dataChunkSize
        guard dataChunkEndOffset <= actualFileSize else {
            return nil
        }
        
        // data チャンク末尾とタグの間に余白があっても、書き込み時はデータ直後にタグを置き直して余白を切り捨てるため更新可能
        let canUpdateInPlace = (metadataOffset == 0 || metadataOffset >= dataChunkEndOffset)
        let inspection = DSFInPlaceInspection(
            canUpdateInPlace: canUpdateInPlace,
            dataChunkEndOffset: dataChunkEndOffset,
            dsdChunkSize: dsdChunkSize
        )
        
        // 4. 末尾の ID3v2 メタデータを読み込む
        var metadata: ExtractedTrackMetadata? = nil
        var detectedSources: [String] = []
        var appliedSourceLabel: String? = nil
        
        if metadataOffset >= dataChunkEndOffset, metadataOffset < actualFileSize {
            let tagLength = actualFileSize - metadataOffset
            if tagLength >= 10 && tagLength <= 32 * 1024 * 1024 {
                try? handle.seek(toOffset: metadataOffset)
                if let tagData = try? handle.read(upToCount: Int(tagLength)), tagData.count == Int(tagLength) {
                    let versionLabel = ID3v2TagCodec.detectID3VersionLabel(tagData) ?? "ID3v2"
                    detectedSources.append(versionLabel)
                    if let parsed = ID3v2TagCodec.parseID3v2Tag(tagData), parsed.hasAnyTag {
                        metadata = parsed
                        appliedSourceLabel = L10n.tr("\(versionLabel) タグ", "\(versionLabel) tag")
                    }
                }
            }
        }
        
        return DSFFileInfo(
            duration: duration,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            metadata: metadata,
            detectedSources: detectedSources,
            appliedSourceLabel: appliedSourceLabel,
            inPlaceInspection: inspection
        )
    }
    
    // MARK: - Writing (In-Place Tail Update)
    
    /// DSF ファイルの末尾 ID3v2 メタデータをインプレースで更新する（DSD 音声データ本体には一切触れない）
    @discardableResult
    static func updateMetadata(
        at url: URL,
        metadata: ResolvedTrackMetadata?,
        version: ID3TagVersion = .v2_3
    ) throws -> DSFMetadataUpdateResult {
        guard let info = inspectAndExtract(from: url), info.inPlaceInspection.canUpdateInPlace else {
            throw DSFMetadataError.invalidHeader(url.lastPathComponent)
        }
        
        let dataChunkEndOffset = info.inPlaceInspection.dataChunkEndOffset
        let id3Data: Data
        if let metadata, metadata.hasAnyTag {
            id3Data = ID3v2TagCodec.buildID3v2Tag(metadata: metadata, version: version)
        } else {
            id3Data = Data()
        }
        let wroteID3Tag = !id3Data.isEmpty
        
        let newTotalFileSize = dataChunkEndOffset + UInt64(id3Data.count)
        let newMetadataOffset: UInt64 = wroteID3Tag ? dataChunkEndOffset : 0
        
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        
        // 1. data チャンク直後に新しい ID3v2 タグを書き込み、余分な末尾を切り詰める
        try handle.seek(toOffset: dataChunkEndOffset)
        if wroteID3Tag {
            try handle.write(contentsOf: id3Data)
        }
        try handle.truncate(atOffset: newTotalFileSize)
        
        // 2. DSD チャンクの totalFileSize (offset 12..19) と metadataOffset (offset 20..27) を更新
        var headerPatch = Data(capacity: 16)
        appendUInt64LE(newTotalFileSize, to: &headerPatch)
        appendUInt64LE(newMetadataOffset, to: &headerPatch)
        try handle.seek(toOffset: 12)
        try handle.write(contentsOf: headerPatch)
        try handle.synchronize()
        
        return DSFMetadataUpdateResult(wroteID3Tag: wroteID3Tag, id3Version: version)
    }
    
    // MARK: - Helpers
    
    private static func readUInt32LE(from data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
    
    private static func readUInt64LE(from data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(from: data, at: offset))
        let hi = UInt64(readUInt32LE(from: data, at: offset + 4))
        return lo | (hi << 32)
    }
    
    private static func appendUInt64LE(_ value: UInt64, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
