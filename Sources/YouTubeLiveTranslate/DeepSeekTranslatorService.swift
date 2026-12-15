import Foundation

enum DeepSeekError: LocalizedError {
    case missingAPIKey
    case invalidURL
    case httpError(Int, String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "尚未填写 DeepSeek 密钥，请先在设置中填写，或切换回离线翻译（无需密钥）。"
        case .invalidURL:
            return "接口地址格式不正确。"
        case .httpError(let code, let detail):
            return "接口请求失败（\(code)）：\(detail)"
        case .emptyResponse:
            return "翻译接口返回为空。"
        }
    }
}

final class DeepSeekTranslatorService {
    struct ContextPair {
        let english: String
        let chinese: String
    }

    func translate(
        _ text: String,
        recentContext: [ContextPair],
        apiKey: String,
        baseURL: String,
        model: String
    ) async throws -> (text: String, latencyMs: Int) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw DeepSeekError.missingAPIKey }

        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL) else { throw DeepSeekError.invalidURL }

        let start = CFAbsoluteTimeGetCurrent()

        var contextBlock = ""
        if !recentContext.isEmpty {
            let lines = recentContext.suffix(3).map { pair in
                "EN: \(pair.english)\nZH: \(pair.chinese)"
            }.joined(separator: "\n")
            contextBlock = "最近几句字幕（仅供理解上下文和人称指代，不要重复翻译）：\n\(lines)\n\n"
        }

        let systemPrompt = "你是专业的 YouTube 视频实时字幕翻译助手。请把用户给出的英文口语翻译成自然、准确、简洁的简体中文。结合上下文处理代词（他/她/它）、俚语和专业术语。只输出中文译文，不要加任何解释或引号。"
        let userPrompt = "\(contextBlock)请翻译这句最新字幕：\n\(text)"

        let requestBody: [String: Any] = [
            "model": model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "deepseek-chat" : model,
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DeepSeekError.emptyResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw DeepSeekError.httpError(http.statusCode, String(bodyText.prefix(160)))
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw DeepSeekError.emptyResponse
        }

        let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        return (cleaned, ms)
    }
}
