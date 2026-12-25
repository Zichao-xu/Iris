import Testing
@testable import IrisCore

@Test func pairedStylesAndTiming() throws {
    let script = #"""
    [Script Info]
    PlayResX: 1280
    PlayResY: 720
    [V4+ Styles]
    Style: Default,Noto Sans,45,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,2,10,10,23,1
    [Events]
    Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{\1c&HAA11BB&}对白
    """#
    var l = PairLayout()
    l.upper = true
    let s = try CommentaryASS.compose(script, film: script, layout: l, leadMS: 0, filmMS: 500, aspect: 16/9)
    #expect(s.contains("Film_Default,Noto Sans,36,&H40FFFFFF"))
    #expect(s.contains("Comment_Default,Noto Sans,45,&H00FFFFFF"))
    #expect(s.contains("0:00:01.50,0:00:03.50,Film_Default"))
    #expect(s.components(separatedBy: "AA11BB").count == 3)
    l.show = false
    l.lead.color = "#FFFF00"
    let only = try CommentaryASS.compose(script, film: script, layout: l, leadMS: 0, filmMS: 0, aspect: 16/9)
    #expect(!only.contains("Film_Default"))
    #expect(only.contains(#"\1c&H00FFFF&"#))
}
