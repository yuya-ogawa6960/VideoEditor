import Foundation

enum DirectOpenAI: LocalizedError {
    case speech

    var errorDescription: String? {
        String(localized: "自分のキーでの OpenAI の読み上げは終了しました。端末の声かポイントを使ってください。")
    }

    static var message: String {
        String(localized: "自分のキーでの OpenAI の文字起こしは終了しました。端末の文字起こしかポイントを使ってください。")
    }

    // 2027-01-06、2027-02-26 の UTC 0時
    static func ended(_ url: URL?, at date: Date = Date()) -> Bool {
        guard let url, url.host == "api.openai.com" else { return false }
        switch url.path {
            case "/v1/audio/speech": return date.timeIntervalSince1970 >= 1799193600
            case "/v1/audio/transcriptions": return date.timeIntervalSince1970 >= 1803600000
            default: return false
        }
    }

    static func chat(_ payload: [String: Any], points: Bool) -> [String: Any] {
        guard !points else { return payload }
        var body = payload
        body["model"] = "gpt-6-luna"
        body["stream"] = false
        let limit = body.removeValue(forKey: "max_tokens") ?? 4000
        body["max_completion_tokens"] = limit
        body["reasoning_effort"] = "none"
        body["n"] = nil
        if var messages = payload["messages"] as? [[String: String]] {
            for i in messages.indices where messages[i]["role"] == "system" {
                messages[i]["role"] = "developer"
            }
            body["messages"] = messages
        }
        return body
    }
}
