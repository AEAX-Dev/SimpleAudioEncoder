//
//  WAVMetadataCodec.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import AVFoundation
import AudioToolbox

/// WAV から読み込んだメタデータの採用元
enum WAVMetadataSource: Equatable, Sendable {
    case id3(chunkID: String, versionLabel: String)
    case listInfo
    
    var displayName: String {
        switch self {
        case .id3(let chunkID, let versionLabel):
            return L10n.tr("\(chunkID) チャンク (\(versionLabel))", "\(chunkID) chunk (\(versionLabel))")
        case .listInfo:
            return L10n.tr("LIST/INFO チャンク", "LIST/INFO chunk")
        }
    }
}

/// WAV メタデータ抽出結果（検出チャンク一覧と採用元を含む）
struct WAVMetadataExtraction: Equatable, Sendable {
    let metadata: ExtractedTrackMetadata?
    let appliedSource: WAVMetadataSource?
    let detectedSources: [String]
    let inPlaceInspection: WAVInPlaceInspection
}

/// WAV の末尾インプレース更新可否の検査結果
struct WAVInPlaceInspection: Equatable, Sendable {
    let canUpdateTailInPlace: Bool
    let tailBaseOffset: UInt64
    let removedListInfoCount: Int
    let replacedExistingID3Count: Int
    
    static let unsupported = WAVInPlaceInspection(
        canUpdateTailInPlace: false,
        tailBaseOffset: 0,
        removedListInfoCount: 0,
        replacedExistingID3Count: 0
    )
}

/// WAV メタデータ更新結果
struct WAVMetadataUpdateResult: Sendable {
    let wroteID3Tag: Bool
    let id3Version: ID3TagVersion
    let removedListInfoCount: Int
    let replacedExistingID3Count: Int
    let usedInPlaceUpdate: Bool
}

enum WAVMetadataError: LocalizedError {
    case invalidRIFFHeader(String)
    case unsupportedRF64(String)
    case fileTooLarge(String)
    case writeFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .invalidRIFFHeader(let fileName):
            return L10n.tr(
                "有効な WAV (RIFF) ファイルではありません: \(fileName)",
                "Not a valid WAV (RIFF) file: \(fileName)"
            )
        case .unsupportedRF64(let fileName):
            return L10n.tr(
                "RF64 (4GB 超拡張 WAV) 形式のメタデータ書き換えには未対応です: \(fileName)",
                "Metadata editing is not supported for RF64 (>4GB extended WAV) files: \(fileName)"
            )
        case .fileTooLarge(let fileName):
            return L10n.tr(
                "WAV ファイルのサイズ上限 (4GB) を超えるため書き込めません: \(fileName)",
                "Cannot write WAV file because it exceeds the 4GB size limit: \(fileName)"
            )
        case .writeFailed(let detail):
            return L10n.tr(
                "WAV メタデータの書き込みに失敗しました: \(detail)",
                "Failed to write WAV metadata: \(detail)"
            )
        }
    }
}

/// WAV (RIFF) ファイルの ID3v2 チャンクおよび LIST/INFO チャンクの読み書きを行うコーデック
struct WAVMetadataCodec: AudioMetadataCodec {
    let format: AudioSourceFormat = .wav
    
    // MARK: - AudioMetadataCodec
    
    func tagFormatDisplayName(options: MetadataWriteOptions) -> String {
        options.id3Version.rawValue
    }
    
    func loadFile(from url: URL) async -> CodecFileLoadResult {
        let extraction = Self.extractMetadataWithDetails(from: url)
        let duration = await Self.extractDuration(from: url)
        let spec = Self.extractWAVStreamSpec(from: url)
        return .loaded(LoadedAudioFile(
            url: url,
            format: format,
            duration: duration,
            sampleRate: spec.sampleRate,
            bitDepth: spec.bitDepth,
            isFloatPCM: spec.isFloatPCM,
            metadata: extraction.metadata,
            detectedMetadataSources: extraction.detectedSources,
            appliedMetadataSource: extraction.appliedSource?.displayName,
            inPlaceInfo: MetadataInPlaceInfo(extraction.inPlaceInspection)
        ))
    }
    
    func inspectInPlace(at url: URL) -> MetadataInPlaceInfo {
        MetadataInPlaceInfo(Self.extractMetadataWithDetails(from: url).inPlaceInspection)
    }
    
