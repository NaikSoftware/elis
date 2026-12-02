import AppKit
import ElisCore
import ImageIO
import SwiftUI

/// What a file card shows. `@unchecked Sendable`: the image is built once off the main actor and never mutated.
enum CanvasFilePreview: @unchecked Sendable {
    case image(NSImage, bytes: Int)
    case text(String, patch: [ControlTranscriptHunk]?)
    case missing
    /// The read failed for another reason (the host, the scope, the file's mode); the card shows it.
    case failed(String)

    var isMissing: Bool {
        if case .missing = self { return true }
        return false
    }
}

/// The last 64 preview reads by path, kept until a rebuild invalidates the path or `ttl` passes, so a remount reads
/// nothing; only the thumbnail or head is kept, never the file's bytes.
struct CanvasPreviewCache {
    struct Entry {
        var read: CanvasPreviewRead
        var at: Date
    }

    static let capacity = 64
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    var loading: [String: Task<CanvasPreviewRead, Never>] = [:]

    mutating func entry(_ path: String, ttl: TimeInterval, now: Date = Date()) -> CanvasPreviewRead? {
        guard let entry = entries[path] else { return nil }
        guard now.timeIntervalSince(entry.at) < ttl else {
            remove(path)
            return nil
        }
        order.removeAll { $0 == path }
        order.append(path)
        return entry.read
    }

    mutating func insert(_ read: CanvasPreviewRead, for path: String, now: Date = Date()) {
        if entries.updateValue(Entry(read: read, at: now), forKey: path) == nil { order.append(path) }
        if order.count > Self.capacity { entries[order.removeFirst()] = nil }
    }

    mutating func remove(_ path: String) {
        guard entries.removeValue(forKey: path) != nil else { return }
        order.removeAll { $0 == path }
    }
}

/// One answered preview read; `path` is the host's absolute path, nil when the read failed.
struct CanvasPreviewRead: Sendable {
    var preview: CanvasFilePreview
    var path: String?
}

extension PaneCanvasModel {
    /// preview reads `path` on the session's host through `session.file`, a remote row through its own routing.
    func preview(for path: String) async -> CanvasFilePreview {
        await read(path).preview
    }

    /// read answers `path` from the cache, else reads it and decodes the answer off the main actor; reads of one
    /// path in flight are shared.
    func read(_ path: String) async -> CanvasPreviewRead {
        if let hit = previews.entry(path, ttl: remoteHost ? 300 : 60) { return hit }
        if let running = previews.loading[path] { return await running.value }
        var args = ControlArgs(paneID: paneIdentity?.uuidString)
        args.path = path
        let request = ControlRequest(cmd: .sessionFile, target: sessionID.uuidString, args: args)
        let task = Task { @MainActor in
            let response = await CanvasRegistry.shared.perform(request)
            guard let file = response.result?.file else {
                let error = response.error ?? "no answer"
                return CanvasPreviewRead(preview: error == SessionFile.notFound ? .missing : .failed(error))
            }
            let preview = await Task.detached(priority: .utility) { Self.decode(file) }.value
            return CanvasPreviewRead(preview: preview, path: file.path)
        }
        previews.loading[path] = task
        let read = await task.value
        previews.loading[path] = nil
        // a failed read may succeed on the next try, so only an answer about the file is kept
        if case .failed = read.preview {} else { previews.insert(read, for: path) }
        return read
    }

    nonisolated private static func decode(_ file: ControlFileRead) -> CanvasFilePreview {
        if let base64 = file.data, let data = Data(base64Encoded: base64), case .success = ImageProbe.probe(data, path: file.path),
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 2 * CanvasFileCard.width,
           ] as CFDictionary) {
            return .image(NSImage(cgImage: thumbnail, size: .zero), bytes: file.size)
        }
        let head = (file.text ?? "").split(separator: "\n", maxSplits: CanvasFileCard.lines, omittingEmptySubsequences: false)
            .prefix(CanvasFileCard.lines).joined(separator: "\n")
        return .text(head, patch: nil)
    }

    /// openFile opens a card as a ⌘-click on its path would: a local row's image, markdown or text page, a remote
    /// row's click forwarded to the host the path names a file on.
    func openFile(_ path: String) {
        let origin: LinkPolicy.ClickOrigin = remoteHost ? .remotePane(sessionID) : .pane(sessionID)
        LinkOpener.shared.follow(path, from: origin, pane: paneIdentity, cwd: nil, intent: .normal, remote: remoteHost ? sessionID : nil)
    }
}

