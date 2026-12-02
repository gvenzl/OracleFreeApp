import AppKit
import SwiftUI

public extension View {
    func oracleFreeDynamicWindowSizing() -> some View {
        modifier(OracleFreeDynamicWindowSizingModifier())
    }
}

private struct OracleFreeDynamicWindowSizingModifier: ViewModifier {
    @State private var visibleScreenSize: CGSize?

    func body(content: Content) -> some View {
        OracleFreeBoundedScrollView(
            maximumSize: OracleFreeWindowConfiguration.maximumContentSize(
                forScreenVisibleSize: visibleScreenSize ?? NSScreen.main?.visibleFrame.size
                    ?? CGSize(width: 1_024, height: 768)
            ),
            resizesWindow: true
        ) {
            content
        }
        .background(OracleFreeWindowProbe(onScreenSizeChange: { visibleScreenSize = $0 }))
    }
}

struct OracleFreeBoundedScrollView<Content: View>: View {
    @State private var measuredSize: CGSize?

    let maximumSize: CGSize
    var resizesWindow = false
    @ViewBuilder let content: Content

    private var viewportSize: CGSize? {
        guard let measuredSize else { return nil }
        if resizesWindow {
            return OracleFreeWindowConfiguration.targetContentSize(
                forMeasuredContentSize: measuredSize,
                maximumContentSize: maximumSize
            )
        }
        return CGSize(
            width: min(ceil(measuredSize.width), maximumSize.width),
            height: min(ceil(measuredSize.height), maximumSize.height)
        )
    }

    var body: some View {
        let viewport = viewportSize
        ScrollView([.horizontal, .vertical]) {
            OracleFreeFittingWidthLayout(maximumWidth: maximumSize.width) {
                content
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                guard size.width > 0, size.height > 0 else { return }
                measuredSize = size
            }
        }
        .defaultScrollAnchor(.topLeading)
        .frame(
            idealWidth: viewport?.width, maxWidth: viewport?.width ?? maximumSize.width,
            idealHeight: viewport?.height, maxHeight: viewport?.height ?? maximumSize.height,
            alignment: .topLeading
        )
        .background {
            if resizesWindow {
                OracleFreeWindowProbe(targetContentSize: viewport)
            }
        }
    }
}

// Measure one child at its ideal size unless it needs a screen-width proposal to wrap.
struct OracleFreeFittingWidthLayout: Layout {
    let maximumWidth: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(.unspecified)
        guard ideal.width > maximumWidth else { return ideal }
        let wrapped = child.sizeThatFits(ProposedViewSize(width: maximumWidth, height: nil))
        return CGSize(width: max(maximumWidth, wrapped.width), height: wrapped.height)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        subviews.first?.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: min(bounds.width, maximumWidth), height: nil)
        )
    }
}

struct OracleFreeWindowProbe: NSViewRepresentable {
    var targetContentSize: CGSize?
    var onScreenSizeChange: ((CGSize) -> Void)?

    func makeNSView(context: Context) -> ProbeView {
        ProbeView()
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.targetContentSize = targetContentSize
        nsView.onScreenSizeChange = onScreenSizeChange
        nsView.scheduleUpdate()
    }

    final class ProbeView: NSView {
        var targetContentSize: CGSize?
        var onScreenSizeChange: ((CGSize) -> Void)?
        private var lastScreenSize: CGSize?
        private var lastRequestedContentSize: CGSize?
        private var updateScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let notifications = NotificationCenter.default
            notifications.removeObserver(self)
            lastScreenSize = nil
            lastRequestedContentSize = nil
            guard let window else { return }
            notifications.addObserver(
                self, selector: #selector(scheduleUpdate),
                name: NSWindow.didChangeScreenNotification, object: window
            )
            notifications.addObserver(
                self, selector: #selector(scheduleUpdate),
                name: NSApplication.didChangeScreenParametersNotification, object: nil
            )
            scheduleUpdate()
        }

        @objc func scheduleUpdate() {
            guard !updateScheduled else { return }
            updateScheduled = true
            // SwiftUI state and the AppKit window must not be changed during a view update.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                updateScheduled = false
                updateWindow()
            }
        }

        private func updateWindow() {
            guard let window else { return }
            let visibleFrame = (window.sheetParent?.screen ?? window.screen)?.visibleFrame
            if let screenSize = visibleFrame?.size, lastScreenSize != screenSize {
                lastScreenSize = screenSize
                onScreenSizeChange?(screenSize)
            }
            guard let size = targetContentSize, size != lastRequestedContentSize else { return }
            lastRequestedContentSize = size
            window.contentMinSize = CGSize(
                width: min(size.width, OracleFreeWindowConfiguration.minimumWidth),
                height: min(size.height, OracleFreeWindowConfiguration.minimumHeight)
            )
            let current = window.contentRect(forFrameRect: window.frame).size
            guard abs(current.width - size.width) > 1 || abs(current.height - size.height) > 1 else { return }
            window.setContentSize(size)

            if let visibleFrame {
                let constrainedFrame = window.constrainFrameRect(window.frame, to: window.screen)
                let origin = CGPoint(
                    x: max(visibleFrame.minX, min(constrainedFrame.minX, visibleFrame.maxX - constrainedFrame.width)),
                    y: max(visibleFrame.minY, min(constrainedFrame.minY, visibleFrame.maxY - constrainedFrame.height))
                )
                if origin != window.frame.origin { window.setFrameOrigin(origin) }
            }
        }
    }
}
