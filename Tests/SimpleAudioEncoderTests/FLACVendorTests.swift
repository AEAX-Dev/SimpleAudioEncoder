//
//  FLACVendorTests.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import XCTest
@testable import SimpleAudioEncoder

final class FLACVendorTests: XCTestCase {
    /// 「FLAC+」と表示する vendor は、タグを適用しても引き継がれ、表示が変わらない
    func testFLACForAudioVendorsAreKeptAfterApplyingMetadata() async throws {
        for vendor in ["SimpleAudioEncoderEx", "SimpleDiscToFileEx"] {
            // 空き領域に収まる更新と、ファイルを作り直す更新の両方を確かめる
            for title in ["New", String(repeating: "N", count: 5000)] {
                let url = try makeFLAC(vendor: vendor)
                defer { try? FileManager.default.removeItem(at: url) }
                let before = try await load(url)
                XCTAssertTrue(before.isFLACForAudio, vendor)
                
                let result = try FLACMetadataCodec().applyMetadata(metadata(title: title), to: url, options: MetadataWriteOptions())
                XCTAssertEqual(result.usedInPlaceUpdate, title == "New")
                XCTAssertTrue(result.isFLACForAudio, vendor)
                
                let after = try await load(url)
                XCTAssertTrue(after.isFLACForAudio, vendor)
                XCTAssertEqual(after.metadata?.title, title)
                XCTAssertNotNil(try Data(contentsOf: url).range(of: Data(vendor.utf8)))
            }
        }
    }
    
    func testOtherVendorsAreNotFLACForAudio() async throws {
        for vendor in ["SimpleAudioEncoder", "SimpleDiscToFile", "SimpleDiscToFileEx2", "reference libFLAC 1.4.3"] {
            let url = try makeFLAC(vendor: vendor)
            defer { try? FileManager.default.removeItem(at: url) }
            let file = try await load(url)
            XCTAssertFalse(file.isFLACForAudio, vendor)
        }
    }
    
    private func load(_ url: URL) async throws -> LoadedAudioFile {
        guard case .loaded(let file) = await FLACMetadataCodec().loadFile(from: url) else {
            throw FLACMetadataError.writeFailed(url.lastPathComponent)
        }
        return file
    }
    
    private func metadata(title: String) throws -> ResolvedTrackMetadata {
        var album = AlbumMetadata.empty(trackCount: 1)
        album.tracks[0].title = title
        return try XCTUnwrap(album.resolvedTrack(atRow: 1))
    }
    
    /// メタデータブロックだけの FLAC（STREAMINFO・VORBIS_COMMENT・PADDING）
    private func makeFLAC(vendor: String) throws -> URL {
        func block(_ type: UInt8, _ payload: Data) -> Data {
            Data([type, UInt8(payload.count >> 16 & 0xFF), UInt8(payload.count >> 8 & 0xFF), UInt8(payload.count & 0xFF)]) + payload
        }
        // 44.1 kHz・2 ch・16 bit
        var streamInfo = Data(count: 34)
        streamInfo.replaceSubrange(10..<14, with: [0x0A, 0xC4, 0x42, 0xF0])
        let comments = FLACMetadataCodec.makeVorbisCommentPayload(comments: [(key: "TITLE", value: "Old")], vendor: vendor)
        let data = Data("fLaC".utf8) + block(0, streamInfo) + block(4, comments) + block(0x81, Data(count: 1024))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).flac")
        try data.write(to: url)
        return url
    }
}
