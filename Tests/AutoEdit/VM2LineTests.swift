import XCTest
@testable import VideoEditor
final class VM2LineTests: XCTestCase {
    func testDistinctCuesAndPreservation() {
        var m = VM2LineMemory()
        let id = UUID()
        for _ in 0..<5 { m.learn(id,"こんにちは世界","こんにちは\n世界") }
        XCTAssertNil(m.width)
        for _ in 0..<2 { m.learn(UUID(),"こんにちは世界","こんにちは\n世界") }
        XCTAssertEqual(m.width,5)
        XCTAssertEqual(m.wrap("こんにちは世界"),"こんにちは\n世界")
        XCTAssertEqual(m.wrap("abcdeFGH"),"abcdeFGH")
        XCTAssertEqual(m.wrap("今\nまで"),"今\nまで")
    }
    func testPunctuationAndIgnoreRewrites() {
        var m = VM2LineMemory()
        for _ in 0..<3 { m.learn(UUID(),"ここです、次へ","ここです、\n次へ") }
        m.learn(UUID(),"別","別の文章\nです")
        XCTAssertEqual(m.samples.count,3)
        XCTAssertEqual(m.wrap("ここで、次です"),"ここで、\n次です")
    }
    func testAvoidsProhibitedStarts() {
        var m = VM2LineMemory()
        for _ in 0..<3 { m.learn(UUID(),"こんにちは世界","こんにちは\n世界") }
        for c in "ーゃゅょっァヶ』】）！ｬｰ」" {
            XCTAssertEqual(m.wrap("あいうえお\(c)かき"), "あいうえ\nお\(c)かき")
        }
        XCTAssertEqual(m.wrap("あいうえお っか"), "あいうえ\nお っか")
        XCTAssertEqual(m.wrap("あいうえおーかきくけ"), "あいうえおーかきくけ")
    }
}