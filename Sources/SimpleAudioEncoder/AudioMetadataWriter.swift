//
//  AudioMetadataWriter.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// 既存の WAV / ALAC / FLAC / DSF / WavPack ファイルにメタデータを無劣化で上書き適用するライター
enum AudioMetadataWriter {
    static func apply(
        metadata: ResolvedTrackMetadata?,
        to url: URL,
        format: AudioSourceFormat,
        options: MetadataWriteOptions = MetadataWriteOptions()
    ) async throws -> AudioMetadataApplyResult {
        try await Task.detached(priority: .userInitiated) {
            try format.makeMetadataCodec().applyMetadata(metadata, to: url, options: options)
        }.value
    }
    
    /// ログ等に表示するタグ形式名
    static func tagFormatDisplayName(for format: AudioSourceFormat, options: MetadataWriteOptions) -> String {
        format.makeMetadataCodec().tagFormatDisplayName(options: options)
    }
    
    /// レーベル・規格番号をタグとして読み書きできる形式か
    static func supportsLabelAndCatalogNumber(for format: AudioSourceFormat) -> Bool {
        format.makeMetadataCodec().supportsLabelAndCatalogNumber
    }
    
    /// ファイル再構成なしでメタデータを更新できるか判定する
    static func canUpdateInPlace(
        format: AudioSourceFormat,
        info: MetadataInPlaceInfo,
        metadata: ResolvedTrackMetadata?,
        options: MetadataWriteOptions
    ) -> Bool {
        format.makeMetadataCodec().canUpdateInPlace(info, metadata: metadata, options: options)
    }
    
    /// 既存ファイルのインプレース更新可否を再検査する（メタデータ適用後の状態更新用）
    static func inspectInPlace(for format: AudioSourceFormat, at url: URL) async -> MetadataInPlaceInfo {
        await Task.detached(priority: .utility) {
            format.makeMetadataCodec().inspectInPlace(at: url)
        }.value
    }
}

extension AudioMetadataApplyResult {
    /// ログに表示する適用結果の文言
    var detailMessage: String {
        var notes: [String] = []
        switch tagKind {
        case .id3(let version):
            notes.append(wroteTag
                ? L10n.tr("\(version.rawValue) タグ書き込み", "Wrote \(version.rawValue) tag")
                : L10n.tr("ID3 タグ削除", "Removed ID3 tag"))
        case .vorbisComment:
            notes.append(wroteTag
                ? L10n.tr("Vorbis Comment 書き込み", "Wrote Vorbis Comment")
                : L10n.tr("Vorbis Comment 削除", "Removed Vorbis Comment"))
        case .iTunes:
            notes.append(wroteTag
                ? L10n.tr("iTunes タグ書き込み", "Wrote iTunes tag")
                : L10n.tr("iTunes タグ削除", "Removed iTunes tag"))
        case .apeV2:
            notes.append(wroteTag
                ? L10n.tr("APEv2 タグ書き込み", "Wrote APEv2 tag")
                : L10n.tr("APEv2 タグ削除", "Removed APEv2 tag"))
        }
        if removedListInfo {
            notes.append(L10n.tr("LIST/INFO チャンク削除", "Removed LIST/INFO chunk"))
        }
        if preservedItemCount > 0 {
            notes.append(L10n.tr(
                "その他 \(preservedItemCount) 項目を保持",
                "Kept \(preservedItemCount) other item(s)"
            ))
        }
        notes.append(usedInPlaceUpdate
            ? L10n.tr("インプレース更新", "In-place update")
            : L10n.tr("ファイル再構成", "File rebuild"))
        return notes.joined(separator: " / ")
    }
}
