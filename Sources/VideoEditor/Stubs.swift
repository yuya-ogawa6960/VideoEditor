import Foundation

struct TimedToken: Equatable {
    var text: String
    var start: Double
    var end: Double
    var confidence: Double?

    init(text: String, start: Double, end: Double, confidence: Double? = nil) {
        self.text = text
        self.start = start
        self.end = max(start, end)
        self.confidence = confidence
    }
}
