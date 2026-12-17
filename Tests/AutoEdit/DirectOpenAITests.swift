import XCTest
@testable import VideoEditor

final class DirectOpenAITests: XCTestCase {
    func testChat() throws {
        let p: [String: Any] = [
            "model": "gpt-4o-mini", "max_tokens": 300,
            "messages": [["role": "system", "content": "a"],
                ["role": "user", "content": "b"]]
        ]
        XCTAssertTrue(NSDictionary(dictionary: p).isEqual(to: DirectOpenAI.chat(p, points: true)))
        let d = DirectOpenAI.chat(p, points: false)
        XCTAssertEqual(d["model"] as? String, "gpt-6-luna")
        XCTAssertEqual(d["reasoning_effort"] as? String, "none")
        XCTAssertEqual(d["max_completion_tokens"] as? Int, 300)
        XCTAssertNil(d["max_tokens"])
        let m = try XCTUnwrap(d["messages"] as? [[String: String]])
        XCTAssertEqual(m.map { $0["role"] ?? "" }, ["developer", "user"])
    }

    func testDates() {
        for (path, day) in [("speech", "2027-01-06"), ("transcriptions", "2027-02-26")] {
            let date = ISO8601DateFormatter().date(from: day + "T00:00:00Z")!
            let url = URL(string: "https://api.openai.com/v1/audio/" + path)
            XCTAssertFalse(DirectOpenAI.ended(url, at: date.addingTimeInterval(-1)))
            XCTAssertTrue(DirectOpenAI.ended(url, at: date))
            let server = URL(string: "https://example.org/v1/audio/" + path)
            XCTAssertFalse(DirectOpenAI.ended(server, at: date))
        }
    }
}
