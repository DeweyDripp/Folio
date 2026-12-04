import Foundation
import UIKit

enum ImportedBookStore {
    nonisolated private static let libraryFileName = "ImportedBooks.json"
    private static let coverCache = NSCache<NSString, NSData>()
    private static let imageCache = NSCache<NSString, UIImage>()

    nonisolated static func load() throws -> [Book] {
        guard FileManager.default.fileExists(atPath: libraryURL.path) else {
            return []
        }

        var books: [Book]
        do {
            let data = try Data(contentsOf: libraryURL)
            books = try JSONDecoder().decode([Book].self, from: data)
        } catch {
            guard FileManager.default.fileExists(atPath: backupURL.path) else { throw error }
            let backupData = try Data(contentsOf: backupURL)
            books = try JSONDecoder().decode([Book].self, from: backupData)
            try backupData.write(to: libraryURL, options: .atomic)
        }
        var migratedLibrary = false

        // Older Folio versions embedded every cover inside ImportedBooks.json.
        // Move those images into their own files as the library is loaded.
        for index in books.indices {
            guard let coverData = books[index].coverData else { continue }
            let fileName = books[index].id.uuidString + ".jpg"
            try coverData.write(to: coversDirectory.appending(path: fileName), options: .atomic)
            books[index] = books[index].storingCover(in: fileName)
            migratedLibrary = true
        }

        // EPUB files are retained by Folio, so older imports can gain duplicate
        // detection without asking the reader to import them again.
        for index in books.indices {
            guard books[index].fingerprint == nil,
                  let fileName = books[index].fileName
            else {
                continue
            }
            let fileURL = booksDirectory.appending(path: fileName)
            guard let fingerprint = try? ImportedBookLoader.fingerprint(for: fileURL) else { continue }
            books[index] = books[index].storingFingerprint(fingerprint)
            migratedLibrary = true
        }

        if migratedLibrary {
            try save(books)
        }

        return books
    }

    nonisolated static func save(_ books: [Book]) throws {
        let data = try JSONEncoder().encode(books)
        if FileManager.default.fileExists(atPath: libraryURL.path) {
            let currentData = try Data(contentsOf: libraryURL)
            try currentData.write(to: backupURL, options: .atomic)
        }
        try data.write(to: libraryURL, options: .atomic)
    }

    /// True for a plain file name that cannot point outside Folio's folders.
    nonisolated static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.contains("\\")
            && !name.contains("\0")
    }

    static func clearCoverCaches() {
        coverCache.removeAllObjects()
        imageCache.removeAllObjects()
    }

    static func removeImportedFiles(for book: Book) throws {
        if let fileName = book.fileName, isSafeFileName(fileName) {
            try removeIfPresent(booksDirectory.appending(path: fileName))
        }

        if let coverFileName = book.coverFileName, isSafeFileName(coverFileName) {
            try removeIfPresent(coversDirectory.appending(path: coverFileName))
        }
        coverCache.removeObject(forKey: book.id.uuidString as NSString)
        imageCache.removeObject(forKey: book.id.uuidString as NSString)
    }

    static func coverImage(for book: Book) -> UIImage? {
        let key = book.id.uuidString as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        guard let data = coverData(for: book), let image = UIImage(data: data) else { return nil }
        imageCache.setObject(image, forKey: key)
        return image
    }

    static func coverData(for book: Book) -> Data? {
        if let coverData = book.coverData {
            return coverData
        }

        let cacheKey = book.id.uuidString as NSString
        if let cached = coverCache.object(forKey: cacheKey) {
            return cached as Data
        }

        guard let fileName = book.coverFileName,
              let data = try? Data(contentsOf: coversDirectory.appending(path: fileName))
        else {
            return nil
        }

        coverCache.setObject(data as NSData, forKey: cacheKey)
        return data
    }

    nonisolated static var booksDirectory: URL {
        directory(named: "Books")
    }

    nonisolated static var coversDirectory: URL {
        directory(named: "Covers")
    }

    nonisolated private static var libraryURL: URL {
        URL.documentsDirectory.appending(path: libraryFileName)
    }

    nonisolated private static var backupURL: URL {
        URL.documentsDirectory.appending(path: "ImportedBooks.backup.json")
    }

    nonisolated private static func directory(named name: String) -> URL {
        let url = URL.documentsDirectory.appending(path: name, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            assertionFailure("Folio could not create its \(name) directory: \(error)")
        }
        return url
    }

    nonisolated private static func removeIfPresent(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
