import SwiftUI

/// Locates the hinge when a foldable (iPhone Duo) is open in book posture.
enum ReaderFold {
    /// The horizontal span covered by an active, vertical division, including
    /// its margins, in the geometry's local coordinates. Nil on devices or
    /// postures without one, such as a closed Duo or tabletop (horizontal fold).
    static func vertical(in geometry: GeometryProxy) -> ClosedRange<CGFloat>? {
        guard #available(iOS 27.1, *) else { return nil }
        let bounds = CGRect(origin: .zero, size: geometry.size)
        guard let region = geometry.reservedRegions(kind: .division).first(where: {
            $0.isActive && $0.frame.height > $0.frame.width
        }) else { return nil }
        let frame = region.frame.intersection(bounds)
        guard !frame.isNull, frame.width > 0 else { return nil }
        let leading = max(0, frame.minX - region.margins.leading)
        let trailing = min(bounds.width, frame.maxX + region.margins.trailing)
        guard leading > 0, trailing < bounds.width else { return nil }
        return leading...trailing
    }
}

/// Puts the book on the screen before the hinge and a companion panel on the
/// screen after it. Without a vertical hinge (or when disabled) the book fills
/// the space. The reader keeps its identity either way, so toggling never
/// reloads the book; only its width changes.
struct ReaderCompanionLayout<Reader: View, Panel: View>: View {
    let isEnabled: Bool
    private let reader: Reader
    private let panel: Panel

    init(isEnabled: Bool, @ViewBuilder reader: () -> Reader, @ViewBuilder panel: () -> Panel) {
        self.isEnabled = isEnabled
        self.reader = reader()
        self.panel = panel()
    }

    var body: some View {
        GeometryReader { geometry in
            let fold = isEnabled ? ReaderFold.vertical(in: geometry) : nil
            HStack(spacing: 0) {
                reader
                    .frame(width: fold?.lowerBound ?? geometry.size.width)

                if let fold {
                    Color.clear
                        .frame(width: fold.upperBound - fold.lowerBound)
                        .accessibilityHidden(true)

                    panel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
    }
}
