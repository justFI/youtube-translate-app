import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AudioMeterModel: ObservableObject {
    @Published var level: Float = 0
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var isListening: Bool = false
    @Published var isTransitioning: Bool = false
    @Published var liveEnglish: String = ""
    @Published var liveChinese: String = ""
    @Published var displayEnglish: String = ""
    @Published var displayChinese: String = ""

    @Published var entries: [TranscriptEntry] = []
    @Published var runningApps: [RunningAudioApp] = []
    @Published var selectedSource: AudioSourceSelection = .systemAudio
    @Published var speechStatus: String = "就绪（离线英文识别）"
    @Published var translatorStatus: String = "准备就绪"
    @Published var errorBanner: String?
    @Published var lastLatencyMs: Int?
    @Published var searchText: String = ""
    @Published var showSettingsSheet: Bool = false
    @Published var showPermissionBar: Bool = true
    @Published var hasScreenCapturePermission: Bool = CGPreflightScreenCaptureAccess()

    let settings = AppSettings()
    let audioMeter = AudioMeterModel()
    let appleTranslationHub = AppleTranslationHub()

    private let audioService = AudioCaptureService()
    private let speechService = SpeechRecognitionService()
    private let argosService = ArgosTranslatorService()
    private let freePublicService = FreePublicTranslatorService()
    private let deepSeekService = DeepSeekTranslatorService()

    private var cancellables = Set<AnyCancellable>()
    private var liveTranslateTask: Task<Void, Never>?
    private var liveRevision: Int = 0
    private var lastLiveTranslatedEnglish: String = ""
    private var demoIndex: Int = 0

    private let demoSentences: [String] = [
        "The meeting starts at nine tomorrow morning.",
        "Welcome back to the channel. Today we are testing offline real-time translation on Mac.",
        "You don't need an API key to use bilingual subtitles, and you can review the full transcript afterwards.",
        "Let me show you how fast this local model runs while watching a live tech talk."
    ]

    init() {
        wireServices()
        observeSettings()
        observeAppActivation()
        refreshPermissionStatus()
        if speechService.isOnDeviceSupported {
            speechStatus = "正在准备本地离线英文识别…"
        } else {
            speechStatus = "已支持英文语音识别"
        }
        Task {
            await refreshRunningApps()
            async let warmTranslator: Void = warmUpSelectedEngine()
            async let warmSpeech: Void = speechService.warmUp()
            _ = await (warmTranslator, warmSpeech)
        }
    }

    var currentAppBundleURL: URL {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            return bundleURL
        }
        let fallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("dist/YouTubeLiveTranslate.app")
        return FileManager.default.fileExists(atPath: fallback.path) ? fallback : bundleURL
    }

    func refreshPermissionStatus() {
        hasScreenCapturePermission = CGPreflightScreenCaptureAccess()
    }

    private func observeAppActivation() {
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshPermissionStatus()
            }
            .store(in: &cancellables)
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([currentAppBundleURL])
    }

    var filteredEntries: [TranscriptEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.english.localizedCaseInsensitiveContains(query) ||
            $0.chinese.localizedCaseInsensitiveContains(query)
        }
    }

    private func wireServices() {
        audioService.onAudioBuffer = { [weak self] buffer in
            self?.speechService.appendAudioBuffer(buffer)
        }
        audioService.onAudioLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.audioMeter.level = max(level, self.audioMeter.level * 0.72)
            }
        }
        audioService.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.errorBanner = message
                await self?.stopListening()
            }
        }

        speechService.onLivePartialText = { [weak self] text in
            Task { @MainActor [weak self] in
                self?.handleLivePartialText(text)
            }
        }
        speechService.onCommittedSentence = { [weak self] sentence in
            Task { @MainActor [weak self] in
                self?.handleCommittedSentence(sentence)
            }
        }
        speechService.onStatusChange = { [weak self] status in
            Task { @MainActor [weak self] in
                self?.speechStatus = status
            }
        }
        speechService.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.errorBanner = message
            }
        }

        Task {
            await argosService.setStatusHandler { [weak self] msg in
                Task { @MainActor [weak self] in
                    if self?.settings.selectedEngine == .argosOffline {
                        self?.translatorStatus = msg
                    }
                }
            }
        }

        appleTranslationHub.$statusText
            .receive(on: RunLoop.main)
            .sink { [weak self] text in
                guard let self else { return }
                if self.settings.selectedEngine == .appleNative {
                    self.translatorStatus = text
                }
            }
            .store(in: &cancellables)
    }

    private func observeSettings() {
        settings.$selectedEngine
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                Task { await self.warmUpSelectedEngine() }
            }
            .store(in: &cancellables)
    }

    // MARK: - Engine Warm-up

    func warmUpSelectedEngine() async {
        errorBanner = nil
        switch settings.selectedEngine {
        case .appleNative:
            appleTranslationHub.activateIfNeeded()
            translatorStatus = appleTranslationHub.statusText
        case .googleFree:
            translatorStatus = "Google 免费翻译已就绪（联网 · 无需密钥）"
        case .myMemoryFree:
            translatorStatus = "MyMemory 免费翻译已就绪（联网 · 无需密钥）"
        case .argosOffline:
            translatorStatus = "正在准备 Argos 离线模型…"
            do {
                try await argosService.ensureStarted(autoInstall: true)
                translatorStatus = "Argos 离线模型已就绪（OPUS-MT · 无需密钥）"
            } catch {
                translatorStatus = "Argos 离线模型未就绪"
                errorBanner = error.localizedDescription
            }
        case .deepSeekAPI:
            if settings.deepSeekAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                translatorStatus = "DeepSeek 尚未填写密钥（可在设置中填写）"
            } else {
                translatorStatus = "DeepSeek 接口已配置（支持上下文理解）"
            }
        }
    }

    // MARK: - Listening Controls

    func toggleListening() {
        guard !isTransitioning else { return }
        Task {
            if isListening {
                await stopListening()
            } else {
                await startListening()
            }
        }
    }

    func startListening() async {
        guard !isTransitioning else { return }
        isTransitioning = true
        defer { isTransitioning = false }

        errorBanner = nil
        liveTranslateTask?.cancel()
        liveTranslateTask = nil
        liveRevision += 1
        liveEnglish = ""
        liveChinese = ""
        lastLiveTranslatedEnglish = ""

        if settings.selectedEngine == .appleNative {
            appleTranslationHub.activateIfNeeded()
        } else if settings.selectedEngine == .argosOffline {
            Task { try? await argosService.ensureStarted(autoInstall: true) }
        }

        do {
            try await speechService.start()
            try await audioService.start(source: selectedSource)
            isListening = true
            settings.showFloatingOverlay = true
            refreshPermissionStatus()
        } catch {
            speechService.stop()
            await audioService.stop()
            isListening = false
            audioMeter.level = 0
            errorBanner = error.localizedDescription
        }
    }

    func stopListening() async {
        guard !isTransitioning else { return }
        isTransitioning = true
        defer { isTransitioning = false }

        liveTranslateTask?.cancel()
        liveTranslateTask = nil
        liveRevision += 1
        liveEnglish = ""
        liveChinese = ""
        lastLiveTranslatedEnglish = ""

        await audioService.stop()
        speechService.stop()
        isListening = false
        audioMeter.level = 0
        speechStatus = "已暂停（点击开始可继续实时翻译）"
    }

    func shutdown() {
        Task {
            await stopListening()
            speechService.shutdown()
            await argosService.stop()
        }
    }

    func refreshRunningApps() async {
        runningApps = await audioService.fetchRunningApps()
    }

    // MARK: - Subtitle & Translation Pipeline

    private func handleLivePartialText(_ text: String) {
        liveEnglish = text
        guard !text.isEmpty else {
            liveChinese = ""
            liveTranslateTask?.cancel()
            return
        }

        displayEnglish = text

        guard settings.displayMode != .englishOnly, settings.liveTranslatePartial else {
            return
        }

        // Preserve MyMemory's free daily character quota by translating finalized sentences only.
        if settings.selectedEngine == .myMemoryFree {
            return
        }

        // Avoid redundant calls for tiny 1-character churn
        guard text != lastLiveTranslatedEnglish else { return }

        liveRevision += 1
        let currentRevision = liveRevision
        liveTranslateTask?.cancel()

        let debounceNs: UInt64 = (settings.selectedEngine == .deepSeekAPI || settings.selectedEngine == .googleFree)
            ? 850_000_000
            : 320_000_000
        liveTranslateTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard let self, !Task.isCancelled, self.liveRevision == currentRevision else { return }
            self.lastLiveTranslatedEnglish = text
            do {
                let result = try await self.translateWithActiveEngine(text, isPartial: true)
                guard !Task.isCancelled, self.liveRevision == currentRevision else { return }
                self.liveChinese = result.text
                self.displayChinese = result.text
                self.lastLatencyMs = result.latencyMs
            } catch {
                // Keep quiet on transient partial failures; final commit will surface real errors.
            }
        }
    }

    private func handleCommittedSentence(_ sentence: String) {
        liveTranslateTask?.cancel()
        liveEnglish = ""
        liveChinese = ""
        lastLiveTranslatedEnglish = ""

        displayEnglish = sentence

        let engine = settings.selectedEngine
        let shouldTranslate = settings.displayMode != .englishOnly
        let entry = TranscriptEntry(
            english: sentence,
            chinese: shouldTranslate ? "" : "",
            engineName: shouldTranslate ? engine.displayName : "仅英文字幕",
            isTranslating: shouldTranslate
        )
        entries.append(entry)

        guard shouldTranslate else {
            displayChinese = ""
            return
        }

        let entryID = entry.id
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.translateWithActiveEngine(sentence, isPartial: false)
                self.lastLatencyMs = result.latencyMs
                if let idx = self.entries.firstIndex(where: { $0.id == entryID }) {
                    self.entries[idx].chinese = result.text
                    self.entries[idx].latencyMs = result.latencyMs
                    self.entries[idx].isTranslating = false
                    self.entries[idx].errorNote = nil
                }
                if self.liveEnglish.isEmpty {
                    self.displayEnglish = sentence
                    self.displayChinese = result.text
                }
                self.errorBanner = nil
            } catch {
                if let idx = self.entries.firstIndex(where: { $0.id == entryID }) {
                    self.entries[idx].isTranslating = false
                    self.entries[idx].errorNote = error.localizedDescription
                }
                self.errorBanner = error.localizedDescription
            }
        }
    }

    private func translateWithActiveEngine(_ text: String, isPartial: Bool) async throws -> (text: String, latencyMs: Int) {
        switch settings.selectedEngine {
        case .appleNative:
            return try await appleTranslationHub.translate(text)
        case .googleFree:
            return try await freePublicService.translateWithGoogle(text)
        case .myMemoryFree:
            return try await freePublicService.translateWithMyMemory(text)
        case .argosOffline:
            return try await argosService.translate(text)
        case .deepSeekAPI:
            let contextPairs: [DeepSeekTranslatorService.ContextPair] = isPartial
                ? []
                : entries
                    .filter { !$0.chinese.isEmpty }
                    .suffix(3)
                    .map { DeepSeekTranslatorService.ContextPair(english: $0.english, chinese: $0.chinese) }
            return try await deepSeekService.translate(
                text,
                recentContext: contextPairs,
                apiKey: settings.deepSeekAPIKey,
                baseURL: settings.deepSeekBaseURL,
                model: settings.deepSeekModel
            )
        }
    }

    // MARK: - Quick Test / Demo

    func runQuickTestSentence() {
        let sentence = demoSentences[demoIndex % demoSentences.count]
        demoIndex += 1
        settings.showFloatingOverlay = true
        handleCommittedSentence(sentence)
    }

    func retranslateEntry(_ entry: TranscriptEntry) {
        guard let idx = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[idx].isTranslating = true
        entries[idx].errorNote = nil
        entries[idx].engineName = settings.selectedEngine.displayName

        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.translateWithActiveEngine(entry.english, isPartial: false)
                if let index = self.entries.firstIndex(where: { $0.id == entry.id }) {
                    self.entries[index].chinese = result.text
                    self.entries[index].latencyMs = result.latencyMs
                    self.entries[index].isTranslating = false
                }
                self.lastLatencyMs = result.latencyMs
            } catch {
                if let index = self.entries.firstIndex(where: { $0.id == entry.id }) {
                    self.entries[index].isTranslating = false
                    self.entries[index].errorNote = error.localizedDescription
                }
                self.errorBanner = error.localizedDescription
            }
        }
    }

    // MARK: - Transcript Actions & Export

    func clearHistory() {
        entries.removeAll()
        displayEnglish = ""
        displayChinese = ""
    }

    func copyAllTranscript() {
        let text = entries.map { entry in
            var block = "[\(entry.formattedTime)] \(entry.english)"
            if !entry.chinese.isEmpty {
                block += "\n\(entry.chinese)"
            }
            return block
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func copyEntry(_ entry: TranscriptEntry) {
        let text = entry.chinese.isEmpty ? entry.english : "\(entry.english)\n\(entry.chinese)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func exportTranscript(asSRT: Bool) {
        guard !entries.isEmpty else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let dateTag = Self.exportDateFormatter.string(from: Date())
        if asSRT {
            panel.nameFieldStringValue = "YouTube双语字幕_\(dateTag).srt"
            panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        } else {
            panel.nameFieldStringValue = "YouTube双语记录_\(dateTag).md"
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        }

        if panel.runModal() == .OK, let url = panel.url {
            let content = asSRT ? buildSRTContent() : buildMarkdownContent()
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func buildMarkdownContent() -> String {
        var lines: [String] = [
            "# YouTube 双语字幕记录",
            "",
            "- 导出时间：\(DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short))",
            "- 共计：\(entries.count) 句",
            ""
        ]
        for entry in entries {
            lines.append("### \(entry.formattedTime)")
            lines.append("- **EN**: \(entry.english)")
            if !entry.chinese.isEmpty {
                lines.append("- **ZH**: \(entry.chinese)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private func buildSRTContent() -> String {
        guard let firstTime = entries.first?.timestamp else { return "" }
        var blocks: [String] = []
        for (index, entry) in entries.enumerated() {
            let startSec = max(0, entry.timestamp.timeIntervalSince(firstTime))
            let endSec: TimeInterval
            if index + 1 < entries.count {
                let nextSec = entries[index + 1].timestamp.timeIntervalSince(firstTime)
                endSec = max(startSec + 1.5, min(nextSec, startSec + 6.0))
            } else {
                endSec = startSec + 3.5
            }
            let timeRange = "\(formatSRTTime(startSec)) --> \(formatSRTTime(endSec))"
            var text = entry.chinese.isEmpty ? entry.english : "\(entry.chinese)\n\(entry.english)"
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            blocks.append("\(index + 1)\n\(timeRange)\n\(text)")
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    private func formatSRTTime(_ seconds: TimeInterval) -> String {
        let totalMs = Int(seconds * 1000)
        let hours = totalMs / 3_600_000
        let minutes = (totalMs % 3_600_000) / 60_000
        let secs = (totalMs % 60_000) / 1000
        let ms = totalMs % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, secs, ms)
    }

    // MARK: - System Settings Links

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func openSpeechRecognitionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
            NSWorkspace.shared.open(url)
        }
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private static let exportDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmm"
        return df
    }()
}
