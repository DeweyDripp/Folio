import CoreTransferable
import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// Declared in Folio-Info.plist (UTExportedTypeDeclarations).
    static let folioBackup = UTType(exportedAs: "com.dewey.Folio.backup", conformingTo: .data)
}

/// Legacy single-JSON backup (books and covers embedded as base64).
/// Still readable so older backups can be restored.
struct FolioBackup: Codable {
    let createdAt: Date
    let books: [Book]
    let progress: [ReadingProgress]
    let bookmarks: [UUID: [ReaderBookmark]]
    let highlights: [UUID: [ReaderHighlight]]
    let bookFiles: [UUID: Data]
    let coverFiles: [UUID: Data]

    private enum CodingKeys: String, CodingKey {
        case createdAt, books, progress, bookmarks, highlights, bookFiles, coverFiles
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        books = try container.decode([Book].self, forKey: .books)
        progress = try container.decode([ReadingProgress].self, forKey: .progress)
        bookmarks = try container.decode([UUID: [ReaderBookmark]].self, forKey: .bookmarks)
        highlights = try container.decode([UUID: [ReaderHighlight]].self, forKey: .highlights)
        bookFiles = try container.decodeIfPresent([UUID: Data].self, forKey: .bookFiles) ?? [:]
        coverFiles = try container.decodeIfPresent([UUID: Data].self, forKey: .coverFiles) ?? [:]
    }
}

/// Metadata section of a `.foliobackup` archive. File bytes are stored
/// after it, unencoded, so neither export nor restore holds books in memory.
struct FolioBackupManifest: Codable {
    var version = FolioBackupArchive.version
    let createdAt: Date
    let books: [Book]
    let progress: [ReadingProgress]
    let bookmarks: [UUID: [ReaderBookmark]]
    let highlights: [UUID: [ReaderHighlight]]
    let files: [FolioBackupFileEntry]
}

struct FolioBackupFileEntry: Codable {
    enum Kind: String, Codable { case book, cover }
    let bookID: UUID
    let kind: Kind
    /// Byte offset relative to the start of the data section.
    let offset: UInt64
    let length: UInt64
}

/// A finished backup on disk, exported by file reference (never loaded into memory).
struct FolioBackupFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .folioBackup) { file in
            SentTransferredFile(file.url)
        }
        // The exporter crashes with an empty preferredFilename if none is supplied.
        .suggestedFileName { $0.url.lastPathComponent }
    }
}

@MainActor
enum FolioBackupService {
    static func makeBackup(books: [Book]) async throws -> URL {
        var entries: [FolioBackupFileEntry] = []
        var sources: [(URL, UInt64)] = []
        var offset: UInt64 = 0

        func add(_ book: Book, _ kind: FolioBackupFileEntry.Kind, name: String?, directory: URL) {
            guard let name, ImportedBookStore.isSafeFileName(name) else { return }
            let url = directory.appending(path: name)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber else { return }
            let length = size.uint64Value
            entries.append(FolioBackupFileEntry(bookID: book.id, kind: kind, offset: offset, length: length))
            sources.append((url, length))
            offset += length
        }

        for book in books {
            add(book, .book, name: book.fileName, directory: ImportedBookStore.booksDirectory)
            add(book, .cover, name: book.coverFileName, directory: ImportedBookStore.coversDirectory)
        }

        let manifest = FolioBackupManifest(
            createdAt: Date(),
            books: books,
            progress: Array(ReadingProgressStore.shared.entries.values),
            bookmarks: Dictionary(books.map { ($0.id, ReaderBookmarkStore(bookID: $0.id).bookmarks) }, uniquingKeysWith: { first, _ in first }),
            highlights: Dictionary(books.map { ($0.id, ReaderHighlightStore(bookID: $0.id).highlights) }, uniquingKeysWith: { first, _ in first }),
            files: entries
        )
        let manifestData = try JSONEncoder().encode(manifest)

        let directory = FileManager.default.temporaryDirectory.appending(path: "FolioBackups", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "Folio-Backup-\(Date().formatted(.iso8601.year().month().day())).foliobackup")

        try await Task.detached(priority: .userInitiated) {
            try FolioBackupArchive.write(manifest: manifestData, files: sources, to: url)
        }.value
        return url
    }

