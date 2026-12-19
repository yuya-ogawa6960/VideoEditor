import XCTest
@testable import VideoEditor

final class JobRulesTests: XCTestCase {
    func testStrict() {
        XCTAssertEqual(JobRules.parse("60秒以内",revision:false),.maximum(60))
        XCTAssertEqual(JobRules.parse("60秒以内ではなく90秒",revision:false),.manual)
        XCTAssertEqual(JobRules.parse("「商品名」は必ず2回以上入れてください",revision:false),.required("商品名",2))
        XCTAssertEqual(JobRules.parse("BGMを削除しない",revision:true),.manual)
        XCTAssertEqual(JobRules.parse("12秒の「安い」を「お手頃」に変更",revision:true),.replace("安い","お手頃",12))
    }

    func testRevisionSafety() {
        var s = ProjectSnapshot(clips:[],subtitles:[],subtitleStyle:SubtitleStyle(),audio:AudioSettings(),canvas:CanvasSettings())
        s.textClips = [TextClip(text:"旧",start:1),TextClip(text:"旧",start:8)]
        let edits = ["2秒の「旧」を「新」に変更","「旧」を「別」に統一"]
        let first = JobRules.preview(s,lines:edits,selected:[0],revision:true)
        XCTAssertEqual(first.result.textClips.map(\.text),["新","旧"])
        XCTAssertEqual(s.textClips.map(\.text),["旧","旧"])
        XCTAssertTrue(JobRules.preview(s,lines:edits,selected:[0,1],revision:true).conflict)
        s.textClips[1].start = 1
        XCTAssertTrue(JobRules.preview(s,lines:edits,selected:[0],revision:true).changed.isEmpty)
    }

    func testMusicAndManual() {
        var s = ProjectSnapshot(clips:[],subtitles:[],subtitleStyle:SubtitleStyle(),audio:AudioSettings(),canvas:CanvasSettings())
        let url = URL(fileURLWithPath:"/tmp/voice.m4a")
        let voice = NarrationClip(url:url,name:"voice",start:0,duration:4)
        var music = NarrationClip(url:url,name:"music",start:0,duration:4)
        music.isMusic = true
        s.narration = [voice,music]
        let p = JobRules.preview(s,lines:["BGMなし"],selected:[0],revision:true)
        XCTAssertEqual(p.result.narration,[voice])
        let q = JobRules.preview(s,lines:["商品を明るく"],selected:[0],revision:false)
        XCTAssertEqual(q.result.sponsorBrief?.workNotes,["商品を明るく"])
        XCTAssertTrue(JobRules.preview(s,lines:["60秒以上","30秒以内"],selected:[0,1],revision:false).conflict)
    }
}
