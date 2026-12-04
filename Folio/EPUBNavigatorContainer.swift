import ReadiumNavigator
import ReadiumShared
import SwiftUI
import UIKit

/// Bridges Readium's UIKit navigator into Folio's SwiftUI reader.
struct EPUBNavigatorContainer: UIViewControllerRepresentable {
    let navigator: EPUBNavigatorViewController
    @ObservedObject var settings: ReaderSettings
    let layout: ReaderLayout
    let onHighlightSelection: (Locator) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> EPUBHostViewController {
        EPUBHostViewController(
            navigator: navigator,
            onHighlightSelection: onHighlightSelection,
            usesPageTurnAnimation: settings.usesPageTurnAnimation
        )
    }

    func updateUIViewController(_ viewController: EPUBHostViewController, context: Context) {
        viewController.onHighlightSelection = onHighlightSelection
        viewController.usesPageTurnAnimation = settings.usesPageTurnAnimation
        viewController.paperColor = UIColor(settings.theme.backgroundColor)
        let showsTwoPages = layout.showsTwoPages
        let signature = [
            String(showsTwoPages),
            settings.theme.rawValue,
            settings.fontIdentifier,
            String(settings.fontScale),
            String(settings.lineHeight),
            String(settings.pageMargins),
            String(settings.usesPublisherStyles)
        ].joined(separator: "|")

        guard context.coordinator.settingsSignature != signature else { return }
        if context.coordinator.settingsSignature != nil {
            viewController.keepLocationThroughRelayout()
        }
        context.coordinator.settingsSignature = signature

        navigator.submitPreferences(
            EPUBPreferences(
                columnCount: showsTwoPages ? .two : .one,
                // Readium advances by exactly one viewport width per turn.
                // A custom CSS column gap would accumulate as horizontal drift.
                columnGap: 0,
                fontFamily: settings.readiumFont,
                fontSize: settings.fontScale,
                lineHeight: settings.lineHeight,
                pageMargins: settings.pageMargins,
                publisherStyles: settings.usesPublisherStyles,
                scroll: false,
                spread: navigator.publication.epubSpread(showsTwoPages: showsTwoPages),
                theme: settings.theme.readiumTheme
            )
        )
    }

    final class Coordinator {
        var settingsSignature: String?
    }
}

extension Notification.Name {
    static let folioEPUBLocationDidChange = Notification.Name("FolioEPUBLocationDidChange")
}

extension Publication {
    /// Readium's `spread` only pairs resources in fixed-layout books, and
    /// changing it makes the navigator throw away and reload every web view.
    /// Reflowable books get their two pages from `columnCount`, which is a live
    /// CSS change, so they keep a constant spread and the Duo can open and
    /// close without reloading the book.
    func epubSpread(showsTwoPages: Bool) -> Spread {
        guard metadata.layout == .fixed else { return .never }
        return showsTwoPages ? .always : .never
    }
}

extension ReaderTheme {
    var readiumTheme: ReadiumNavigator.Theme {
        switch self {
        case .light: .light
        case .sepia: .sepia
        case .dark: .dark
        }
    }
}

extension ReaderSettings {
    var readiumFont: ReadiumNavigator.FontFamily {
        if let customFontName {
            return ReadiumNavigator.FontFamily(rawValue: customFontName)
        }

        return switch font {
        case .serif: ReadiumNavigator.FontFamily.serif
        case .sansSerif: ReadiumNavigator.FontFamily.sansSerif
        case .athelas: ReadiumNavigator.FontFamily.athelas
        case .openDyslexic: ReadiumNavigator.FontFamily.openDyslexic
        }
    }
}

final class EPUBHostViewController: PaperTurnController {
    private let navigator: EPUBNavigatorViewController
    var onHighlightSelection: (Locator) -> Void

