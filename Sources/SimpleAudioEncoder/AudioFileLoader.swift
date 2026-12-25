//
//  AudioFileLoader.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import AudioToolbox

/// ドロップ読み込みの結果
struct AudioFileLoadResult: Sendable {
    let files: [LoadedAudioFile]
    let skippedFiles: [(url: URL, reason: String)]
}

/// ドロップされた URL から抽出した読み込み候補
struct AudioFileCandidate: Equatable, Sendable {
    let url: URL
    /// 拡張子から即座に判別できる形式（.wav / .flac）。.m4a は ALAC 判定前のため nil
    let tentativeFormat: AudioSourceFormat?
}

/// 候補収集の結果
struct AudioFileDiscoveryResult: Sendable {
    let candidates: [AudioFileCandidate]
    let skippedFiles: [(url: URL, reason: String)]
}

/// 単一ファイルの読み込み結果
enum SingleAudioFileLoadResult: Sendable {
    case loaded(LoadedAudioFile)
    case skipped(url: URL, reason: String)
}

enum AudioFileLoadError: LocalizedError {
    case wavReadFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .wavReadFailed(let fileName):
            return L10n.tr(
                "WAV ファイルの読み込みに失敗しました: \(fileName)",
                "Failed to read WAV file: \(fileName)"
            )
        }
    }
}

