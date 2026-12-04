import SwiftUI

enum ReaderMenuSection {
    case appearance
    case navigation
    case highlights
}

struct ReaderMenuBar: View {
    @ObservedObject var settings: ReaderSettings
    @ObservedObject var bookmarks: ReaderBookmarkStore
    @ObservedObject var highlights: ReaderHighlightStore
    let supportsPublisherStyles: Bool
    let supportsHighlights: Bool
    let chapters: [ReaderChapter]
    var currentChapterID: String? = nil
    let currentLocationTitle: String
    let progressFraction: Double
    let isCurrentLocationBookmarked: Bool
    let selectChapter: (ReaderChapter) -> Void
    let selectBookmark: (ReaderBookmark) -> Void
    let toggleCurrentBookmark: () -> Void
    let selectHighlight: (ReaderHighlight) -> Void
    let editHighlight: (ReaderHighlight) -> Void
    let dismiss: () -> Void

    @State private var section: ReaderMenuSection = .appearance

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Reader Menu")
                    .font(.headline)

                Spacer()

                Button(action: dismiss) {
                    Image(systemName: "chevron.up")
                        .font(.headline)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Close reader menu")
            }

            HStack(spacing: 12) {
                sectionButton(title: "Appearance", systemImage: "textformat", section: .appearance)
                sectionButton(title: "Navigation", systemImage: "list.bullet", section: .navigation)

                if supportsHighlights {
                    sectionButton(title: "Highlights", systemImage: "highlighter", section: .highlights)
                }
            }

            Divider()

            switch section {
            case .appearance:
                ReaderAppearanceSettings(
                    settings: settings,
                    supportsPublisherStyles: supportsPublisherStyles
                )

            case .navigation:
                navigationPanel

            case .highlights:
                highlightsPanel
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .folioControlPanel()
    }

    private func sectionButton(
        title: String,
        systemImage: String,
        section targetSection: ReaderMenuSection
    ) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                section = targetSection
            }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.title3)
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .foregroundStyle(section == targetSection ? Color.accentColor : .secondary)
            .background(
                section == targetSection ? Color.accentColor.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 10)
            )
        }
        .buttonStyle(.plain)
    }

    private var navigationPanel: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(currentLocationTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text("\(Int((progressFraction * 100).rounded()))% complete")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer()
                }
                ProgressView(value: progressFraction)
                    .padding(.bottom, 8)

                HStack {
                    Label("Bookmarks", systemImage: "bookmark")
                        .font(.subheadline.weight(.semibold))

                    Spacer()

                    Button(action: toggleCurrentBookmark) {
                        Label(
                            isCurrentLocationBookmarked ? "Remove" : "Add",
                            systemImage: isCurrentLocationBookmarked ? "bookmark.slash" : "bookmark.fill"
                        )
                    }
                    .font(.subheadline)
                }

                ReaderBookmarksList(bookmarks: bookmarks, select: selectBookmark)

                Divider()
                    .padding(.vertical, 6)

                Label("Contents", systemImage: "list.bullet")
                    .font(.subheadline.weight(.semibold))

                ReaderContentsList(
                    chapters: chapters,
                    currentChapterID: currentChapterID,
                    select: selectChapter
                )
            }
        }
        .frame(maxHeight: 360)
    }

    private var highlightsPanel: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                Label("Highlights & Notes", systemImage: "highlighter")
                    .font(.subheadline.weight(.semibold))

                ReaderHighlightsList(
                    highlights: highlights,
                    select: selectHighlight,
                    edit: editHighlight
                )
            }
        }
        .frame(maxHeight: 360)
    }
}