    func canUpdateInPlace(
        _ info: MetadataInPlaceInfo,
        metadata: ResolvedTrackMetadata?,
        options: MetadataWriteOptions
    ) -> Bool {
        guard let inspection = info.inspection(as: WAVInPlaceInspection.self) else { return false }
        return Self.canUpdateInPlace(inspection: inspection, metadata: metadata, version: options.id3Version)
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
            removedListInfo: result.removedListInfoCount > 0,
            usedInPlaceUpdate: result.usedInPlaceUpdate
        )
    }
    
    private struct RIFFChunkRef {
        let id: Data            // 4 bytes
        let payloadOffset: UInt64
        let payloadSize: UInt64
    }
    
    // MARK: - Reading
    
    /// WAV ファイルからメタデータを抽出する。
    /// `id3 ` / `ID3 ` チャンクがあればそれを優先して読み込み、ない場合のみ `LIST/INFO` チャンクから読み込む。
    static func extractMetadata(from url: URL) -> ExtractedTrackMetadata? {
        extractMetadataWithDetails(from: url).metadata
    }
    
    /// WAV ファイルからメタデータおよび検出チャンク・採用元の詳細を抽出する。
    /// `FileHandle` でチャンクヘッダのみを走査するため、大容量 WAV（ネットワーク上含む）でも音声本体を読み込まない。
    static func extractMetadataWithDetails(from url: URL) -> WAVMetadataExtraction {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return WAVMetadataExtraction(metadata: nil, appliedSource: nil, detectedSources: [], inPlaceInspection: .unsupported)
        }
        defer { try? handle.close() }
        
        guard let fileSize = try? handle.seekToEnd(), fileSize >= 12 else {
            return WAVMetadataExtraction(metadata: nil, appliedSource: nil, detectedSources: [], inPlaceInspection: .unsupported)
        }
        try? handle.seek(toOffset: 0)
        guard let riffHeader = try? handle.read(upToCount: 12), riffHeader.count == 12 else {
            return WAVMetadataExtraction(metadata: nil, appliedSource: nil, detectedSources: [], inPlaceInspection: .unsupported)
        }
        
        let headerID = String(data: riffHeader.subdata(in: 0..<4), encoding: .ascii)
        let formType = String(data: riffHeader.subdata(in: 8..<12), encoding: .ascii)
        guard headerID == "RIFF", formType == "WAVE" else {
            return WAVMetadataExtraction(metadata: nil, appliedSource: nil, detectedSources: [], inPlaceInspection: .unsupported)
        }
        
        let declaredRiffSize = UInt64(readUInt32LE(from: riffHeader, at: 4))
        let parseLimit = min(fileSize, max(12, 8 + declaredRiffSize))
        
        var detectedSources: [String] = []
        var id3Payloads: [(chunkID: String, payload: Data)] = []
        var listInfoPayloads: [Data] = []
        
        var offset: UInt64 = 12
        var sawRemovableChunk = false
        var hasRemovableBeforeNonRemovable = false
        var firstTailRemovableOffset: UInt64? = nil
        var lastValidChunkEnd: UInt64 = 12
        var removedListInfoCount = 0
        var replacedExistingID3Count = 0
        
        while offset + 8 <= parseLimit {
            try? handle.seek(toOffset: offset)
            guard let chunkHeader = try? handle.read(upToCount: 8), chunkHeader.count == 8 else {
                break
            }
            let chunkIDStr = String(data: chunkHeader.subdata(in: 0..<4), encoding: .ascii) ?? ""
            let chunkSize = UInt64(readUInt32LE(from: chunkHeader, at: 4))
            let payloadStart = offset + 8
            let payloadEnd = payloadStart + chunkSize
            guard payloadEnd <= fileSize else {
                break
            }
            let paddedEnd = min(fileSize, payloadEnd + (chunkSize & 1))
            
            var isRemovable = false
            if chunkIDStr == "id3 " || chunkIDStr == "ID3 " {
                isRemovable = true
                replacedExistingID3Count += 1
                if chunkSize <= 32 * 1024 * 1024,
                   let payload = try? handle.read(upToCount: Int(chunkSize)),
                   payload.count == Int(chunkSize) {
                    let idLabel = chunkIDStr.trimmingCharacters(in: .whitespaces)
                    if let versionLabel = ID3v2TagCodec.detectID3VersionLabel(payload) {
                        detectedSources.append("\(idLabel) (\(versionLabel))")
                    } else {
                        detectedSources.append(idLabel)
                    }
                    id3Payloads.append((chunkID: chunkIDStr, payload: payload))
                }
            } else if chunkIDStr == "LIST", chunkSize >= 4 {
                if let listTypeData = try? handle.read(upToCount: 4),
                   listTypeData.count == 4,
                   String(data: listTypeData, encoding: .ascii) == "INFO" {
                    isRemovable = true
                    removedListInfoCount += 1
                    detectedSources.append("LIST/INFO")
                    if chunkSize <= 16 * 1024 * 1024 {
                        try? handle.seek(toOffset: payloadStart)
                        if let payload = try? handle.read(upToCount: Int(chunkSize)),
                           payload.count == Int(chunkSize) {
                            listInfoPayloads.append(payload)
                        }
                    }
                }
            }
            
            if isRemovable {
                if firstTailRemovableOffset == nil {
                    firstTailRemovableOffset = offset
                }
                sawRemovableChunk = true
            } else {
                if sawRemovableChunk {
                    hasRemovableBeforeNonRemovable = true
                    firstTailRemovableOffset = nil
                }
            }
            
            lastValidChunkEnd = paddedEnd
            offset = paddedEnd
        }
        
        let canUpdateTailInPlace = !hasRemovableBeforeNonRemovable && (lastValidChunkEnd == fileSize)
        let tailBaseOffset = firstTailRemovableOffset ?? lastValidChunkEnd
        let inspection = WAVInPlaceInspection(
            canUpdateTailInPlace: canUpdateTailInPlace,
            tailBaseOffset: tailBaseOffset,
            removedListInfoCount: removedListInfoCount,
            replacedExistingID3Count: replacedExistingID3Count
        )
        
        // 1. id3 / ID3 チャンクを優先して読む
        for item in id3Payloads {
            if let meta = ID3v2TagCodec.parseID3v2Tag(item.payload), meta.hasAnyTag {
                let idLabel = item.chunkID.trimmingCharacters(in: .whitespaces)
                let versionLabel = ID3v2TagCodec.detectID3VersionLabel(item.payload) ?? "ID3v2"
                return WAVMetadataExtraction(
                    metadata: meta,
                    appliedSource: .id3(chunkID: idLabel, versionLabel: versionLabel),
                    detectedSources: detectedSources,
                    inPlaceInspection: inspection
                )
            }
        }
        
        // 2. ID3 チャンクがない（または空）場合のみ LIST/INFO チャンクを読む
        for payload in listInfoPayloads {
            if let meta = parseListInfoPayload(payload), meta.hasAnyTag {
                return WAVMetadataExtraction(
                    metadata: meta,
                    appliedSource: .listInfo,
                    detectedSources: detectedSources,
                    inPlaceInspection: inspection
                )
            }
        }
        
        return WAVMetadataExtraction(
            metadata: nil,
            appliedSource: nil,
            detectedSources: detectedSources,
            inPlaceInspection: inspection
        )
    }
    
    /// 指定されたメタデータをインプレース更新（ファイル再構成なし）で書き込めるか判定する
    static func canUpdateInPlace(
        inspection: WAVInPlaceInspection,
        metadata: ResolvedTrackMetadata?,
        version: ID3TagVersion
    ) -> Bool {
        guard inspection.canUpdateTailInPlace else { return false }
        var newChunkTotalSize: UInt64 = 0
        if let metadata, metadata.hasAnyTag {
            let id3Size = UInt64(ID3v2TagCodec.buildID3v2Tag(metadata: metadata, version: version).count)
            if id3Size > 0 {
                newChunkTotalSize = 8 + id3Size + (id3Size & 1)
            }
        }
        let newFileSize = inspection.tailBaseOffset + newChunkTotalSize
        guard newFileSize >= 12 else { return false }
        return (newFileSize - 8) <= UInt64(UInt32.max)
    }
    
    // MARK: - Writing
    
    /// WAV ファイルのメタデータを指定バージョンの ID3v2 タグのみで上書き更新する。
    /// 末尾のメタデータ領域の書き換えだけで済む場合は音声データに触れずインプレース更新し、
    /// 途中に削除対象チャンクがある場合のみファイル全体を再構成する。
    @discardableResult
    static func updateMetadata(
        at url: URL,
        metadata: ResolvedTrackMetadata?,
        version: ID3TagVersion = .v2_3
    ) throws -> WAVMetadataUpdateResult {
        let fileName = url.lastPathComponent
        let inspection = extractMetadataWithDetails(from: url).inPlaceInspection
        
        let id3Data: Data
        if let metadata, metadata.hasAnyTag {
            id3Data = ID3v2TagCodec.buildID3v2Tag(metadata: metadata, version: version)
        } else {
            id3Data = Data()
        }
        let wroteID3Tag = !id3Data.isEmpty
        
        // 1. 末尾のインプレース更新が可能な場合（音声チャンクに触れず高速更新）
        if inspection.canUpdateTailInPlace {
            let chunkBytes: Data
            if wroteID3Tag {
                var buf = Data(capacity: 8 + id3Data.count + (id3Data.count & 1))
                buf.append(contentsOf: "id3 ".utf8)
                appendUInt32LE(UInt32(id3Data.count), to: &buf)
                buf.append(id3Data)
                if (id3Data.count & 1) != 0 {
                    buf.append(0x00)
                }
                chunkBytes = buf
            } else {
                chunkBytes = Data()
            }
            
            let newFileSize = inspection.tailBaseOffset + UInt64(chunkBytes.count)
            guard newFileSize >= 12, (newFileSize - 8) <= UInt64(UInt32.max) else {
                throw WAVMetadataError.fileTooLarge(fileName)
            }
            
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            
            try handle.seek(toOffset: inspection.tailBaseOffset)
            if !chunkBytes.isEmpty {
                try handle.write(contentsOf: chunkBytes)
            }
            try handle.truncate(atOffset: newFileSize)
            
            var riffSizeLE = UInt32(newFileSize - 8).littleEndian
            let riffSizeData = withUnsafeBytes(of: &riffSizeLE) { Data($0) }
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: riffSizeData)
            try handle.synchronize()
            
            return WAVMetadataUpdateResult(
                wroteID3Tag: wroteID3Tag,
                id3Version: version,
                removedListInfoCount: inspection.removedListInfoCount,
                replacedExistingID3Count: inspection.replacedExistingID3Count,
                usedInPlaceUpdate: true
            )
        }
        
        // 2. 途中に LIST/INFO や非末尾 id3 チャンクがある場合はローカル一時ファイルへストリーミング再構成
        let readHandle = try FileHandle(forReadingFrom: url)
        defer { try? readHandle.close() }
        
        let scan = try scanRIFFChunks(in: readHandle, fileName: fileName)
        
        // RIFF 全体サイズの計算（"WAVE" 4バイト + 各チャンクの 8バイトヘッダ + ペイロード + 奇数パディング）
        var totalBodySize: UInt64 = 4
        for chunk in scan.keptChunks {
            totalBodySize += 8 + chunk.payloadSize + (chunk.payloadSize & 1)
        }
        if wroteID3Tag {
            let id3Len = UInt64(id3Data.count)
            totalBodySize += 8 + id3Len + (id3Len & 1)
        }
        guard totalBodySize <= UInt64(UInt32.max) else {
            throw WAVMetadataError.fileTooLarge(fileName)
        }
        
        let fileManager = FileManager.default
        let localTempURL = fileManager.temporaryDirectory
            .appendingPathComponent("simpleaudioencoder_\(UUID().uuidString).wav")
        defer { try? fileManager.removeItem(at: localTempURL) }
        
        guard fileManager.createFile(atPath: localTempURL.path, contents: nil) else {
            throw WAVMetadataError.writeFailed(fileName)
        }
        let outHandle = try FileHandle(forWritingTo: localTempURL)
        do {
            var riffHeader = Data(capacity: 12)
            riffHeader.append(contentsOf: "RIFF".utf8)
            appendUInt32LE(UInt32(totalBodySize), to: &riffHeader)
            riffHeader.append(contentsOf: "WAVE".utf8)
            try outHandle.write(contentsOf: riffHeader)
            
            let zeroPad = Data([0x00])
            for chunk in scan.keptChunks {
                var chunkHeader = Data(capacity: 8)
                chunkHeader.append(chunk.id)
                appendUInt32LE(UInt32(chunk.payloadSize), to: &chunkHeader)
                try outHandle.write(contentsOf: chunkHeader)
                if chunk.payloadSize > 0 {
                    try copyRange(
                        from: readHandle,
                        to: outHandle,
                        offset: chunk.payloadOffset,
                        length: chunk.payloadSize,
                        fileName: fileName
                    )
                }
                if (chunk.payloadSize & 1) != 0 {
                    try outHandle.write(contentsOf: zeroPad)
                }
            }
            
            if wroteID3Tag {
                var id3Chunk = Data(capacity: 8 + id3Data.count + (id3Data.count & 1))
                id3Chunk.append(contentsOf: "id3 ".utf8)
                appendUInt32LE(UInt32(id3Data.count), to: &id3Chunk)
                id3Chunk.append(id3Data)
                if (id3Data.count & 1) != 0 {
                    id3Chunk.append(0x00)
                }
                try outHandle.write(contentsOf: id3Chunk)
            }
            
            try outHandle.synchronize()
            try outHandle.close()
        } catch {
            try? outHandle.close()
            throw error
        }
        try? readHandle.close()
        
        try FileIOUtilities.replaceFileSafely(at: url, withLocalFileAt: localTempURL)
        
        return WAVMetadataUpdateResult(
            wroteID3Tag: wroteID3Tag,
            id3Version: version,
            removedListInfoCount: scan.removedListInfoCount,
            replacedExistingID3Count: scan.replacedExistingID3Count,
            usedInPlaceUpdate: false
        )
    }
    
    // MARK: - RIFF Scanning
    
    /// チャンクヘッダのみを走査して残すチャンクの位置・サイズを収集する（音声本体はメモリへ読み込まない）
    private static func scanRIFFChunks(
        in handle: FileHandle,
        fileName: String
    ) throws -> (keptChunks: [RIFFChunkRef], removedListInfoCount: Int, replacedExistingID3Count: Int) {
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 12 else {
            throw WAVMetadataError.invalidRIFFHeader(fileName)
        }
        try handle.seek(toOffset: 0)
        guard let riffHeader = try handle.read(upToCount: 12), riffHeader.count == 12 else {
            throw WAVMetadataError.invalidRIFFHeader(fileName)
        }
        
        let headerID = String(data: riffHeader.subdata(in: 0..<4), encoding: .ascii)
        if headerID == "RF64" {
            throw WAVMetadataError.unsupportedRF64(fileName)
        }
        let formType = String(data: riffHeader.subdata(in: 8..<12), encoding: .ascii)
        guard headerID == "RIFF", formType == "WAVE" else {
            throw WAVMetadataError.invalidRIFFHeader(fileName)
        }
        
        let declaredRiffSize = UInt64(readUInt32LE(from: riffHeader, at: 4))
        let parseLimit = min(fileSize, max(12, 8 + declaredRiffSize))
        
        var keptChunks: [RIFFChunkRef] = []
        var removedListInfoCount = 0
        var replacedExistingID3Count = 0
        var offset: UInt64 = 12
        
        while offset + 8 <= parseLimit {
            try handle.seek(toOffset: offset)
            guard let chunkHeader = try handle.read(upToCount: 8), chunkHeader.count == 8 else {
                break
            }
            let chunkID = chunkHeader.subdata(in: 0..<4)
            let chunkIDStr = String(data: chunkID, encoding: .ascii) ?? ""
            let chunkSize = UInt64(readUInt32LE(from: chunkHeader, at: 4))
            let payloadStart = offset + 8
            let payloadEnd = payloadStart + chunkSize
            
            guard payloadEnd <= fileSize else {
                // ファイル末尾が途中で切れている場合はここで打ち切る
                break
            }
            
            if chunkIDStr == "id3 " || chunkIDStr == "ID3 " {
                replacedExistingID3Count += 1
            } else if chunkIDStr == "LIST", chunkSize >= 4,
                      let listTypeData = try handle.read(upToCount: 4),
                      listTypeData.count == 4,
                      String(data: listTypeData, encoding: .ascii) == "INFO" {
                removedListInfoCount += 1
            } else {
                keptChunks.append(RIFFChunkRef(
                    id: chunkID,
                    payloadOffset: payloadStart,
                    payloadSize: chunkSize
                ))
            }
            
            offset = payloadEnd + (chunkSize & 1)
        }
        
        return (keptChunks, removedListInfoCount, replacedExistingID3Count)
    }
    
    // MARK: - LIST/INFO Parsing
    
    private static func parseListInfoPayload(_ payload: Data) -> ExtractedTrackMetadata? {
        guard payload.count > 4 else { return nil }
        var meta = ExtractedTrackMetadata()
        var offset = 4 // "INFO" をスキップ
        
        while offset + 8 <= payload.count {
            let subID = String(data: payload.subdata(in: offset..<(offset + 4)), encoding: .ascii) ?? ""
            let subSize = Int(readUInt32LE(from: payload, at: offset + 4))
            let valueStart = offset + 8
            let valueEnd = valueStart + subSize
            guard valueEnd <= payload.count else { break }
            
            let valueData = payload.subdata(in: valueStart..<valueEnd)
            offset = valueEnd + (subSize & 1)
            
            guard let text = decodeListInfoString(valueData) else { continue }
            
            switch subID {
            case "INAM":
                meta.title = text
            case "IART":
                meta.artist = text
            case "IPRD":
                meta.album = text
            case "IAAR":
                meta.albumArtist = text
            case "ICMP":
                meta.composer = text
            case "IGNR":
                meta.genre = text
            case "ICRD":
                meta.year = text
            case "ICMT":
                meta.comment = text
            case "ITRK", "IPRT":
                if meta.trackNumber == nil, let num = parseLeadingInt(text) {
                    meta.trackNumber = num
                }
            default:
                break
            }
        }
        
        return meta.hasAnyTag ? meta : nil
    }
    
    /// LIST/INFO の文字列を UTF-8 → Shift_JIS → ISO-Latin-1 の順でデコードする
    private static func decodeListInfoString(_ data: Data) -> String? {
        let trimmed = ID3v2TagCodec.trimTrailingNulls(data, isUTF16: false)
        guard !trimmed.isEmpty else { return nil }
        let decoded = String(data: trimmed, encoding: .utf8)
            ?? String(data: trimmed, encoding: .shiftJIS)
            ?? String(data: trimmed, encoding: .isoLatin1)
        return nonEmpty(decoded)
    }
    
    // MARK: - Stream Spec
    
    /// WAV ファイルのサンプルレート・ビット深度・float PCM かどうかを取得する
    private static func extractWAVStreamSpec(from url: URL) -> AudioStreamSpec {
        var extFile: ExtAudioFileRef? = nil
        if ExtAudioFileOpenURL(url as CFURL, &extFile) == noErr, let fileRef = extFile {
            defer { ExtAudioFileDispose(fileRef) }
            var fileFormat = AudioStreamBasicDescription()
            var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            if ExtAudioFileGetProperty(
                fileRef,
                kExtAudioFileProperty_FileDataFormat,
                &propSize,
                &fileFormat
            ) == noErr {
                let sampleRate = fileFormat.mSampleRate > 0 ? fileFormat.mSampleRate : nil
                let bitDepth = fileFormat.mBitsPerChannel > 0 ? Int(fileFormat.mBitsPerChannel) : nil
                let isFloat = fileFormat.mFormatID == kAudioFormatLinearPCM
                    && (fileFormat.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                if sampleRate != nil || bitDepth != nil {
                    return AudioStreamSpec(sampleRate: sampleRate, bitDepth: bitDepth, isFloatPCM: isFloat)
                }
            }
        }
        
        if let audioFile = try? AVAudioFile(forReading: url) {
            let asbd = audioFile.fileFormat.streamDescription.pointee
            let sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : nil
            let bitDepth = asbd.mBitsPerChannel > 0 ? Int(asbd.mBitsPerChannel) : nil
            let isFloat = asbd.mFormatID == kAudioFormatLinearPCM
                && (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            return AudioStreamSpec(sampleRate: sampleRate, bitDepth: bitDepth, isFloatPCM: isFloat)
        }
        
        return AudioStreamSpec(sampleRate: nil, bitDepth: nil, isFloatPCM: false)
    }
    
    // MARK: - Helpers
    
    private static func copyRange(
        from src: FileHandle,
        to dst: FileHandle,
        offset: UInt64,
        length: UInt64,
        fileName: String
    ) throws {
        try src.seek(toOffset: offset)
        var remaining = length
        let chunkSize: UInt64 = 1024 * 1024
        while remaining > 0 {
            let toRead = Int(min(chunkSize, remaining))
            guard let chunk = try src.read(upToCount: toRead), !chunk.isEmpty else {
                throw WAVMetadataError.writeFailed(fileName)
            }
            try dst.write(contentsOf: chunk)
            remaining -= UInt64(chunk.count)
        }
    }
    
    private static func readUInt32LE(from data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
    
    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