    /// Restores from a `.foliobackup` archive or a legacy JSON backup.
    /// Everything is validated and staged before the library is touched.
    static func restore(from url: URL) async throws {
        let staging = FileManager.default.temporaryDirectory.appending(path: "FolioRestore-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        let stagedBooks = staging.appending(path: "Books", directoryHint: .isDirectory)
        let stagedCovers = staging.appending(path: "Covers", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stagedBooks, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stagedCovers, withIntermediateDirectories: true)

        let books: [Book]
        let progress: [ReadingProgress]
        let bookmarks: [UUID: [ReaderBookmark]]
        let highlights: [UUID: [ReaderHighlight]]
        var stagedNames = Set<String>()

        let isArchive = try await Task.detached { try FolioBackupArchive.isArchive(at: url) }.value
        if isArchive {
            let (manifestData, dataStart) = try await Task.detached { try FolioBackupArchive.readManifest(at: url) }.value
            let manifest = try JSONDecoder().decode(FolioBackupManifest.self, from: manifestData)
            guard manifest.version <= FolioBackupArchive.version else { throw FolioBackupError.unsupportedVersion }
            try validate(manifest.books)

            let booksByID = Dictionary(manifest.books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var extractions: [(offset: UInt64, length: UInt64, destination: URL)] = []
            for entry in manifest.files {
                guard let book = booksByID[entry.bookID] else { continue }
                let name = entry.kind == .book ? book.fileName : book.coverFileName
                guard let name else { continue }
                let directory = entry.kind == .book ? stagedBooks : stagedCovers
                extractions.append((dataStart + entry.offset, entry.length, directory.appending(path: name)))
                if entry.kind == .book { stagedNames.insert(name) }
            }
            try await Task.detached(priority: .userInitiated) {
                try FolioBackupArchive.extract(extractions, from: url)
            }.value

            books = manifest.books
            progress = manifest.progress
            bookmarks = manifest.bookmarks
            highlights = manifest.highlights
        } else {
            let data = try await Task.detached { try Data(contentsOf: url, options: .mappedIfSafe) }.value
            let backup: FolioBackup
            do {
                backup = try JSONDecoder().decode(FolioBackup.self, from: data)
            } catch {
                throw FolioBackupError.notABackup
            }
            try validate(backup.books)
            for book in backup.books {
                if let name = book.fileName, let data = backup.bookFiles[book.id] {
                    try data.write(to: stagedBooks.appending(path: name), options: .atomic)
                    stagedNames.insert(name)
                }
                if let name = book.coverFileName, let data = backup.coverFiles[book.id] {
                    try data.write(to: stagedCovers.appending(path: name), options: .atomic)
                }
            }
            books = backup.books
            progress = backup.progress
            bookmarks = backup.bookmarks
            highlights = backup.highlights
        }

        // Every book that needs a file must get one from the backup or already have it.
        let missing = books.filter { book in
            guard let name = book.fileName else { return false }
            return !stagedNames.contains(name)
                && !FileManager.default.fileExists(atPath: ImportedBookStore.booksDirectory.appending(path: name).path)
        }
        guard missing.isEmpty else { throw FolioBackupError.missingFiles(missing.count) }

        // Commit: move staged files into place, then write the library data.
        try moveContents(of: stagedBooks, into: ImportedBookStore.booksDirectory)
        try moveContents(of: stagedCovers, into: ImportedBookStore.coversDirectory)
        try ImportedBookStore.save(books)
        ImportedBookStore.clearCoverCaches()
        ReadingProgressStore.shared.restore(progress)
        for (bookID, bookmarks) in bookmarks { ReaderBookmarkStore.restore(bookmarks, for: bookID) }
        for (bookID, highlights) in highlights { ReaderHighlightStore.restore(highlights, for: bookID) }
        NotificationCenter.default.post(name: .folioLibraryDidChange, object: nil)
    }

    /// Rejects backups whose file names could escape Folio's folders.
    private static func validate(_ books: [Book]) throws {
        for book in books {
            for name in [book.fileName, book.coverFileName].compactMap({ $0 }) {
                guard ImportedBookStore.isSafeFileName(name) else { throw FolioBackupError.unsafeFileName(name) }
            }
        }
    }

    private static func moveContents(of source: URL, into destination: URL) throws {
        let manager = FileManager.default
        for item in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            let target = destination.appending(path: item.lastPathComponent)
            if manager.fileExists(atPath: target.path) {
                _ = try manager.replaceItemAt(target, withItemAt: item)
            } else {
                try manager.moveItem(at: item, to: target)
            }
        }
    }
}

/// Binary layout: 8-byte magic, UInt64 (little-endian) manifest length,
/// manifest JSON, then the raw file bytes the manifest's entries point to.
nonisolated enum FolioBackupArchive {
    static let version = 2
    private static let magic = Data("FOLIOBK2".utf8)
    private static let chunkSize = 1 << 20

    static func isArchive(at url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: magic.count) == magic
    }

