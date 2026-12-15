import AppKit
import Combine
import SwiftUI

final class SubtitleOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class OverlayWindowController: NSObject, NSWindowDelegate {
    private var panel: SubtitleOverlayPanel?
    private weak var viewModel: AppViewModel?
    private var cancellables = Set<AnyCancellable>()

    func attach(to viewModel: AppViewModel) {
        self.viewModel = viewModel
        createPanelIfNeeded(viewModel: viewModel)

        viewModel.settings.$showFloatingOverlay
            .receive(on: RunLoop.main)
            .sink { [weak self] show in
                if show {
                    self?.showOverlay()
                } else {
                    self?.hideOverlay()
                }
            }
            .store(in: &cancellables)

        viewModel.settings.$overlayClickThrough
            .receive(on: RunLoop.main)
            .sink { [weak self] clickThrough in
                self?.panel?.ignoresMouseEvents = clickThrough
            }
            .store(in: &cancellables)

        if viewModel.settings.showFloatingOverlay {
            showOverlay()
        }
    }

    private func createPanelIfNeeded(viewModel: AppViewModel) {
        guard panel == nil else { return }

        let initialFrame = loadSavedFrame() ?? defaultFrame()
        let panel = SubtitleOverlayPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 420, height: 86)
        panel.maxSize = NSSize(width: 1400, height: 280)
        panel.ignoresMouseEvents = viewModel.settings.overlayClickThrough
        panel.delegate = self

        let hosting = NSHostingView(
            rootView: FloatingSubtitleView(viewModel: viewModel, settings: viewModel.settings)
        )
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting

        self.panel = panel
    }

    func showOverlay() {
        panel?.orderFrontRegardless()
    }

    func hideOverlay() {
        panel?.orderOut(nil)
    }

    func resetPosition() {
        panel?.setFrame(defaultFrame(), display: true, animate: true)
        saveFrame()
    }

    func windowDidMove(_ notification: Notification) {
        saveFrame()
    }

    func windowDidResize(_ notification: Notification) {
        saveFrame()
    }

    private func defaultFrame() -> NSRect {
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = min(860, screenFrame.width * 0.72)
        let height: CGFloat = 122
        let x = screenFrame.midX - width / 2
        let y = screenFrame.minY + 72
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func saveFrame() {
        guard let frame = panel?.frame else { return }
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: "overlayFrame")
    }

    private func loadSavedFrame() -> NSRect? {
        guard let str = UserDefaults.standard.string(forKey: "overlayFrame") else { return nil }
        let rect = NSRectFromString(str)
        guard rect.width >= 360, rect.height >= 70 else { return nil }
        return rect
    }
}

struct FloatingSubtitleView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var settings: AppSettings
    @State private var isHovering = false

    private var shownEnglish: String {
        if !viewModel.liveEnglish.isEmpty { return viewModel.liveEnglish }
        return viewModel.displayEnglish
    }

    private var shownChinese: String {
        if !viewModel.liveEnglish.isEmpty && !viewModel.liveChinese.isEmpty {
            return viewModel.liveChinese
        }
        return viewModel.displayChinese
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 6) {
                if shownEnglish.isEmpty && shownChinese.isEmpty {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(viewModel.isListening ? Color.green : Color.orange.opacity(0.85))
                            .frame(width: 8, height: 8)
                        Text(viewModel.isListening ? "正在监听 YouTube 声音，等待英文语音…" : "悬浮字幕条已就绪（可拖动到视频下方）")
                            .font(.system(size: max(14, settings.overlayFontSize - 4), weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
                    }
                } else {
                    if settings.displayMode != .englishOnly {
                        Text(shownChinese.isEmpty ? "翻译中…" : shownChinese)
                            .font(.system(size: settings.overlayFontSize, weight: .semibold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
                            .animation(.easeOut(duration: 0.12), value: shownChinese)
                    }

                    if settings.displayMode != .chineseOnly {
                        Text(shownEnglish)
                            .font(.system(
                                size: settings.displayMode == .englishOnly ? settings.overlayFontSize : max(13, settings.overlayFontSize - 5),
                                weight: settings.displayMode == .englishOnly ? .semibold : .regular
                            ))
                            .foregroundColor(settings.displayMode == .englishOnly ? .white : .white.opacity(0.78))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.5), radius: 1, y: 1)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(settings.overlayOpacity))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(isHovering ? 0.32 : 0.14), lineWidth: 1)
                    )
            )

            if isHovering && !settings.overlayClickThrough {
                HStack(spacing: 6) {
                    Button {
                        viewModel.toggleListening()
                    } label: {
                        Image(systemName: viewModel.isListening ? "pause.fill" : "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 24, height: 24)
                            .background(viewModel.isListening ? Color.red.opacity(0.85) : Color.green.opacity(0.85))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(viewModel.isListening ? "停止监听" : "开始监听")

                    Button {
                        settings.overlayClickThrough = true
                    } label: {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.18))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("锁定悬浮条（鼠标穿透，可在主窗口解锁）")

                    Button {
                        settings.showFloatingOverlay = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white.opacity(0.9))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.18))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("隐藏悬浮字幕")
                }
                .padding(8)
                .transition(.opacity)
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
    }
}
