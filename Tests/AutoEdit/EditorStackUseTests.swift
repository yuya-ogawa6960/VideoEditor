import XCTest
import SwiftUI
@testable import VideoEditor

/// 編集画面(ContentView)を組み立てるときに使うスタックの量を測る。
/// 1.12.133 は、実機でこの組み立ての途中にメインスレッドのスタック(1MB)を使い切って落ちた。
/// コードの間違いではないのでビルドでも他のテストでも気づけない。ここで量を数字にして、増えすぎたら止める。
final class EditorStackUseTests: XCTestCase {
    /// これを超えたら失敗にする量。実機の上限(広げる前の 1MB)の半分より小さくしておく
    static let limit = 400 * 1024

    @MainActor
    func testEditorBodyFitsInTheStack() throws {
        let stackSize = pthread_get_stacksize_np(pthread_self())
        // スタックを広げる設定(project.yml の -stack_size)が効いていること
        XCTAssertGreaterThanOrEqual(stackSize, 8 * 1024 * 1024,
                                    "メインスレッドのスタックが \(stackSize / 1024)KB しかない")
        guard stackSize >= 2 * 1024 * 1024 else { return }

        let used = StackProbe.used {
            let view = ContentView(projectID: UUID(), onClose: { _ in })
            _ = view.body
        }
        let line = "EDITOR_STACK_USE_KB=\(used / 1024) MAIN_STACK_KB=\(stackSize / 1024)"
        print(line)
        if let dir = ProcessInfo.processInfo.environment["AUTO_EDIT_OUTPUT_DIR"], !dir.isEmpty {
            try? line.write(toFile: (dir as NSString).appendingPathComponent("editor-stack.txt"),
                            atomically: true, encoding: .utf8)
        }
        XCTAssertLessThan(used, Self.limit,
                          "編集画面の組み立てでスタックを \(used / 1024)KB 使っている(上限 \(Self.limit / 1024)KB)")
    }

    /// 測り方そのものの確かめ: 大きな配列をスタックに置く処理は、その分だけ多く測れる
    @MainActor
    func testProbeSeesStackUse() {
        guard pthread_get_stacksize_np(pthread_self()) >= 2 * 1024 * 1024 else { return }
        let small = StackProbe.used { }
        let large = StackProbe.used { StackProbe.burn() }
        XCTAssertGreaterThan(large, small + 150 * 1024, "small=\(small) large=\(large)")
    }
}

enum StackProbe {
    /// この呼び出しより下で使われたスタックの量(バイト)。
    /// 使っていない部分を決まった値で埋めてから動かし、どこまで書き換わったかを下から探す。
    @inline(never)
    static func used(_ work: () -> Void) -> Int {
        let pattern: UInt8 = 0xA5
        // 今の位置より少し下は、この関数自身や memset が使うので埋めない
        let reserve = 64 * 1024
        // 一番下は触らない(ガードページの手前に余裕を残す)
        let floorGap = 256 * 1024

        let me = pthread_self()
        let top = UnsafeMutableRawPointer(pthread_get_stackaddr_np(me))
        let size = pthread_get_stacksize_np(me)
        let bottom = top - size + floorGap

        var marker: UInt8 = 0
        let here = withUnsafeMutablePointer(to: &marker) { UnsafeMutableRawPointer($0) }
        let fillEnd = here - reserve
        let count = fillEnd - bottom
        guard count > 0 else { return 0 }

        memset(bottom, Int32(pattern), count)
        work()

        let bytes = bottom.assumingMemoryBound(to: UInt8.self)
        var index = 0
        // まず 4KB ずつ飛ばして探し、見つけたページの中を 1 バイトずつ見る
        let page = 4096
        while index + page <= count, bytes[index] == pattern, bytes[index + page - 1] == pattern,
              bytes[index + page / 2] == pattern {
            index += page
        }
        while index < count, bytes[index] == pattern { index += 1 }
        return (count - index) + reserve
    }

    /// スタックを 300KB ほど使う(1KB の置き場を持ったまま 300 回もぐる)
    @inline(never)
    @discardableResult
    static func burn(_ depth: Int = 300) -> Int {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 1024) { buffer in
            for i in buffer.indices { buffer[i] = UInt8(truncatingIfNeeded: i &+ depth) | 1 }
            let below = depth > 0 ? burn(depth - 1) : 0
            return below &+ Int(buffer[depth % 1024])
        }
    }
}
