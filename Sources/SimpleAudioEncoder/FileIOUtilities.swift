//
//  FileIOUtilities.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// 形式を問わない共通のファイル操作（変更範囲だけの上書き、一時ファイルからの安全な置き換え）
enum FileIOUtilities {
    /// original と updated（同一サイズ）を比較し、実際にバイトが異なる最小範囲だけを上書きする
    static func writeChangedRange(
        to handle: FileHandle,
        baseOffset: UInt64,
        original: Data,
        updated: Data
    ) throws {
        precondition(original.count == updated.count)
        let count = updated.count
        var firstDiff = 0
        while firstDiff < count && original[firstDiff] == updated[firstDiff] {
            firstDiff += 1
        }
        guard firstDiff < count else {
            return
        }
        var lastDiff = count - 1
        while lastDiff > firstDiff && original[lastDiff] == updated[lastDiff] {
            lastDiff -= 1
        }
        let slice = updated.subdata(in: firstDiff..<(lastDiff + 1))
        try handle.seek(toOffset: baseOffset + UInt64(firstDiff))
        try handle.write(contentsOf: slice)
        try handle.synchronize()
    }
    
    /// ローカル一時ファイルを使って対象ファイル（ネットワーク上を含む）を安全に配置・置換する
    static func replaceFileSafely(at destinationURL: URL, withLocalFileAt localTempURL: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            // 1. まず macOS 標準の安全な置換 (.itemReplacementDirectory + replaceItemAt) を試行
            do {
                let tempDir = try fileManager.url(
                    for: .itemReplacementDirectory,
                    in: .userDomainMask,
                    appropriateFor: destinationURL,
                    create: true
                )
                defer { try? fileManager.removeItem(at: tempDir) }
                
                let stagedURL = tempDir.appendingPathComponent(UUID().uuidString + "." + destinationURL.pathExtension)
                try fileManager.copyItem(at: localTempURL, to: stagedURL)
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: stagedURL)
                return
            } catch {
                // 2. 非対応の NAS 等で失敗した場合は同一フォルダの隠し一時ファイルへコピーし、POSIX rename で置換
                let parentDir = destinationURL.deletingLastPathComponent()
                let stagedURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")
                defer { try? fileManager.removeItem(at: stagedURL) }
                try fileManager.copyItem(at: localTempURL, to: stagedURL)
                let result = stagedURL.withUnsafeFileSystemRepresentation { srcPath in
                    destinationURL.withUnsafeFileSystemRepresentation { dstPath in
                        guard let srcPath, let dstPath else { return Int32(-1) }
                        return Darwin.rename(srcPath, dstPath)
                    }
                }
                guard result == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                return
            }
        } else {
            let parentDir = destinationURL.deletingLastPathComponent()
            let stagedURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")
            defer { try? fileManager.removeItem(at: stagedURL) }
            try fileManager.copyItem(at: localTempURL, to: stagedURL)
            try fileManager.moveItem(at: stagedURL, to: destinationURL)
        }
    }
}
