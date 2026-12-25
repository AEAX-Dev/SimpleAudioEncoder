//
//  WavPackDSDEncoder.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// DSF (DSD) を入力として受け取るエンコーダ
protocol DSDTrackEncoder: Sendable {
    var formatName: String { get }
    var fileExtension: String { get }

    /// DSF ファイルを指定 URL へエンコードして書き出す。
    /// - Parameter progress: 進捗（0.0〜1.0）。1.0 到達後に出力先への書き出しを行う
    /// - Returns: メタデータタグをファイルに反映した場合は `true`
    @discardableResult
    func encode(
        dsfAt sourceURL: URL,
        to url: URL,
        metadata: ResolvedTrackMetadata?,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> Bool
}

/// DSF を WavPack 5 の DSD 形式 (.wv) へ可逆圧縮するエンコーダ（libwavpack を使わない Swift ネイティブ実装）
///
/// PCM 入力には対応しないため、`AudioTrackEncoder` としての PCM エンコードはエラーになる。
struct WavPackDSDEncoder: AudioTrackEncoder, DSDTrackEncoder {
    let formatName = "WavPack"
    let fileExtension = "wv"
    let supportsMetadata = true

    @discardableResult
    func encode(pcmData: Data, format: PCMFormat, to url: URL, metadata: ResolvedTrackMetadata?) async throws -> Bool {
        throw AudioEncodeError.wavPackPCMUnsupported
    }

    @discardableResult
    func encode(
        dsfAt sourceURL: URL,
        to url: URL,
        metadata: ResolvedTrackMetadata?,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> Bool {
        return try await Task.detached(priority: .userInitiated) {
            let t0 = Date()
            let fileManager = FileManager.default
            let localTempURL = fileManager.temporaryDirectory
                .appendingPathComponent("simpleaudioencoder_\(UUID().uuidString).wv")
            defer { try? fileManager.removeItem(at: localTempURL) }

            var apeTag = Data()
            if let metadata, metadata.hasAnyTag {
                apeTag = WavPackMetadataCodec.buildTag(items: metadata.makeAPEv2Items().map {
                    WavPackMetadataCodec.APEItem(key: $0.key, flags: 0, value: Data($0.value.utf8))
                })
            }

            // ローカル一時ファイルへ書き出してから出力先へ 1 回だけ配置する（NAS への二重書き込みを避ける）
            let result = try WavPackDSFWriter.convert(
                dsfAt: sourceURL,
                to: localTempURL,
                apeTag: apeTag,
                progress: progress
            )
            progress?(1.0)
            try FileIOUtilities.replaceFileSafely(at: url, withLocalFileAt: localTempURL)
            NSLog(
                "[WavPackDSDEncoder] %@ -> %@ (%d bytes, %.2f sec)",
                sourceURL.lastPathComponent,
                url.lastPathComponent,
                Int(result.outputBytes),
                Date().timeIntervalSince(t0)
            )
            return !apeTag.isEmpty
        }.value
    }
}
