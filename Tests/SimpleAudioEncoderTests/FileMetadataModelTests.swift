//
//  FileMetadataModelTests.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import XCTest
@testable import SimpleAudioEncoder

final class FileMetadataModelTests: XCTestCase {
    /// 自動取得のあと、一覧をクリアせずに次のアルバムを読み込んでも、前のアルバムの情報が入らない
    func testIdentifiedMetadataIsNotCarriedOverToNextAlbum() throws {
        var model = FileMetadataModel()
        load("A", into: &model)
        var identified = try XCTUnwrap(model.albumMetadata)
        identified.album = "A (identified)"
        model.applyIdentifiedMetadata(identified)
        XCTAssertEqual(model.albumMetadata?.album, "A (identified)")
        
        load("B", into: &model)
        XCTAssertEqual(model.albumMetadata?.album, "B")
        XCTAssertEqual(model.albumMetadata?.tracks.map(\.title), ["B 1", "B 2", "B 3"])
    }
    
    private func load(_ album: String, into model: inout FileMetadataModel) {
        let files = (1...3).map { (number: Int) in
            LoadedAudioFile(
                url: URL(fileURLWithPath: "/\(album)/\(number).flac"),
                format: .flac,
                duration: 200,
                metadata: ExtractedTrackMetadata(trackNumber: number, title: "\(album) \(number)", album: album)
            )
        }
        let carryOver = model.beginLoading(candidates: files.map { .init(url: $0.url, tentativeFormat: $0.format) })
        _ = model.finishLoading(loadedFiles: files, carryOver: carryOver)
    }
}