    static func write(manifest: Data, files: [(URL, UInt64)], to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: url)
        do {
            try output.write(contentsOf: magic)
            try output.write(contentsOf: withUnsafeBytes(of: UInt64(manifest.count).littleEndian) { Data($0) })
            try output.write(contentsOf: manifest)
            for (source, length) in files {
                let input = try FileHandle(forReadingFrom: source)
                defer { try? input.close() }
                try copy(length, from: input, to: output)
            }
            try output.close()
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Returns the manifest bytes and the absolute offset where file data begins.
    static func readManifest(at url: URL) throws -> (Data, UInt64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard try handle.read(upToCount: magic.count) == magic,
              let lengthData = try handle.read(upToCount: 8), lengthData.count == 8
        else { throw FolioBackupError.notABackup }
        let length = lengthData.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.littleEndian
        let fileSize = try handle.seekToEnd()
        let dataStart = UInt64(magic.count + 8) + length
        guard dataStart <= fileSize else { throw FolioBackupError.corrupt }
        try handle.seek(toOffset: UInt64(magic.count + 8))
        guard let manifest = try handle.read(upToCount: Int(length)), manifest.count == Int(length) else {
            throw FolioBackupError.corrupt
        }
        return (manifest, dataStart)
    }

    static func extract(_ items: [(offset: UInt64, length: UInt64, destination: URL)], from url: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let fileSize = try input.seekToEnd()
        for item in items {
            let (end, overflow) = item.offset.addingReportingOverflow(item.length)
            guard !overflow, end <= fileSize else { throw FolioBackupError.corrupt }
            guard FileManager.default.createFile(atPath: item.destination.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let output = try FileHandle(forWritingTo: item.destination)
            defer { try? output.close() }
            try input.seek(toOffset: item.offset)
            try copy(item.length, from: input, to: output)
        }
    }

    private static func copy(_ count: UInt64, from input: FileHandle, to output: FileHandle) throws {
        var remaining = count
        while remaining > 0 {
            try autoreleasepool {
                let chunk = try input.read(upToCount: Int(min(remaining, UInt64(chunkSize)))) ?? Data()
                guard !chunk.isEmpty else { throw FolioBackupError.corrupt }
                try output.write(contentsOf: chunk)
                remaining -= UInt64(chunk.count)
            }
        }
    }
}

nonisolated enum FolioBackupError: LocalizedError {
    case notABackup
    case unsupportedVersion
    case corrupt
    case unsafeFileName(String)
    case missingFiles(Int)

    var errorDescription: String? {
        switch self {
        case .notABackup:
            "That file isn’t a Folio backup."
        case .unsupportedVersion:
            "This backup was made by a newer version of Folio. Update Folio and try again."
        case .corrupt:
            "This backup is incomplete or damaged."
        case .unsafeFileName(let name):
            "This backup contains an invalid file name (\(name)) and wasn’t restored."
        case .missingFiles(let count):
            "\(count) book\(count == 1 ? "" : "s") in this backup \(count == 1 ? "is" : "are") missing \(count == 1 ? "its" : "their") file, so nothing was restored."
        }
    }
}

extension Notification.Name { static let folioLibraryDidChange = Notification.Name("folio-library-did-change") }
