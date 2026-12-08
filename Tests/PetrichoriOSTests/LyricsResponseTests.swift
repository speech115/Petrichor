import Foundation
import Testing
@testable import Petrichor

@Test func lyricsResponseDistinguishesMissingLyricsFromRequestFailures() throws {
    let manager = LyricsManager.shared
    #expect(try manager.parseLRCLIBResponse(Data(), statusCode: 404) == nil)
    #expect(throws: (any Error).self) { try manager.parseLRCLIBResponse(Data(), statusCode: 503) }
    #expect(throws: (any Error).self) { try manager.parseLRCLIBResponse(Data("broken".utf8), statusCode: 200) }
    let response = Data(#"{"syncedLyrics":"[00:01]Hello","plainLyrics":"Hello"}"#.utf8)
    #expect(try manager.parseLRCLIBResponse(response, statusCode: 200) == "[00:01]Hello")
    #expect(try manager.parseLRCLIBResponse(Data("{}".utf8), statusCode: 200) == nil)
}
