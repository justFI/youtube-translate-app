import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

@main
struct YouTubeLiveTranslateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = AppViewModel()
    private let overlayController = OverlayWindowController()

    var body: some Scene {
        WindowGroup("YouTube 实时翻译") {
            MainView(
                viewModel: viewModel,
                settings: viewModel.settings,
                onResetOverlay: {
                    overlayController.resetPosition()
                }
            )
            .onAppear {
                overlayController.attach(to: viewModel)
                appDelegate.onTerminate = { [weak viewModel] in
                    Task { @MainActor in
                        viewModel?.shutdown()
                    }
                }
            }
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra("YouTube 实时翻译", systemImage: viewModel.isListening ? "captions.bubble.fill" : "captions.bubble") {
            Button(viewModel.isListening ? "停止实时翻译" : "开始实时翻译") {
                viewModel.toggleListening()
            }
            Button(viewModel.settings.showFloatingOverlay ? "隐藏悬浮字幕条" : "显示悬浮字幕条") {
                viewModel.settings.showFloatingOverlay.toggle()
            }
            if viewModel.settings.overlayClickThrough {
                Button("解锁悬浮字幕条") {
                    viewModel.settings.overlayClickThrough = false
                }
            }
            Divider()
            Button("打开主窗口与双语记录") {
                NSApp.activate(ignoringOtherApps: true)
                for window in NSApp.windows where !(window is SubtitleOverlayPanel) {
                    window.makeKeyAndOrderFront(nil)
                }
            }
            Divider()
            Button("退出") {
                viewModel.shutdown()
                NSApp.terminate(nil)
            }
        }
    }
}