/// CanvasFileCards previews a block's paths: readable files first as cards, then the gone ones as `∅ name` chips.
struct CanvasFileCards: View {
    let paths: [String]
    let more: Int
    let patch: [ControlTranscriptHunk]?
    let patchPath: String?
    /// False while a call of the block runs; settling reads again what the rebuild invalidated.
    let settled: Bool
    let model: PaneCanvasModel
    @State private var previews: [String: CanvasPreviewRead] = [:]

    var body: some View {
        let missing = paths.filter { previews[$0]?.preview.isMissing == true }
        VStack(alignment: .leading, spacing: 4) {
            CanvasFlow(spacing: 6) {
                ForEach(paths.filter { previews[$0]?.preview.isMissing != true }, id: \.self) { path in
                    let read = previews[path]
                    CanvasFileCard(path: path, preview: read?.preview, patch: path == patchPath ? patch : nil) {
                        model.openFile(read?.path ?? path)
                    }
                }
                if more > 0 {
                    Text(verbatim: "+\(more)").canvasFont(11).opacity(0.7)
                }
            }
            if !missing.isEmpty {
                CanvasFlow(spacing: 4) {
                    ForEach(missing, id: \.self) { CanvasMissingChip(path: $0) }
                }
            }
        }
        .task(id: CardsKey(paths: paths, settled: settled)) {
            let model = model
            await withTaskGroup(of: (String, CanvasPreviewRead).self) { group in
                for path in paths { group.addTask { (path, await model.read(path)) } }
                for await (path, read) in group where !Task.isCancelled { previews[path] = read }
            }
        }
    }
}

private struct CardsKey: Hashable {
    let paths: [String]
    let settled: Bool
}

/// One file card: a 148 × 104 pt thumbnail (the image, the call's patch, or the file's first 14 lines) and its name.
struct CanvasFileCard: View {
    nonisolated static let width = 148
    nonisolated static let height = 104
    nonisolated static let lines = 14
    let path: String
    let preview: CanvasFilePreview?
    let patch: [ControlTranscriptHunk]?
    let open: () -> Void
    @Environment(\.canvasScale) private var scale

    private var name: String { (path as NSString).lastPathComponent }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                thumbnail
                    .frame(width: Double(Self.width) * scale, height: Double(Self.height) * scale, alignment: .topLeading)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)) }
                Text(verbatim: name)
                    .canvasFont(11)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: Double(Self.width) * scale, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(path)
        .accessibilityLabel("Open \(name)")
    }

    @ViewBuilder private var thumbnail: some View {
        switch preview {
        case .image(let image, _):
            Image(nsImage: image).resizable().scaledToFill()
        case .text(let head, _):
            if let patch, !patch.isEmpty {
                code(patch.lazy.flatMap(\.lines).prefix(Self.lines).map { String($0) })
            } else if head.isEmpty {
                Image(systemName: "doc").canvasFont(28).opacity(0.4).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                code(head.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
            }
        case .failed(let reason):
            Text(verbatim: reason)
                .canvasFont(9)
                .foregroundStyle(.secondary)
                .padding(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.secondary.opacity(0.08))
        case .missing, nil:
            Color.secondary.opacity(0.08)
        }
    }

    private func code(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
                    .canvasFont(4, design: .monospaced)
                    .lineLimit(1)
                    .foregroundStyle(line.hasPrefix("+") ? CanvasPalette.success : line.hasPrefix("-") ? CanvasPalette.failure : Color.primary)
            }
        }
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.secondary.opacity(0.08))
        .accessibilityHidden(true)
    }
}

/// A path the host could not read: its name, and on a click the path and why.
struct CanvasMissingChip: View {
    let path: String
    @State private var showing = false

    private var name: String { (path as NSString).lastPathComponent }

    var body: some View {
        Button { showing = true } label: {
            Text(verbatim: "∅ \(name)")
                .canvasFont(11)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), the file is gone")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: path).canvasFont(11, design: .monospaced).textSelection(.enabled)
                Text("the file is gone").canvasFont(11).foregroundStyle(.secondary)
            }
            .padding(10)
        }
    }
}

/// An image pasted into a prompt: no path to read, so only its size.
struct CanvasPastedImageChip: View {
    let bytes: Int

    var body: some View {
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        Label(size, systemImage: "photo")
            .canvasFont(11)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.14), in: Capsule())
            .accessibilityLabel("pasted image, \(size)")
    }
}