enum AudioFileLoader {
    /// ドロップされた URL 群（フォルダ含む）から読み込み候補ファイルを即座に収集する（メタデータ解析は行わない）
    static func discoverCandidates(from droppedURLs: [URL]) -> AudioFileDiscoveryResult {
        let candidateURLs = expandDroppedURLs(droppedURLs)
        var candidates: [AudioFileCandidate] = []
        var skipped: [(url: URL, reason: String)] = []
        
        for url in candidateURLs {
            let ext = url.pathExtension.lowercased()
            if let format = AudioSourceFormat(fileExtension: ext) {
                candidates.append(AudioFileCandidate(
                    url: url,
                    tentativeFormat: format.requiresContentVerification ? nil : format
                ))
            } else {
                let extLabel = ext.isEmpty ? L10n.tr("拡張子なし", "no extension") : ext
                skipped.append((url: url, reason: L10n.tr(
                    "未対応の形式 (.\(extLabel))",
                    "Unsupported format (.\(extLabel))"
                )))
            }
        }
        
        candidates.sort {
            $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        
        return AudioFileDiscoveryResult(candidates: candidates, skippedFiles: skipped)
    }
    
    /// 単一の音声ファイルから形式・再生時間・メタデータを読み込む
    static func loadSingleFile(from url: URL) async -> SingleAudioFileLoadResult {
        let ext = url.pathExtension.lowercased()
        guard let format = AudioSourceFormat(fileExtension: ext) else {
            let extLabel = ext.isEmpty ? L10n.tr("拡張子なし", "no extension") : ext
            return .skipped(url: url, reason: L10n.tr(
                "未対応の形式 (.\(extLabel))",
                "Unsupported format (.\(extLabel))"
            ))
        }
        switch await format.makeMetadataCodec().loadFile(from: url) {
        case .loaded(let file):
            return .loaded(file)
        case .unmatchedFormat(let reason):
            return .skipped(url: url, reason: reason)
        }
    }
    
    /// ドロップされた URL 群（フォルダ含む）から ALAC / FLAC / WAV を収集し、メタデータを読み込む
    static func loadFiles(from droppedURLs: [URL]) async -> AudioFileLoadResult {
        let discovery = discoverCandidates(from: droppedURLs)
        var loaded: [LoadedAudioFile] = []
        var skipped = discovery.skippedFiles
        
        for candidate in discovery.candidates {
            switch await loadSingleFile(from: candidate.url) {
            case .loaded(let file):
                loaded.append(file)
            case .skipped(let url, let reason):
                skipped.append((url: url, reason: reason))
            }
        }
        
        return AudioFileLoadResult(files: loaded, skippedFiles: skipped)
    }
    
    /// 読み込まれたファイル群のメタデータから AlbumMetadata を構築する
    /// トラック番号はファイルに記録されている値だけを使う（タグがなければ空のまま。
    /// 連番はトラック番号欄の右クリックメニューから明示的にセットする）
    static func buildAlbumMetadata(from rows: [(rowIndex: Int, file: LoadedAudioFile)]) -> AlbumMetadata? {
        let extractedPairs: [(rowIndex: Int, meta: ExtractedTrackMetadata)] = rows.compactMap { row in
            guard let meta = row.file.metadata, meta.hasAnyTag else { return nil }
            return (rowIndex: row.rowIndex, meta: meta)
        }
        guard !extractedPairs.isEmpty else { return nil }
        
        func commonValue(_ keyPath: KeyPath<ExtractedTrackMetadata, String?>) -> String? {
            guard !rows.isEmpty else { return nil }
            let values = rows.compactMap { $0.file.metadata?[keyPath: keyPath] }
            guard values.count == rows.count, let first = values.first else { return nil }
            return values.allSatisfy { $0 == first } ? first : nil
        }
        
        let album = commonValue(\.album)
        let albumArtist = commonValue(\.albumArtist)
        // リストにある全ファイルのトラック数が一致したときのみ表示する
        let commonTrackTotal: Int? = {
            guard !rows.isEmpty else { return nil }
            let values = rows.compactMap { $0.file.metadata?.trackTotal }
            guard values.count == rows.count, let first = values.first else { return nil }
            return values.allSatisfy { $0 == first } ? first : nil
        }()
        let commonComposer = commonValue(\.composer)
        let commonConductor = commonValue(\.conductor)
        let commonOrchestra = commonValue(\.orchestra)
        let commonGenre = commonValue(\.genre)
        let commonYear = commonValue(\.year)
        let commonComment = commonValue(\.comment)
        let commonDiscNumber: Int? = {
            guard !rows.isEmpty else { return nil }
            let values = rows.compactMap { $0.file.metadata?.discNumber }
            guard values.count == rows.count, let first = values.first else { return nil }
            return values.allSatisfy { $0 == first } ? first : nil
        }()
        let commonDiscTotal: Int? = {
            guard !rows.isEmpty else { return nil }
            let values = rows.compactMap { $0.file.metadata?.discTotal }
            guard values.count == rows.count, let first = values.first else { return nil }
            return values.allSatisfy { $0 == first } ? first : nil
        }()
        
        let tracks: [TrackMetadata] = rows.map { row in
            let meta = row.file.metadata
            return TrackMetadata(
                trackNumber: meta?.trackNumber,
                trackTotal: (commonTrackTotal != nil && meta?.trackTotal == commonTrackTotal) ? nil : meta?.trackTotal,
                discNumber: (commonDiscNumber != nil && meta?.discNumber == commonDiscNumber) ? nil : meta?.discNumber,
                discTotal: (commonDiscTotal != nil && meta?.discTotal == commonDiscTotal) ? nil : meta?.discTotal,
                title: meta?.title ?? "",
                artist: meta?.artist,
                composer: (commonComposer != nil && meta?.composer == commonComposer) ? nil : meta?.composer,
                conductor: (commonConductor != nil && meta?.conductor == commonConductor) ? nil : meta?.conductor,
                orchestra: (commonOrchestra != nil && meta?.orchestra == commonOrchestra) ? nil : meta?.orchestra,
                genre: (commonGenre != nil && meta?.genre == commonGenre) ? nil : meta?.genre,
                year: (commonYear != nil && meta?.year == commonYear) ? nil : meta?.year,
                comment: (commonComment != nil && meta?.comment == commonComment) ? nil : meta?.comment
            )
        }
        
        return AlbumMetadata(
            album: album,
            albumArtist: albumArtist,
            trackTotal: commonTrackTotal,
            composer: commonComposer,
            conductor: commonConductor,
            orchestra: commonOrchestra,
            genre: commonGenre,
            year: commonYear,
            discNumber: commonDiscNumber,
            discTotal: commonDiscTotal,
            comment: commonComment,
            tracks: tracks
        )
    }
    
    /// 読み込み済みのリニア PCM データとそのフォーマット
    struct LoadedPCMData: Sendable {
        let data: Data
        let format: PCMFormat
    }
    
    /// WAV ファイルを元のサンプルレート・ビット深度・チャンネル数を維持した Signed Integer Packed リニア PCM として読み込む
    static func readPCMData(from url: URL) throws -> LoadedPCMData {
        var extFile: ExtAudioFileRef? = nil
        var status = ExtAudioFileOpenURL(url as CFURL, &extFile)
        guard status == noErr, let fileRef = extFile else {
            throw AudioFileLoadError.wavReadFailed(url.lastPathComponent)
        }
        defer {
            ExtAudioFileDispose(fileRef)
        }
        
        var fileFormat = AudioStreamBasicDescription()
        var formatPropSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = ExtAudioFileGetProperty(
            fileRef,
            kExtAudioFileProperty_FileDataFormat,
            &formatPropSize,
            &fileFormat
        )
        guard status == noErr else {
            throw AudioFileLoadError.wavReadFailed(url.lastPathComponent)
        }
        
        let sampleRate = fileFormat.mSampleRate > 0 ? fileFormat.mSampleRate : 44100.0
        let channels = fileFormat.mChannelsPerFrame > 0 ? Int(fileFormat.mChannelsPerFrame) : 2
        let targetBitDepth: Int
        if fileFormat.mFormatID == kAudioFormatLinearPCM {
            let isFloat = (fileFormat.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            let sourceBits = Int(fileFormat.mBitsPerChannel)
            if isFloat {
                targetBitDepth = 24
            } else if sourceBits == 16 || sourceBits == 24 || sourceBits == 32 {
                targetBitDepth = sourceBits
            } else if sourceBits > 16 && sourceBits < 24 {
                targetBitDepth = 24
            } else {
                targetBitDepth = 16
            }
        } else {
            switch fileFormat.mFormatFlags {
            case kAppleLosslessFormatFlag_16BitSourceData:
                targetBitDepth = 16
            case kAppleLosslessFormatFlag_20BitSourceData, kAppleLosslessFormatFlag_24BitSourceData:
                targetBitDepth = 24
            case kAppleLosslessFormatFlag_32BitSourceData:
                targetBitDepth = 32
            default:
                let sourceBits = Int(fileFormat.mBitsPerChannel)
                targetBitDepth = (sourceBits == 16 || sourceBits == 24 || sourceBits == 32) ? sourceBits : 16
            }
        }
        
        let pcmFormat = PCMFormat(sampleRate: sampleRate, bitDepth: targetBitDepth, channels: channels)
        let bytesPerFrame = pcmFormat.bytesPerFrame
        
        var clientFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(bytesPerFrame),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(bytesPerFrame),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: UInt32(targetBitDepth),
            mReserved: 0
        )
        
        status = ExtAudioFileSetProperty(
            fileRef,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientFormat
        )
        guard status == noErr else {
            throw AudioFileLoadError.wavReadFailed(url.lastPathComponent)
        }
        
        var fileLengthFrames: Int64 = 0
        var propSize = UInt32(MemoryLayout<Int64>.size)
        _ = ExtAudioFileGetProperty(
            fileRef,
            kExtAudioFileProperty_FileLengthFrames,
            &propSize,
            &fileLengthFrames
        )
        
        var outputData = Data()
        if fileLengthFrames > 0 {
            outputData.reserveCapacity(Int(fileLengthFrames) * bytesPerFrame)
        }
        
        let framesPerChunk: UInt32 = 16384
        let bytesPerChunk = Int(framesPerChunk) * bytesPerFrame
        var chunkBuffer = [UInt8](repeating: 0, count: bytesPerChunk)
        
        while true {
            var frameCount = framesPerChunk
            let readStatus: OSStatus = chunkBuffer.withUnsafeMutableBytes { rawBuffer in
                var bufferList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(bytesPerChunk),
                        mData: rawBuffer.baseAddress
                    )
                )
                return ExtAudioFileRead(fileRef, &frameCount, &bufferList)
            }
            
            guard readStatus == noErr else {
                throw AudioFileLoadError.wavReadFailed(url.lastPathComponent)
            }
            
            if frameCount == 0 {
                break
            }
            
            let byteCount = Int(frameCount) * bytesPerFrame
            outputData.append(contentsOf: chunkBuffer[0..<byteCount])
        }
        
        return LoadedPCMData(data: outputData, format: pcmFormat)
    }
    
    // MARK: - Private Helpers
    
    private static func expandDroppedURLs(_ urls: [URL]) -> [URL] {
        let fileManager = FileManager.default
        var results: [URL] = []
        var seen = Set<URL>()
        
        for url in urls {
            let standardized = url.standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: standardized.path, isDirectory: &isDirectory) else {
                continue
            }
            
            if isDirectory.boolValue {
                if let contents = try? fileManager.contentsOfDirectory(
                    at: standardized,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    let sortedContents = contents.sorted {
                        $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                    }
                    for item in sortedContents {
                        let itemStd = item.standardizedFileURL
                        let values = try? itemStd.resourceValues(forKeys: [.isRegularFileKey])
                        if values?.isRegularFile == true, seen.insert(itemStd).inserted {
                            results.append(itemStd)
                        }
                    }
                }
            } else {
                if seen.insert(standardized).inserted {
                    results.append(standardized)
                }
            }
        }
        
        return results
    }
}