    init(
        navigator: EPUBNavigatorViewController,
        onHighlightSelection: @escaping (Locator) -> Void,
        usesPageTurnAnimation: Bool
    ) {
        self.navigator = navigator
        self.onHighlightSelection = onHighlightSelection
        super.init(nibName: nil, bundle: nil)
        self.usesPageTurnAnimation = usesPageTurnAnimation
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Relayout (Duo fold, rotation, second-screen panel)

    private var lastLayoutSize: CGSize = .zero
    private var relayoutAnchor: Locator?
    private var relayoutRestore: Task<Void, Never>?
    private var locationObserver: NSObjectProtocol?

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let size = view.bounds.size
        guard size != lastLayoutSize else { return }
        if lastLayoutSize != .zero {
            keepLocationThroughRelayout()
        }
        lastLayoutSize = size
    }

    /// The web view reflows in place when its width or column count changes,
    /// but WebKit keeps the old scroll offset, which lands on the wrong page.
    /// Return to the text the reader was on once the reflow settles: a scroll
    /// inside the loaded resource, not a reload.
    func keepLocationThroughRelayout() {
        if relayoutAnchor == nil {
            relayoutAnchor = navigator.currentLocation
        }
        relayoutRestore?.cancel()
        relayoutRestore = Task { @MainActor [weak self] in
            // The first pass lands as soon as the web view has its new width;
            // later passes re-align once a column-count CSS change (applied
            // asynchronously inside the page) has reflowed too. Delays are
            // cumulative: 50, 150 and 300 ms after the change.
            for delay in [50, 100, 150] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, !Task.isCancelled, let anchor = self.relayoutAnchor else { return }
                await self.restore(anchor)
            }
            guard let self, !Task.isCancelled else { return }
            self.relayoutAnchor = nil
            await self.recordTextAnchor()
        }
    }

    /// Remembers the first line of text on screen as a live DOM range. The
    /// page has already reflowed by the time a resize reaches this controller,
    /// so the anchor is recorded whenever a page turn settles instead.
    private func recordTextAnchor() async {
        guard relayoutAnchor == nil else { return }
        _ = await navigator.evaluateJavaScript(Self.recordAnchorScript)
    }

    private func restore(_ anchor: Locator) async {
        let paginated = navigator.publication.metadata.layout != .fixed
            && navigator.publication.metadata.readingProgression != .rtl
        guard paginated else {
            _ = await navigator.go(to: anchor, options: NavigatorGoOptions(animated: false))
            return
        }

        // Readium's own scroll-to-progression snaps with a page width it caches
        // until its resize observer fires, so right after a resize it can stop
        // part-way through a column. Scroll to the page holding the recorded
        // text, or failing that the saved progression, with the current width.
        if case .success(let moved as Bool) = await navigator.evaluateJavaScript(Self.restoreAnchorScript), moved {
            return
        }
        if
            let progression = anchor.locations.progression,
            let current = navigator.currentLocation,
            current.href.isEquivalentTo(anchor.href),
            case .success(let moved as Bool) = await navigator.evaluateJavaScript(Self.scrollToProgressionScript(progression)),
            moved
        {
            return
        }
        _ = await navigator.go(to: anchor, options: NavigatorGoOptions(animated: false))
    }

    private static let recordAnchorScript = """
    (function () {
      var w = window.innerWidth, h = window.innerHeight;
      var ys = [0.06, 0.12, 0.2, 0.3, 0.45, 0.6, 0.75], xs = [0.08, 0.16, 0.3];
      for (var i = 0; i < ys.length; i++) {
        for (var j = 0; j < xs.length; j++) {
          var r = document.caretRangeFromPoint(w * xs[j], h * ys[i]);
          if (r && r.startContainer && r.startContainer.nodeType === 3) {
            window.__folioAnchor = r;
            return true;
          }
        }
      }
      window.__folioAnchor = null;
      return false;
    })()
    """

    private static let restoreAnchorScript = """
    (function () {
      var a = window.__folioAnchor;
      if (!a || !a.startContainer || !a.startContainer.isConnected) { return false; }
      var node = a.startContainer, offset = a.startOffset;
      var probe = document.createRange();
      probe.setStart(node, offset);
      probe.setEnd(node, Math.min(node.length, offset + 1));
      var rects = probe.getClientRects();
      if (!rects.length) { return false; }
      var page = window.innerWidth, doc = document.scrollingElement;
      if (!(page > 0)) { return false; }
      var target = Math.floor((rects[0].left + window.scrollX + 1) / page) * page;
      doc.scrollLeft = Math.max(0, Math.min(target, doc.scrollWidth - page));
      return true;
    })()
    """

    private static func scrollToProgressionScript(_ progression: Double) -> String {
        """
        (function (p) {
          var page = window.innerWidth, doc = document.scrollingElement;
          if (!(page > 0)) { return false; }
          var target = Math.floor((doc.scrollWidth * p + 1) / page) * page;
          doc.scrollLeft = Math.max(0, Math.min(target, doc.scrollWidth - page));
          return true;
        })(\(progression))
        """
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        addChild(navigator)
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigator.view)
        navigator.didMove(toParent: self)

        locationObserver = NotificationCenter.default.addObserver(
            forName: .folioEPUBLocationDidChange,
            object: navigator,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.recordTextAnchor() }
            }
        }

        canTurnPage = { [weak navigator] in navigator?.currentSelection == nil }
        prepareTurn = { [weak self] left in
            guard let self, let original = navigator.currentLocation else { return nil }
            let forward = left == (navigator.publication.metadata.readingProgression != .rtl)
            guard await self.moveByPageOrChapter(forward: forward) else { return nil }
            return { [weak self] in
                guard let self else { return }
                _ = await self.navigator.go(to: original, options: NavigatorGoOptions(animated: false))
            }
        }
        navigator.addObserver(.tap { [weak self] event in
            guard let self, self.navigator.currentSelection == nil else { return false }
            let width = self.view.bounds.width
            if event.location.x < width * 0.2 {
                self.turnByTap(left: false)
                return true
            }
            if event.location.x > width * 0.8 {
                self.turnByTap(left: true)
                return true
            }
            return false
        })
    }

    private func moveByPageOrChapter(forward: Bool) async -> Bool {
        let options = NavigatorGoOptions(animated: false)
        let movedWithinChapter = forward
            ? await navigator.goForward(options: options)
            : await navigator.goBackward(options: options)

        if movedWithinChapter {
            return true
        }

        return await moveToAdjacentChapter(forward: forward, options: options)
    }

    private func moveToAdjacentChapter(forward: Bool, options: NavigatorGoOptions) async -> Bool {
        guard
            let currentLocation = navigator.currentLocation,
            let currentIndex = navigator.publication.readingOrder.firstIndexWithHREF(currentLocation.href)
        else {
            return false
        }

        let adjacentIndex = forward ? currentIndex + 1 : currentIndex - 1
        guard navigator.publication.readingOrder.indices.contains(adjacentIndex) else {
            return false
        }

        let adjacentLink = navigator.publication.readingOrder[adjacentIndex]
        let progression = forward ? 0.0 : 1.0
        let locator = Locator(
            href: adjacentLink.url(),
            mediaType: adjacentLink.mediaType ?? currentLocation.mediaType,
            title: adjacentLink.title,
            locations: Locator.Locations(progression: progression)
        )
        return await navigator.go(to: locator, options: options)
    }

    @objc func highlightSelection() {
        guard let selection = navigator.currentSelection else { return }
        onHighlightSelection(selection.locator)
        navigator.clearSelection()
    }
}

extension ReaderHighlightColor {
    var uiColor: UIColor {
        switch self {
        case .yellow: UIColor(red: 1, green: 0.82, blue: 0.2, alpha: 1)
        case .pink: UIColor(red: 1, green: 0.48, blue: 0.62, alpha: 1)
        case .green: UIColor(red: 0.42, green: 0.82, blue: 0.48, alpha: 1)
        case .blue: UIColor(red: 0.35, green: 0.66, blue: 1, alpha: 1)
        }
    }
}
