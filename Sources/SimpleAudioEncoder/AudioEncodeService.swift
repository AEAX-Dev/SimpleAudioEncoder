//
//  AudioEncodeService.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// 出力先に同名ファイルがすでに存在する場合の扱い
enum EncodeConflictPolicy: Sendable {
    case overwrite
    case skipExisting
}

/// 1 トラック分のエンコード結果
struct AudioEncodeTrackResult: Sendable {
    let outputURL: URL
    let wroteMetadata: Bool
}

/// WAV / DSF ファイルを可逆圧縮形式へエンコードして書き出すサービス
enum AudioEncodeService {
    /// 出力ファイル名を決定する（同一バッチ内の衝突回避に使う `usedOutputKeys` は呼び出し側で保持する）
    static func resolveOutputURL(
        for sourceURL: URL,
        in outputDirectory: URL,
        format: LosslessFormat,
        usedOutputKeys: inout Set<String>
    ) -> URL {
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let sourceStd = sourceURL.standardizedFileURL
        
        func candidateURL(stem: String) -> URL {
            outputDirectory
                .appendingPathComponent(stem)
                .appendingPathExtension(format.fileExtension)
        }
        
        func normalizedKey(for url: URL) -> String {
            url.standardizedFileURL.path.lowercased()
        }
        
        var candidate = candidateURL(stem: baseName)
        
        // 元ファイルと同一パスになる場合は上書きを防ぐ
        if candidate.standardizedFileURL == sourceStd {
            candidate = candidateURL(stem: "\(baseName)_encoded")
        }
        
        // 同一バッチ内で出力ファイル名が衝突する場合は " (2)", " (3)" ... を付与する
        var suffix = 2
        while usedOutputKeys.contains(normalizedKey(for: candidate))
                || candidate.standardizedFileURL == sourceStd {
            candidate = candidateURL(stem: "\(baseName) (\(suffix))")
            suffix += 1
        }
        
        usedOutputKeys.insert(normalizedKey(for: candidate))
        return candidate
    }
    
    /// 指定ファイル群の出力予定 URL を解決し、すでにファイルが存在するファイル名一覧を返す
    static func existingOutputFileNames(
        for sourceURLs: [URL],
        in outputDirectory: URL,
        format: LosslessFormat
    ) -> [String] {
        var usedOutputKeys = Set<String>()
        var existing: [String] = []
        let fm = FileManager.default
        for sourceURL in sourceURLs {
            let outputURL = resolveOutputURL(
                for: sourceURL,
                in: outputDirectory,
                format: format,
                usedOutputKeys: &usedOutputKeys
            )
            if fm.fileExists(atPath: outputURL.path) {
                existing.append(outputURL.lastPathComponent)
            }
        }
        return existing
    }
    
    /// 単一の WAV ファイルを指定フォーマットへエンコードする
    /// タグを書き込める形式では、`metadata` にアルバムのレーベル・規格番号を補って埋め込む
    static func encodeTrack(
        from sourceURL: URL,
        to outputURL: URL,
        format: LosslessFormat,
        metadata: ResolvedTrackMetadata?,
        albumLabel: String?,
        albumCatalogNumber: String?
    ) async throws -> AudioEncodeTrackResult {
        let encoder = format.makeEncoder()
        let embeddedMetadata = encoder.supportsMetadata
            ? makeEmbeddedMetadata(metadata, label: albumLabel, catalogNumber: albumCatalogNumber)
            : nil
        
        let loadedPCM = try await Task.detached(priority: .userInitiated) {
            try AudioFileLoader.readPCMData(from: sourceURL)
        }.value
        
        let wroteMetadata = try await encoder.encode(
            pcmData: loadedPCM.data,
            format: loadedPCM.format,
            to: outputURL,
            metadata: embeddedMetadata
        )
        return AudioEncodeTrackResult(outputURL: outputURL, wroteMetadata: wroteMetadata)
    }
    
    /// 単一の DSF ファイルを DSD のままエンコードする
    /// - Parameter progress: 進捗（0.0〜1.0）。メインスレッド以外から呼ばれる
    static func encodeDSFTrack(
        from sourceURL: URL,
        to outputURL: URL,
        encoder: any DSDTrackEncoder,
        metadata: ResolvedTrackMetadata?,
        albumLabel: String?,
        albumCatalogNumber: String?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> AudioEncodeTrackResult {
        let wroteMetadata = try await encoder.encode(
            dsfAt: sourceURL,
            to: outputURL,
            metadata: makeEmbeddedMetadata(metadata, label: albumLabel, catalogNumber: albumCatalogNumber),
            progress: progress
        )
        return AudioEncodeTrackResult(outputURL: outputURL, wroteMetadata: wroteMetadata)
    }
    
    /// 欄に入力されたレーベル・規格番号を、書き込むメタデータへ反映する
    private static func makeEmbeddedMetadata(
        _ metadata: ResolvedTrackMetadata?,
        label: String?,
        catalogNumber: String?
    ) -> ResolvedTrackMetadata? {
        guard label != nil || catalogNumber != nil else { return metadata }
        var withTags = metadata ?? .blank
        withTags.label = label
        withTags.catalogNumber = catalogNumber
        return withTags
    }
}
