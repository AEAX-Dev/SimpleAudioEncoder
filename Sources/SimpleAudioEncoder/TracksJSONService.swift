//
//  TracksJSONService.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

enum TracksJSONServiceError: LocalizedError {
    case emptyContent
    case utf8EncodingFailed
    
    var errorDescription: String? {
        switch self {
        case .emptyContent:
            return L10n.tr("書き出す JSON が入力されていません。", "No JSON text to save.")
        case .utf8EncodingFailed:
            return L10n.tr("JSON を UTF-8 に変換できませんでした。", "Could not encode JSON as UTF-8.")
        }
    }
}

/// tracks.json の書き出し結果
struct TracksJSONSaveResult: Sendable {
    let url: URL
    /// 既存のファイルを上書きしたか
    let overwritten: Bool
}

/// tracks.json のパス決定・存在確認・読み書きを行う
enum TracksJSONService {
    static let fileName = "tracks.json"
    
    /// ファイルがすべて同じフォルダにある場合の tracks.json の URL を返す（存在確認は行わない）
    static func commonTracksJSONURL(for sourceURLs: [URL]) -> URL? {
        var directory: URL? = nil
        for url in sourceURLs {
            let dir = url.deletingLastPathComponent().standardizedFileURL
            if let directory, directory.path != dir.path { return nil }
            directory = dir
        }
        return directory?.appendingPathComponent(fileName)
    }
    
    /// tracks.json が存在するかをバックグラウンドで確認する
    static func exists(at url: URL) async -> Bool {
        await Task.detached(priority: .utility) {
            FileManager.default.fileExists(atPath: url.path)
        }.value
    }
    
    /// tracks.json を UTF-8 テキストとして読み込む
    static func read(from url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }
    
    /// JSON テキストを指定フォルダの tracks.json へ書き出す（既存ファイルは上書き）
    static func write(_ content: String, toDirectory directory: URL) throws -> TracksJSONSaveResult {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TracksJSONServiceError.emptyContent
        }
        guard let data = content.data(using: .utf8) else {
            throw TracksJSONServiceError.utf8EncodingFailed
        }
        let outputURL = directory.appendingPathComponent(fileName)
        let existed = FileManager.default.fileExists(atPath: outputURL.path)
        try data.write(to: outputURL, options: .atomic)
        return TracksJSONSaveResult(url: outputURL, overwritten: existed)
    }
}
