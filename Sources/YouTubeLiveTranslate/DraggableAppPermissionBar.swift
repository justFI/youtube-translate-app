import AppKit
import SwiftUI

/// Native AppKit drag handle that puts the real `.app` file URL on the drag pasteboard,
/// so macOS System Settings (Screen & System Audio Recording / Microphone) accepts dropping it directly.
struct NativeAppDragHandle: NSViewRepresentable {
    let appURL: URL
    let title: String
    let subtitle: String

    func makeNSView(context: Context) -> DraggableAppBarNSView {
        let view = DraggableAppBarNSView(appURL: appURL, title: title, subtitle: subtitle)
        return view
    }

    func updateNSView(_ nsView: DraggableAppBarNSView, context: Context) {
        nsView.appURL = appURL
        nsView.titleText = title
        nsView.subtitleText = subtitle
        nsView.needsDisplay = true
    }
}

final class DraggableAppBarNSView: NSView, NSDraggingSource {
    var appURL: URL
    var titleText: String
    var subtitleText: String

    private var isHovered = false
    private var isDraggingNow = false
    private var mouseDownEvent: NSEvent?
    private var trackingArea: NSTrackingArea?

    init(appURL: URL, title: String, subtitle: String) {
        self.appURL = appURL
        self.titleText = title
        self.subtitleText = subtitle
        super.init(frame: .zero)
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 48)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isDraggingNow ? .closedHand : .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downEvent = mouseDownEvent else { return }
        let dx = abs(event.locationInWindow.x - downEvent.locationInWindow.x)
        let dy = abs(event.locationInWindow.y - downEvent.locationInWindow.y)
        guard dx > 2 || dy > 2 else { return }

        mouseDownEvent = nil
        isDraggingNow = true
        window?.invalidateCursorRects(for: self)

        let draggingItem = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 48, height: 48)

        let localPoint = convert(event.locationInWindow, from: nil)
        let dragRect = NSRect(x: localPoint.x - 24, y: localPoint.y - 24, width: 48, height: 48)
        draggingItem.setDraggingFrame(dragRect, contents: icon)

        beginDraggingSession(with: [draggingItem], event: downEvent, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        isDraggingNow = false
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .outsideApplication:
            return [.copy, .link, .generic]
        case .withinApplication:
            return [.copy]
        @unknown default:
            return [.copy]
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDraggingNow = false
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)

        let bgColor: NSColor = isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.14)
            : NSColor.controlAccentColor.withAlphaComponent(0.08)
        bgColor.setFill()
        path.fill()

        let strokeColor: NSColor = isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.85)
            : NSColor.controlAccentColor.withAlphaComponent(0.45)
        strokeColor.setStroke()
        path.lineWidth = 1.4
        let dash: [CGFloat] = [5, 3]
        path.setLineDash(dash, count: 2, phase: 0)
        path.stroke()

        // Grip dots on the left
        let gripColor = NSColor.secondaryLabelColor.withAlphaComponent(0.75)
        gripColor.setFill()
        for row in 0..<3 {
            for col in 0..<2 {
                let dotRect = NSRect(
                    x: 12 + CGFloat(col) * 5,
                    y: rect.midY - 7 + CGFloat(row) * 5,
                    width: 2.6,
                    height: 2.6
                )
                NSBezierPath(ovalIn: dotRect).fill()
            }
        }

        // App icon
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        let iconRect = NSRect(x: 28, y: rect.midY - 14, width: 28, height: 28)
        icon.draw(in: iconRect)

        // Title & subtitle
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let titleStr = NSAttributedString(string: titleText, attributes: titleAttrs)
        let subStr = NSAttributedString(string: subtitleText, attributes: subAttrs)

        let textX: CGFloat = 64
        titleStr.draw(at: NSPoint(x: textX, y: rect.midY + 1))
        subStr.draw(at: NSPoint(x: textX, y: rect.midY - 14))

        // Right-side pill hint
        let pillText = NSAttributedString(
            string: "按住拖走 ↗",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.controlAccentColor
            ]
        )
        let pillSize = pillText.size()
        let pillRect = NSRect(
            x: rect.maxX - pillSize.width - 22,
            y: rect.midY - (pillSize.height + 8) / 2,
            width: pillSize.width + 14,
            height: pillSize.height + 8
        )
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
        NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
        pillPath.fill()
        pillText.draw(at: NSPoint(x: pillRect.minX + 7, y: pillRect.minY + 4))
    }
}

struct PermissionDragCardView: View {
    @ObservedObject var viewModel: AppViewModel
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: viewModel.hasScreenCapturePermission ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                    .foregroundColor(viewModel.hasScreenCapturePermission ? .green : .orange)
                Text("系统权限快捷添加")
                    .font(.system(size: 12.5, weight: .semibold))

                Text(viewModel.hasScreenCapturePermission ? "系统声音权限已开启" : "尚未开启系统声音权限")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((viewModel.hasScreenCapturePermission ? Color.green : Color.orange).opacity(0.14))
                    .foregroundColor(viewModel.hasScreenCapturePermission ? .green : .orange)
                    .clipShape(Capsule())

                Spacer()

                Button("打开屏幕与系统音频录制") {
                    viewModel.openScreenRecordingSettings()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)

                Button("打开麦克风设置") {
                    viewModel.openMicrophoneSettings()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)

                if !compact {
                    Button("在访达中显示") {
                        viewModel.revealAppInFinder()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
            }

            NativeAppDragHandle(
                appURL: viewModel.currentAppBundleURL,
                title: "拖动此条，直接拖进「系统设置」的权限列表",
                subtitle: "先点右侧按钮打开对应设置页，再把这条拖进去，最后打开开关即可"
            )
            .frame(height: 48)
        }
        .padding(.horizontal, compact ? 16 : 0)
        .padding(.vertical, compact ? 10 : 4)
    }
}
