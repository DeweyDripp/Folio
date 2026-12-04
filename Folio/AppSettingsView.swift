import SwiftUI
import UniformTypeIdentifiers

struct AppSettingsView: View {
    @StateObject private var readerSettings = ReaderSettings()
    @ObservedObject private var customFonts = CustomFontStore.shared
    @State private var showsFontImporter = false
    @State private var fontImportError: String?
    @AppStorage("library-sort") private var librarySort = LibrarySortOption.recent.rawValue
    @AppStorage("library-show-progress") private var showProgress = true
    @AppStorage("library-grid-size") private var gridSize = 0.0
    @AppStorage("metadata-auto-suggest") private var metadataAutoSuggest = false
    let books: [Book]
    @State private var backupError: String?
    @State private var backupFile: FolioBackupFile?
    @State private var showsBackupExporter = false
    @State private var showsBackupImporter = false
    @State private var pendingBackupURL: URL?
    @State private var showsRestoreConfirmation = false
    @State private var backupActivity: String?

    init(books: [Book] = []) { self.books = books }

    var body: some View {
        Form {
            Section {
                if customFonts.fonts.isEmpty {
                    Text("Imported fonts will appear in the reader’s font menu.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(customFonts.fonts) { font in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(font.displayName)
                                    .font(.custom(font.id, size: 19))
                                Text(font.id)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button(role: .destructive) {
                                if readerSettings.customFontName == font.id {
                                    readerSettings.fontIdentifier = ReaderFont.serif.rawValue
                                }
                                customFonts.remove(font)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .accessibilityLabel("Delete \(font.displayName)")
                        }
                    }
                }

                Button {
                    showsFontImporter = true
                } label: {
                    Label("Import Font", systemImage: "plus")
                }
            } header: {
                Text("Custom Fonts")
            } footer: {
                Text("Import OpenType or TrueType fonts you have permission to use.")
            }

            Section("Library") {
                Picker("Default sort", selection: $librarySort) {
                    ForEach(LibrarySortOption.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                Toggle("Show progress on book covers", isOn: $showProgress)
                HStack {
                    Text("Book size")
                    Slider(value: $gridSize, in: 0...1)
                }
            }

            Section("Reader Behavior") {
                Toggle("Keep screen awake while reading", isOn: $readerSettings.keepsScreenAwake)
                Toggle("Page-turn haptics", isOn: $readerSettings.usesPageTurnHaptics)
            }

            Section("Metadata") {
                Toggle("Suggest metadata after importing", isOn: $metadataAutoSuggest)
                Text("Folio will still ask you to choose the matching Open Library edition.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Backup") {
                Button {
                    Task { await exportBackup() }
                } label: {
                    Label("Export Library Backup", systemImage: "square.and.arrow.up")
                }
                .disabled(backupActivity != nil)
                Button { showsBackupImporter = true } label: {
                    Label("Import Library Backup", systemImage: "square.and.arrow.down")
                }
                .disabled(backupActivity != nil)
                if let backupActivity {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(backupActivity).foregroundStyle(.secondary)
                    }
                }
                Text("Includes books, metadata, reading progress, bookmarks, and highlights. Save it to Files or AirDrop it to another device.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("About") {
                LabeledContent("App", value: "Folio")
                LabeledContent("Reader", value: "Readium")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showsFontImporter,
            allowedContentTypes: [.font]
        ) { result in
            do {
                try customFonts.importFont(from: result.get())
            } catch {
                fontImportError = error.localizedDescription
            }
        }
        .alert("Couldn’t Import Font", isPresented: showsFontImportError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(fontImportError ?? "Please try another font file.")
        }
        .alert("Backup Problem", isPresented: Binding(get: { backupError != nil }, set: { if !$0 { backupError = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(backupError ?? "Please try again.") }
        .fileExporter(
            isPresented: $showsBackupExporter,
            item: backupFile,
            contentTypes: [.folioBackup],
            defaultFilename: backupFile?.url.lastPathComponent ?? "Folio-Backup.foliobackup"
        ) { result in
            if case .failure(let error) = result { backupError = error.localizedDescription }
            discardBackupFile()
        } onCancellation: {
            discardBackupFile()
        }
        .fileImporter(isPresented: $showsBackupImporter, allowedContentTypes: [.folioBackup, .json]) { result in
            Task { await stageBackupForRestore(result) }
        }
        .confirmationDialog("Restore Folio Backup?", isPresented: $showsRestoreConfirmation, titleVisibility: .visible) {
            Button("Restore and Replace Library", role: .destructive) {
                Task { await restorePendingBackup() }
            }
            Button("Cancel", role: .cancel) { discardPendingBackup() }
        } message: {
            Text("This replaces the current library metadata and reading data. Your original book files are not deleted.")
        }
    }

    private func exportBackup() async {
        backupActivity = "Preparing backup…"
        defer { backupActivity = nil }
        do {
            backupFile = FolioBackupFile(url: try await FolioBackupService.makeBackup(books: books))
            showsBackupExporter = true
        } catch {
            backupError = error.localizedDescription
        }
    }

    private func discardBackupFile() {
        if let url = backupFile?.url { try? FileManager.default.removeItem(at: url) }
        backupFile = nil
    }

    /// Copies the picked file into temporary storage (streamed by the file
    /// system, not loaded into memory) so it stays readable after the
    /// security-scoped access ends.
    private func stageBackupForRestore(_ result: Result<URL, Error>) async {
        backupActivity = "Reading backup…"
        defer { backupActivity = nil }
        do {
            let url = try result.get()
            let staged = FileManager.default.temporaryDirectory.appending(path: "Pending-\(UUID().uuidString)-\(url.lastPathComponent)")
            try await Task.detached(priority: .userInitiated) {
                let didStart = url.startAccessingSecurityScopedResource()
                defer { if didStart { url.stopAccessingSecurityScopedResource() } }
                try FileManager.default.copyItem(at: url, to: staged)
            }.value
            pendingBackupURL = staged
            showsRestoreConfirmation = true
        } catch {
            backupError = error.localizedDescription
        }
    }

    private func restorePendingBackup() async {
        guard let url = pendingBackupURL else { return }
        backupActivity = "Restoring backup…"
        defer {
            backupActivity = nil
            discardPendingBackup()
        }
        do {
            try await FolioBackupService.restore(from: url)
        } catch {
            backupError = error.localizedDescription
        }
    }

    private func discardPendingBackup() {
        if let url = pendingBackupURL { try? FileManager.default.removeItem(at: url) }
        pendingBackupURL = nil
    }

    private var showsFontImportError: Binding<Bool> {
        Binding(
            get: { fontImportError != nil },
            set: { if !$0 { fontImportError = nil } }
        )
    }
}
