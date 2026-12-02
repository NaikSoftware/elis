import Foundation
import Testing
@testable import ElisCore

struct SessionFileTests {
    static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    private func write(_ data: Data) throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("session-file-\(UUID().uuidString)").path
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    private func read(_ bytes: Data, maxBytes: Int? = nil) throws -> ControlFileRead {
        let path = try write(bytes)
        defer { try? FileManager.default.removeItem(atPath: path) }
        return try SessionFile.read(path: path, maxBytes: maxBytes).get()
    }

    private func failure(_ path: String) -> String? {
        guard case .failure(let response) = SessionFile.read(path: path, maxBytes: nil) else { return nil }
        return response.error
    }

    @Test func smallTextIsWhole() throws {
        let file = try read(Data("hello\n".utf8))
        #expect(file.text == "hello\n")
        #expect(file.mimeType == "text/plain")
        #expect(file.size == 6)
        #expect(file.truncated == nil)
        #expect(file.data == nil)
    }

    @Test func textOverTheCapReturnsItsHead() throws {
        let file = try read(Data("abcdefgh".utf8), maxBytes: 4)
        #expect(file.text == "abcd")
        #expect(file.truncated == true)
        #expect(file.size == 8)
    }

    @Test func textCutsOnACharacterBoundary() throws {
        let file = try read(Data("ab€".utf8), maxBytes: 4)
        #expect(file.text == "ab")
        #expect(file.mimeType == "text/plain")
        #expect(file.truncated == true)
    }

    @Test func headEndingInsideACharacterIsStillText() throws {
        let file = try read(Data("abc€€€".utf8), maxBytes: 1)
        #expect(file.text == "a")
        #expect(file.mimeType == "text/plain")
    }

    @Test func invalidByteIsBinary() throws {
        let file = try read(Data([0x61, 0xFF, 0x62]), maxBytes: 1)
        #expect(file.mimeType == "application/octet-stream")
        #expect(file.text == nil)
    }

    @Test func pngIsBase64() throws {
        let file = try read(Self.png)
        #expect(file.mimeType == "image/png")
        #expect(Data(base64Encoded: try #require(file.data)) == Self.png)
        #expect(file.text == nil)
        #expect(file.truncated == nil)
    }

    @Test func imageOverTheLimitHasNoData() throws {
        let file = try read(Self.png, maxBytes: 10)
        #expect(file.mimeType == "image/png")
        #expect(file.data == nil)
        #expect(file.truncated == true)
        #expect(file.size == Self.png.count)
    }

    @Test func imageLargerThanTheTextHeadIsReadWhole() throws {
        let padded = Self.png + Data(count: SessionFile.textCap + 100)
        let file = try read(padded)
        #expect(Data(base64Encoded: try #require(file.data)) == padded)
        #expect(file.truncated == nil)
    }

    @Test func webpSniffsWithASmallLimit() throws {
        let file = try read(Data("RIFF\0\0\0\0WEBPVP8 ".utf8), maxBytes: 4)
        #expect(file.mimeType == "image/webp")
        #expect(file.data == nil)
        #expect(file.truncated == true)
    }

    @Test(arguments: [nil, SessionFile.textCap * 2])
    func textOverTheDefaultCapIsClipped(maxBytes: Int?) throws {
        let file = try read(Data(repeating: 0x61, count: SessionFile.textCap - 1) + Data("€tail".utf8), maxBytes: maxBytes)
        #expect(file.text == String(repeating: "a", count: SessionFile.textCap - 1))
        #expect(file.truncated == true)
    }

    @Test func wholeFileEndingInACutCharacterIsBinary() throws {
        let file = try read(Data("ab".utf8) + Data("€".utf8).prefix(2))
        #expect(file.mimeType == "application/octet-stream")
        #expect(file.text == nil)
    }

    @Test func negativeMaxBytesReadsNothing() throws {
        let file = try read(Data("abc".utf8), maxBytes: -10)
        #expect(file.text == "")
        #expect(file.truncated == true)
    }

    @Test func binaryIsNotText() throws {
        let file = try read(Data([0x00, 0x01]))
        #expect(file.mimeType == "application/octet-stream")
        #expect(file.text == nil)
    }

    @Test func specialFilesAreRefused() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("session-file-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let fifo = directory + "/fifo"
        #expect(mkfifo(fifo, 0o600) == 0)
        #expect(failure(fifo) == "file is not readable")
        #expect(failure(directory) == "file is not readable")
        #expect(failure(directory + "/missing") == "file not found")
    }

    @Test func readHeadReadsAPrefixOfAnySize() throws {
        let path = try write(Data("abcdef".utf8))
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(BoundedFile.readHead(path: path, maxBytes: 3) == .success(.init(data: Data("abc".utf8), size: 6)))
        #expect(BoundedFile.readHead(path: path, maxBytes: 10) == .success(.init(data: Data("abcdef".utf8), size: 6)))
    }
}
