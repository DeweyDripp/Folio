import SwiftUI

// MARK: - Shared lists (used by the reader menu and the second-screen panel)

struct ReaderContentsList: View {
    let chapters: [ReaderChapter]
    let currentChapterID: String?
    let select: (ReaderChapter) -> Void

    var body: some View {
        if chapters.isEmpty {
            Text("No table of contents available")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
        } else {
            ForEach(chapters) { chapter in
                let isCurrent = chapter.id == currentChapterID
                Button {
                    select(chapter)
                } label: {
                    HStack(spacing: 8) {
                        Text(chapter.title)
                            .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if isCurrent {
                            Image(systemName: "book.fill")
                                .font(.caption)
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(isCurrent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                    .padding(.leading, CGFloat(chapter.depth) * 16)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id(chapter.id)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
    }
}

struct ReaderBookmarksList: View {
    @ObservedObject var bookmarks: ReaderBookmarkStore
    let select: (ReaderBookmark) -> Void

    var body: some View {
        if bookmarks.bookmarks.isEmpty {
            Text("No bookmarks yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
        } else {
            ForEach(bookmarks.bookmarks) { bookmark in
                HStack(spacing: 8) {
                    Button {
                        select(bookmark)
                    } label: {
                        Label(bookmark.title, systemImage: "bookmark.fill")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        bookmarks.remove(bookmark)
                    } label: {
                        Image(systemName: "trash")
                            .frame(width: 30, height: 30)
                    }
                    .accessibilityLabel("Delete bookmark \(bookmark.title)")
                }
                .font(.subheadline)
                .padding(.vertical, 4)
            }
        }
    }
}

struct ReaderHighlightsList: View {
    @ObservedObject var highlights: ReaderHighlightStore
    let select: (ReaderHighlight) -> Void
    let edit: (ReaderHighlight) -> Void

    var body: some View {
        if highlights.highlights.isEmpty {
            ContentUnavailableView(
                "No Highlights Yet",
                systemImage: "text.badge.plus",
                description: Text("Select text in the book, then choose Highlight.")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        } else {
            ForEach(highlights.highlights) { highlight in
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(highlight.color.swiftUIColor)
                        .frame(width: 5)

                    Button {
                        select(highlight)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(highlight.text)
                                .font(.subheadline)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if !highlight.note.isEmpty {
                                Label(highlight.note, systemImage: "note.text")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Menu {
                        Button {
                            edit(highlight)
                        } label: {
                            Label("Edit Note", systemImage: "square.and.pencil")
                        }

                        Button(role: .destructive) {
                            highlights.remove(highlight)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 30, height: 30)
                    }
                    .accessibilityLabel("Actions for highlight")
                }
                .padding(.vertical, 5)
            }
        }
    }
}

// MARK: - Second-screen panel

/// Shown on the second screen of a Duo in book posture: the book stays on one
/// screen while contents, bookmarks, and highlights stay open on the other.
struct ReaderCompanionPanel: View {
    enum Tab: String, CaseIterable, Identifiable {
        case contents, bookmarks, highlights
        var id: Self { self }
        var title: String {
            switch self {
            case .contents: "Contents"
            case .bookmarks: "Bookmarks"
            case .highlights: "Highlights"
            }
        }
    }

    @ObservedObject var settings: ReaderSettings
    @ObservedObject var bookmarks: ReaderBookmarkStore
    @ObservedObject var highlights: ReaderHighlightStore
    let supportsHighlights: Bool
    let chapters: [ReaderChapter]
    let currentChapterID: String?
    let currentLocationTitle: String
    let progressFraction: Double
    let isCurrentLocationBookmarked: Bool
    let selectChapter: (ReaderChapter) -> Void
    let selectBookmark: (ReaderBookmark) -> Void
    let toggleCurrentBookmark: () -> Void
    let selectHighlight: (ReaderHighlight) -> Void
    let editHighlight: (ReaderHighlight) -> Void

    @AppStorage("reader-companion-tab") private var storedTab = Tab.contents.rawValue

    private var tabs: [Tab] {
        supportsHighlights ? Tab.allCases : [.contents, .bookmarks]
    }

    private var tab: Tab {
        let selected = Tab(rawValue: storedTab) ?? .contents
        return tabs.contains(selected) ? selected : .contents
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Panel", selection: Binding(get: { tab }, set: { storedTab = $0.rawValue })) {
                ForEach(tabs) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.top, 12)

            locationSummary
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        switch tab {
                        case .contents:
                            ReaderContentsList(
                                chapters: chapters,
                                currentChapterID: currentChapterID,
                                select: selectChapter
                            )
                        case .bookmarks:
                            bookmarkHeader
                            ReaderBookmarksList(bookmarks: bookmarks, select: selectBookmark)
                        case .highlights:
                            ReaderHighlightsList(
                                highlights: highlights,
                                select: selectHighlight,
                                edit: editHighlight
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
                .onAppear { scrollToCurrentChapter(proxy, animated: false) }
                .onChange(of: currentChapterID) { _, _ in scrollToCurrentChapter(proxy, animated: true) }
                .onChange(of: storedTab) { _, _ in scrollToCurrentChapter(proxy, animated: false) }
            }
        }
        .foregroundStyle(settings.theme.textColor)
        .background {
            ZStack {
                settings.theme.backgroundColor
                settings.theme.textColor.opacity(0.035)
            }
            .ignoresSafeArea()
        }
    }

    private var locationSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(currentLocationTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(Int((min(1, max(0, progressFraction)) * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: min(1, max(0, progressFraction)))
        }
        .accessibilityElement(children: .combine)
    }

    private var bookmarkHeader: some View {
        Button(action: toggleCurrentBookmark) {
            Label(
                isCurrentLocationBookmarked ? "Remove Bookmark Here" : "Bookmark This Page",
                systemImage: isCurrentLocationBookmarked ? "bookmark.slash" : "bookmark.fill"
            )
            .font(.subheadline.weight(.semibold))
        }
        .padding(.bottom, 6)
    }

    private func scrollToCurrentChapter(_ proxy: ScrollViewProxy, animated: Bool) {
        guard tab == .contents, let currentChapterID else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(currentChapterID, anchor: .center) }
        } else {
            proxy.scrollTo(currentChapterID, anchor: .center)
        }
    }
}
