import Foundation
import SwiftUI
#if canImport(Translation)
import Translation
#endif

enum AppleTranslationError: LocalizedError {
    case unsupportedOS
    case sessionUnavailable
    case timedOut
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "Mac 自带离线翻译需要 macOS 15 或更新系统。"
        case .sessionUnavailable:
            return "Mac 自带翻译连接中断，正在重连，请重试。"
        case .timedOut:
            return "Mac 自带翻译响应超时，请稍后再试或切换其他翻译方式。"
        case .failed(let msg):
            return "Mac 自带翻译失败：\(msg)"
        }
    }
}

final class AppleTranslationRequest {
    let id = UUID()
    let text: String
    private var continuation: CheckedContinuation<(text: String, latencyMs: Int), Error>?

    init(text: String, continuation: CheckedContinuation<(text: String, latencyMs: Int), Error>) {
        self.text = text
        self.continuation = continuation
    }

    func resolve(_ result: Result<(text: String, latencyMs: Int), Error>) {
        guard let cont = continuation else { return }
        continuation = nil
        switch result {
        case .success(let value):
            cont.resume(returning: value)
        case .failure(let error):
            cont.resume(throwing: error)
        }
    }
}

@MainActor
final class AppleTranslationHub: ObservableObject {
    @Published var statusText: String = "等待启用 Mac 自带翻译"
    @Published var isSessionActive: Bool = false

    private var _sessionConfigStorage: Any?
    private var queue: [AppleTranslationRequest] = []
    private var wakeupContinuation: CheckedContinuation<Void, Never>?
    private var activeRunID: UUID?

    #if canImport(Translation)
    @available(macOS 15.0, *)
    var sessionConfig: TranslationSession.Configuration? {
        get { _sessionConfigStorage as? TranslationSession.Configuration }
        set {
            objectWillChange.send()
            _sessionConfigStorage = newValue
        }
    }
    #endif

    func activateIfNeeded() {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            if sessionConfig == nil {
                statusText = "正在连接 Mac 自带翻译…"
                sessionConfig = TranslationSession.Configuration(
                    source: Locale.Language(identifier: "en"),
                    target: Locale.Language(identifier: "zh-Hans")
                )
            } else if !isSessionActive {
                statusText = "正在重新连接 Mac 自带翻译…"
                var updated = sessionConfig
                updated?.invalidate()
                sessionConfig = updated
            }
        } else {
            statusText = "当前系统不支持 Mac 自带翻译"
        }
        #else
        statusText = "当前编译环境不含系统翻译框架"
        #endif
    }

    func translate(_ text: String) async throws -> (text: String, latencyMs: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", 0) }

        #if canImport(Translation)
        guard #available(macOS 15.0, *) else {
            throw AppleTranslationError.unsupportedOS
        }

        if sessionConfig == nil || !isSessionActive {
            activateIfNeeded()
        }

        return try await withCheckedThrowingContinuation { cont in
            let req = AppleTranslationRequest(text: trimmed, continuation: cont)
            queue.append(req)
            wakeConsumer()

            // Safety timeout so UI can never stay stuck on "翻译中..." forever
            Task { @MainActor [weak self, weak req] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, let req else { return }
                if let idx = self.queue.firstIndex(where: { $0.id == req.id }) {
                    self.queue.remove(at: idx)
                    req.resolve(.failure(AppleTranslationError.timedOut))
                    // Kick the session to re-establish for future sentences
                    if !self.isSessionActive {
                        self.activateIfNeeded()
                    }
                }
            }
        }
        #else
        throw AppleTranslationError.unsupportedOS
        #endif
    }

    private func wakeConsumer() {
        if let wakeup = wakeupContinuation {
            wakeupContinuation = nil
            wakeup.resume()
        }
    }

    private func waitForWork() async {
        guard queue.isEmpty else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if !queue.isEmpty || Task.isCancelled {
                    cont.resume()
                } else {
                    wakeupContinuation = cont
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.wakeConsumer()
            }
        }
    }

    #if canImport(Translation)
    @available(macOS 15.0, *)
    func runSession(_ session: TranslationSession) async {
        let runID = UUID()
        activeRunID = runID
        isSessionActive = true
        defer {
            if activeRunID == runID {
                isSessionActive = false
                activeRunID = nil
            }
        }

        // Only invoke prepareTranslation() if the offline language pack isn't installed yet;
        // when already installed, go straight to serving translations with zero delay!
        let availability = LanguageAvailability()
        let langStatus = await availability.status(
            from: Locale.Language(identifier: "en"),
            to: Locale.Language(identifier: "zh-Hans")
        )
        if langStatus == .installed {
            statusText = "Mac 自带翻译已就绪（离线 · 无需密钥）"
        } else {
            statusText = "正在准备系统离线语言包…"
            do {
                try await session.prepareTranslation()
                statusText = "Mac 自带翻译已就绪（离线 · 无需密钥）"
            } catch {
                statusText = "Mac 自带翻译就绪（若首次使用请允许系统下载语言包）"
            }
        }

        while !Task.isCancelled && activeRunID == runID {
            if queue.isEmpty {
                await waitForWork()
                continue
            }
            let req = queue.removeFirst()
            let start = CFAbsoluteTimeGetCurrent()
            do {
                let response = try await session.translate(req.text)
                let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                statusText = "Mac 自带翻译已就绪（离线 · 无需密钥）"
                req.resolve(.success((response.targetText, ms)))
            } catch {
                req.resolve(.failure(AppleTranslationError.failed(error.localizedDescription)))
            }
        }
    }
    #endif
}

struct AppleTranslationModifier: ViewModifier {
    @ObservedObject var hub: AppleTranslationHub

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            content.translationTask(hub.sessionConfig) { session in
                await hub.runSession(session)
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    func attachAppleTranslation(hub: AppleTranslationHub) -> some View {
        modifier(AppleTranslationModifier(hub: hub))
    }
}
