import Foundation
import Testing
@testable import Folio

struct FolioBackupArchiveTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "FolioArchiveTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func archiveRoundTripsManifestAndFiles() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = directory.appending(path: "first.bin")
        let second = directory.appending(path: "second.bin")
        let firstBytes = Data((0..<3_000_000).map { UInt8($0 % 251) }) // spans several copy chunks
        let secondBytes = Data("cover".utf8)
        try firstBytes.write(to: first)
        try secondBytes.write(to: second)

        let manifest = Data(#"{"hello":"world"}"#.utf8)
        let archive = directory.appending(path: "backup.foliobackup")
        try FolioBackupArchive.write(
            manifest: manifest,
            files: [(first, UInt64(firstBytes.count)), (second, UInt64(secondBytes.count))],
            to: archive
        )

        #expect(try FolioBackupArchive.isArchive(at: archive))
        let (readManifest, dataStart) = try FolioBackupArchive.readManifest(at: archive)
        #expect(readManifest == manifest)

        let outFirst = directory.appending(path: "out-first.bin")
        let outSecond = directory.appending(path: "out-second.bin")
        try FolioBackupArchive.extract([
            (offset: dataStart, length: UInt64(firstBytes.count), destination: outFirst),
            (offset: dataStart + UInt64(firstBytes.count), length: UInt64(secondBytes.count), destination: outSecond)
        ], from: archive)

        #expect(try Data(contentsOf: outFirst) == firstBytes)
        #expect(try Data(contentsOf: outSecond) == secondBytes)
    }

    @Test func extractRejectsEntriesPastTheEndOfTheFile() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let archive = directory.appending(path: "backup.foliobackup")
        try FolioBackupArchive.write(manifest: Data("{}".utf8), files: [], to: archive)
        let (_, dataStart) = try FolioBackupArchive.readManifest(at: archive)

        #expect(throws: FolioBackupError.self) {
            try FolioBackupArchive.extract(
                [(offset: dataStart, length: 10, destination: directory.appending(path: "out"))],
                from: archive
            )
        }
    }

    @Test func legacyJSONIsNotMistakenForAnArchive() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let json = directory.appending(path: "old.json")
        try Data(#"{"createdAt":0}"#.utf8).write(to: json)
        #expect(try FolioBackupArchive.isArchive(at: json) == false)
    }

    @Test func fileNameValidationRejectsPathTraversal() {
        #expect(ImportedBookStore.isSafeFileName("3F2A.epub"))
        #expect(!ImportedBookStore.isSafeFileName(""))
        #expect(!ImportedBookStore.isSafeFileName(".."))
        #expect(!ImportedBookStore.isSafeFileName("../../Library/Preferences/x.plist"))
        #expect(!ImportedBookStore.isSafeFileName("Books/x.epub"))
    }
}
