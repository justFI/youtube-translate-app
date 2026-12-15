import Foundation

enum FreePublicTranslatorError: LocalizedError {
    case invalidURL
    case rateLimited(String)
    case httpError(Int)
    case parseError

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "免费翻译请求地址无效。"
        case .rateLimited(let name):
            return "\(name)当前请求过于频繁，请稍候或切换其他免费引擎。"
        case .httpError(let code):
            return "免费翻译服务返回错误（\(code)）。"
        case .parseError:
            return "免费翻译结果解析失败。"
        }
    }
}

final class FreePublicTranslatorService {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: config)
    }

    /// Google public free translation (dict-chrome-ex endpoint, no API key required).
    func translateWithGoogle(_ text: String) async throws -> (text: String, latencyMs: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", 0) }

        let start = CFAbsoluteTimeGetCurrent()
        var components = URLComponents(string: "https://clients5.google.com/translate_a/t")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "dict-chrome-ex"),
            URLQueryItem(name: "sl", value: "en"),
            URLQueryItem(name: "tl", value: "zh-CN"),
            URLQueryItem(name: "q", value: trimmed)
        ]
        guard let url = components?.url else { throw FreePublicTranslatorError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FreePublicTranslatorError.parseError
        }
        if http.statusCode == 429 {
            throw FreePublicTranslatorError.rateLimited("Google 免费翻译")
        }
        guard (200...299).contains(http.statusCode) else {
            throw FreePublicTranslatorError.httpError(http.statusCode)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw FreePublicTranslatorError.parseError
        }

        let translated: String?
        if let arr = json as? [Any], let first = arr.first {
            if let str = first as? String {
                translated = str
            } else if let inner = first as? [Any], let str = inner.first as? String {
                translated = str
            } else {
                translated = nil
            }
        } else {
            translated = nil
        }

        guard let output = translated?.trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty else {
            throw FreePublicTranslatorError.parseError
        }
        let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        return (output, ms)
    }

    /// MyMemory official free public translation API (no API key required; strong on tech terms & idioms).
    func translateWithMyMemory(_ text: String) async throws -> (text: String, latencyMs: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", 0) }

        let start = CFAbsoluteTimeGetCurrent()
        var components = URLComponents(string: "https://api.mymemory.translated.net/get")
        components?.queryItems = [
            URLQueryItem(name: "langpair", value: "en|zh-CN"),
            URLQueryItem(name: "q", value: trimmed)
        ]
        guard let url = components?.url else { throw FreePublicTranslatorError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FreePublicTranslatorError.parseError
        }
        if http.statusCode == 429 {
            throw FreePublicTranslatorError.rateLimited("MyMemory 免费翻译")
        }
        guard (200...299).contains(http.statusCode) else {
            throw FreePublicTranslatorError.httpError(http.statusCode)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let respData = json["responseData"] as? [String: Any],
              let translated = respData["translatedText"] as? String else {
            throw FreePublicTranslatorError.parseError
        }

        let cleaned = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.uppercased().contains("MYMEMORY WARNING") {
            throw FreePublicTranslatorError.rateLimited("MyMemory 免费翻译今日免费额度")
        }
        let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        return (cleaned, ms)
    }
}
