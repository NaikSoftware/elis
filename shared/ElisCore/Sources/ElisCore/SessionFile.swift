import Foundation

/// ControlFileRead is a file preview: an image's bytes in base64, or the head of a text file.
public struct ControlFileRead: Codable, Sendable, Equatable {
    public var path: String
    public var size: Int
    public var mimeType: String
    public var data: String?
    public var text: String?
    public var truncated: Bool?

    public init(path: String, size: Int, mimeType: String, data: String? = nil, text: String? = nil, truncated: Bool? = nil) {
        self.path = path
        self.size = size
        self.mimeType = mimeType
        self.data = data
        self.text = text
        self.truncated = truncated
    }
}

/// SessionFile answers a preview of one file a session's transcript names.
public enum SessionFile {
    public static let textCap = 2 << 20
    public static let imageCap = 8 << 20

    /// read previews the file at `path`, which is absolute and already scope-checked: a sniffed image whole, or text
    /// clipped to `maxBytes` on a character boundary. Bytes with a NUL or invalid UTF-8 answer no text.
    public static func read(path: String, maxBytes: Int?) -> Result<ControlFileRead, ControlResponse> {
        let imageLimit = min(maxBytes ?? imageCap, imageCap)
        let textLimit = min(maxBytes ?? textCap, textCap)
        // decode 4 bytes past the text limit so the clip, not the read, picks the character boundary
        let head: BoundedFile.HeadRead
        switch BoundedFile.readHead(path: path, maxBytes: max(imageLimit, textLimit + 4)) {
        case .success(let read): head = read
        case .failure:
            let missing = !FileManager.default.fileExists(atPath: path)
            return .failure(ControlResponse(ok: false, error: missing ? "file not found" : "file is not readable"))
        }
        var file = ControlFileRead(path: path, size: head.size, mimeType: "application/octet-stream")
        if let image = ImagePage.mimeType(sniffing: head.data) {
            file.mimeType = image
            if head.size > imageLimit { file.truncated = true } else { file.data = head.data.base64EncodedString() }
            return .success(file)
        }
        var bytes = [UInt8](head.data.prefix(textLimit + 4))
        if bytes.count < head.size { bytes.removeLast(LogTail.unfinishedTail(bytes)) }
        guard !bytes.contains(0), let text = String(bytes: bytes, encoding: .utf8) else { return .success(file) }
        file.mimeType = "text/plain"
        file.text = ClaudeTranscriptItems.clip(text, textLimit).0
        if head.size > textLimit { file.truncated = true }
        return .success(file)
    }
}
