import Foundation
import Testing
import PetrichorCore

@Test func filenameFallbackParsesStandardAndNumberedShapes() {
    let plain = FilenameMetadataFallback.parse(URL(fileURLWithPath: "/tmp/Artist - Song Name.mp3"))
    #expect(plain.artist == "Artist")
    #expect(plain.title == "Song Name")

    let numbered = FilenameMetadataFallback.parse(URL(fileURLWithPath: "/tmp/0019 - Rik Schaffer - Ruff Ryder.mp3"))
    #expect(numbered.artist == "Rik Schaffer")
    #expect(numbered.title == "0019 - Rik Schaffer - Ruff Ryder")

    let emptyArtist = FilenameMetadataFallback.parse(URL(fileURLWithPath: "/tmp/0001 -  - Title.mp3"))
    #expect(emptyArtist.artist == nil)
    #expect(emptyArtist.title == "0001 -  - Title")
}

@Test func m3uNormalizerHandlesTransferRenames() {
    #expect(
        M3UFilenameNormalizer.normalize("0001 - Annabel - Above your hand.mp3")
            == "annabel - above your hand.mp3"
    )
    #expect(
        M3UFilenameNormalizer.normalize("  Foo;  Bar.mp3 ")
            == "foo,bar.mp3"
    )
}

@Test func lyricsParsersHandleLRCAndSRT() {
    let lrc = LyricLine.parseLRC(from: "[00:01.50]Line 1\r\n[00:05.00]Line 2")
    #expect(lrc.count == 2)
    #expect(lrc[0].text == "Line 1")
    #expect(lrc[0].endTime == 5.0)
    #expect(lrc[1].endTime == nil)
    #expect(lrc.hasTimedLyrics)

    let srt = LyricLine.parseSRT(from: "1\n00:00:01,000 --> 00:00:03,500\nHello")
    #expect(srt.count == 1)
    #expect(srt[0].startTime == 1.0)
    #expect(srt[0].endTime == 3.5)
    #expect(srt[0].text == "Hello")
}
