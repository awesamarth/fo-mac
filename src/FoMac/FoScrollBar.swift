import SwiftUI

/// A thin overlay scrollbar drawn in Fo's colours, used instead of the system scroller.
///
/// macOS shows a wide, always-on scroller with a track whenever a mouse is connected; it doesn't fit Fo's
/// panels. This one is a slim knob with no track: it appears while you scroll or hover the right edge, fades
/// out about a second later, widens on hover, and can be dragged.
struct FoScrollBar: ViewModifier {
    /// Pass the view's own `ScrollPosition` if it already has one; otherwise the bar keeps its own.
    var position: Binding<ScrollPosition>?
    /// Called when a knob drag starts (`true`) and ends (`false`), so a view can stop auto-following.
    var onDrag: ((Bool) -> Void)?

    @State private var own = ScrollPosition()
    @State private var metrics = Metrics()
    @State private var shown = false
    @State private var nearEdge = false
    @State private var overKnob = false
    @State private var dragStart: CGFloat?
    @State private var hideTask: Task<Void, Never>?

    private static let edgeInset: CGFloat = 3
    private static let endInset: CGFloat = 6
    private static let minKnob: CGFloat = 32
    private static let hoverZone: CGFloat = 16

    struct Metrics: Equatable {
        var offset: CGFloat = 0
        var content: CGFloat = 0
        var view: CGFloat = 0
        var width: CGFloat = 0
        var scrollable: Bool { content > view + 1 }
        var maxOffset: CGFloat { max(content - view, 0) }
    }

    func body(content: Content) -> some View {
        content
            .scrollIndicators(.never)
            .scrollPosition(position ?? $own)
            .onScrollGeometryChange(for: Metrics.self) { g in
                Metrics(offset: g.contentOffset.y + g.contentInsets.top,
                        content: g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom,
                        view: g.containerSize.height, width: g.containerSize.width)
            } action: { old, new in
                metrics = new
                // Show for scrolling, not for content growing underneath (e.g. a streaming reply).
                if abs(new.offset - old.offset) > 0.5, abs(new.content - old.content) < 0.5 { reveal() }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let near = point.x >= metrics.width - Self.hoverZone
                    if near != nearEdge { nearEdge = near; if near { reveal() } else { scheduleHide() } }
                case .ended:
                    if nearEdge { nearEdge = false; scheduleHide() }
                }
            }
            .overlay(alignment: .topTrailing) { knob }
    }

    @ViewBuilder private var knob: some View {
        if metrics.scrollable {
            let track = max(metrics.view - Self.endInset * 2, 0)
            let height = min(max(Self.minKnob, track * metrics.view / metrics.content), track)
            let travel = max(track - height, 1)
            let progress = metrics.maxOffset > 0 ? min(max(metrics.offset / metrics.maxOffset, 0), 1) : 0
            let active = overKnob || dragStart != nil
            Capsule()
                .fill(FoColors.text.opacity(active ? 0.42 : 0.24))
                .frame(width: active || nearEdge ? 8 : 6, height: height)
                // A wider invisible hit area makes the slim knob easy to grab.
                .frame(width: Self.hoverZone - Self.edgeInset, height: height, alignment: .trailing)
                .contentShape(Rectangle())
                .padding(.trailing, Self.edgeInset)
                .offset(y: Self.endInset + travel * progress)
                .opacity(shown || dragStart != nil ? 1 : 0)
                .allowsHitTesting(shown || dragStart != nil)
                .onHover { overKnob = $0; if $0 { reveal() } else { scheduleHide() } }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { drag in
                            if dragStart == nil { dragStart = metrics.offset; onDrag?(true) }
                            let target = (dragStart ?? 0) + drag.translation.height * metrics.maxOffset / travel
                            (position ?? $own).wrappedValue.scrollTo(y: min(max(target, 0), metrics.maxOffset))
                        }
                        .onEnded { _ in dragStart = nil; onDrag?(false); scheduleHide() }
                )
                .animation(.easeOut(duration: 0.12), value: active)
                .animation(.easeOut(duration: 0.12), value: nearEdge)
                .animation(.easeOut(duration: shown ? 0.1 : 0.35), value: shown)
                .accessibilityHidden(true)
        }
    }

    private func reveal() {
        shown = true
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.1))
            guard !Task.isCancelled, !nearEdge, !overKnob, dragStart == nil else { return }
            shown = false
        }
    }
}

extension View {
    /// Replaces the system scroller with Fo's thin overlay bar. Apply directly to a vertical `ScrollView`.
    func foScrollBar(position: Binding<ScrollPosition>? = nil, onDrag: ((Bool) -> Void)? = nil) -> some View {
        modifier(FoScrollBar(position: position, onDrag: onDrag))
    }
}
