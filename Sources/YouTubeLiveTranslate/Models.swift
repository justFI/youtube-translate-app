import Foundation
import SwiftUI

enum TranslationEngine: String, CaseIterable, Identifiable, Codable {
    case appleNative = "apple"
    case googleFree = "google"
    case myMemoryFree = "mymemory"
    case argosOffline = "argos"
    case deepSeekAPI = "deepseek"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleNative:
            return "Mac 自带翻译"
        case .googleFree:
            return "Google 免费翻译"
        case .myMemoryFree:
            return "MyMemory 免费翻译"
        case .argosOffline:
            return "Argos 离线模型"
        case .deepSeekAPI:
            return "DeepSeek 接口"
        }
    }

    var shortBadge: String {
        switch self {
        case .appleNative:
            return "离线 · 免密钥 · 质量好"
        case .googleFree:
            return "联网免费 · 免密钥 · 流畅"
        case .myMemoryFree:
            return "联网免费 · 免密钥 · 术语准"
        case .argosOffline:
            return "离线 · 免密钥 · 极速"
        case .deepSeekAPI:
            return "联网 · 上下文 · 需密钥"
        }
    }

    var descriptionText: String {
        switch self {
        case .appleNative:
            return "直接调用 Mac 系统内置离线翻译，免费无需密钥，语序自然、响应快，离线体验比小模型更好。"
        case .googleFree:
            return "调用公开免费的 Google 翻译接口，免密钥、零费用，对 YouTube 口语、习语和科技内容翻译流畅自然。"
        case .myMemoryFree:
            return "公开免费的 MyMemory 翻译接口，免密钥，对专业术语和互联网词汇（如上线、回滚）非常准确（免费版有每日字数上限，适合配合使用）。"
        case .argosOffline:
            return "本地离线小模型（OPUS-MT），不用密钥也不联网、速度最快（约 60ms），但遇到俚语或专业词容易直译。"
        case .deepSeekAPI:
            return "可选大模型翻译，会自动结合前几句字幕一起理解，俚语、专业术语和“他/她”指代最自然（需填写自己的密钥）。"
        }
    }
}

enum SubtitleDisplayMode: String, CaseIterable, Identifiable, Codable {
    case bilingual = "bilingual"
    case chineseOnly = "chinese"
    case englishOnly = "english"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bilingual: return "双语对照"
        case .chineseOnly: return "仅看中文"
        case .englishOnly: return "仅看英文"
        }
    }
}

struct RunningAudioApp: Identifiable, Hashable {
    let id: String // bundleIdentifier
    let name: String
    let isLikelyBrowser: Bool
}

enum AudioSourceSelection: Hashable {
    case systemAudio
    case app(bundleID: String, name: String)
    case microphone

    var displayName: String {
        switch self {
        case .systemAudio:
            return "全部系统声音（推荐）"
        case .app(_, let name):
            return "\(name) 的声音"
        case .microphone:
            return "麦克风收音"
        }
    }
}

struct TranscriptEntry: Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    var english: String
    var chinese: String
    var engineName: String
    var latencyMs: Int?
    var isTranslating: Bool
    var errorNote: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        english: String,
        chinese: String = "",
        engineName: String = "",
        latencyMs: Int? = nil,
        isTranslating: Bool = true,
        errorNote: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.english = english
        self.chinese = chinese
        self.engineName = engineName
        self.latencyMs = latencyMs
        self.isTranslating = isTranslating
        self.errorNote = errorNote
    }

    var formattedTime: String {
        Self.timeFormatter.string(from: timestamp)
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()
}

final class AppSettings: ObservableObject {
    @Published var selectedEngine: TranslationEngine {
        didSet { UserDefaults.standard.set(selectedEngine.rawValue, forKey: "selectedEngine") }
    }
    @Published var displayMode: SubtitleDisplayMode {
        didSet { UserDefaults.standard.set(displayMode.rawValue, forKey: "displayMode") }
    }
    @Published var overlayFontSize: Double {
        didSet { UserDefaults.standard.set(overlayFontSize, forKey: "overlayFontSize") }
    }
    @Published var overlayOpacity: Double {
        didSet { UserDefaults.standard.set(overlayOpacity, forKey: "overlayOpacity") }
    }
    @Published var overlayClickThrough: Bool {
        didSet { UserDefaults.standard.set(overlayClickThrough, forKey: "overlayClickThrough") }
    }
    @Published var showFloatingOverlay: Bool {
        didSet { UserDefaults.standard.set(showFloatingOverlay, forKey: "showFloatingOverlay") }
    }
    @Published var liveTranslatePartial: Bool {
        didSet { UserDefaults.standard.set(liveTranslatePartial, forKey: "liveTranslatePartial") }
    }
    @Published var deepSeekAPIKey: String {
        didSet { UserDefaults.standard.set(deepSeekAPIKey, forKey: "deepSeekAPIKey") }
    }
    @Published var deepSeekBaseURL: String {
        didSet { UserDefaults.standard.set(deepSeekBaseURL, forKey: "deepSeekBaseURL") }
    }
    @Published var deepSeekModel: String {
        didSet { UserDefaults.standard.set(deepSeekModel, forKey: "deepSeekModel") }
    }

    init() {
        let defaults = UserDefaults.standard
        if let rawEngine = defaults.string(forKey: "selectedEngine"),
           let engine = TranslationEngine(rawValue: rawEngine) {
            self.selectedEngine = engine
        } else {
            self.selectedEngine = .argosOffline
        }

        if let rawMode = defaults.string(forKey: "displayMode"),
           let mode = SubtitleDisplayMode(rawValue: rawMode) {
            self.displayMode = mode
        } else {
            self.displayMode = .bilingual
        }

        let savedFontSize = defaults.double(forKey: "overlayFontSize")
        self.overlayFontSize = savedFontSize > 0 ? savedFontSize : 21

        let savedOpacity = defaults.object(forKey: "overlayOpacity") as? Double
        self.overlayOpacity = savedOpacity ?? 0.84

        self.overlayClickThrough = defaults.bool(forKey: "overlayClickThrough")
        self.showFloatingOverlay = defaults.object(forKey: "showFloatingOverlay") as? Bool ?? true
        self.liveTranslatePartial = defaults.object(forKey: "liveTranslatePartial") as? Bool ?? true

        self.deepSeekAPIKey = defaults.string(forKey: "deepSeekAPIKey") ?? ""
        self.deepSeekBaseURL = defaults.string(forKey: "deepSeekBaseURL") ?? "https://api.deepseek.com/chat/completions"
        self.deepSeekModel = defaults.string(forKey: "deepSeekModel") ?? "deepseek-chat"
    }
}
