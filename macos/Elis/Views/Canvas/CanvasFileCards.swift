import AppKit
import ElisCore
import ImageIO
import SwiftUI

/// What a file card shows. `@unchecked Sendable`: the image is built once off the main actor and never mutated.
enum CanvasFilePreview: @unchecked Sendable {
    case image(NSImage, bytes: Int)
    case text(String, patch: [ControlTranscriptHunk]?)
    case missing

    var isMissing: Bool {
        if case .missing = self { return true }
        return false
    }
}

/// The last 64 previews by path, each with the size and host path its read answered; only the derived thumbnail or
/// head is kept, never the file's bytes. The size is unknown before the read, so it is recorded, not part of the key.
struct CanvasPreviewCache {
    struct Entry {
        var preview: CanvasFilePreview
        var path: String?
        var size: Int?
    }

    static let capacity = 64
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    var loading: [String: Task<Entry, Never>] = [:]

    mutating func entry(_ path: String) -> Entry? {
        guard let entry = entries[path] else { return nil }
        order.removeAll { $0 == path }
        order.append(path)
        return entry
    }

    mutating func insert(_ entry: Entry, for path: String) {
        if entries.updateValue(entry, forKey: path) == nil { order.append(path) }
        if order.count > Self.capacity { entries[order.removeFirst()] = nil }
    }
}

extension PaneCanvasModel {
    /// preview reads `path` on the session's host through `session.file`, a remote row through its own routing,
    /// and decodes the answer off the main actor; one read serves every card asking for the same path.
    func preview(for path: String) async -> CanvasFilePreview {
        await previewEntry(path).preview
    }

    /// The host's absolute path for `path`, once a read answered it.
    func hostPath(for path: String) -> String? {
        previews.entry(path)?.path
    }

    private func previewEntry(_ path: String) async -> CanvasPreviewCache.Entry {
        if let hit = previews.entry(path) { return hit }
        if let running = previews.loading[path] { return await running.value }
        var args = ControlArgs(paneID: paneIdentity?.uuidString)
        args.path = path
        let request = ControlRequest(cmd: .sessionFile, target: sessionID.uuidString, args: args)
        let task = Task { @MainActor in
            let file = await CanvasRegistry.shared.perform(request).result?.file
            return await Task.detached(priority: .utility) { Self.decode(file) }.value
        }
        previews.loading[path] = task
        let entry = await task.value
        previews.loading[path] = nil
        previews.insert(entry, for: path)
        return entry
    }

    nonisolated private static func decode(_ file: ControlFileRead?) -> CanvasPreviewCache.Entry {
        guard let file else { return CanvasPreviewCache.Entry(preview: .missing) }
        let found = { (preview: CanvasFilePreview) in CanvasPreviewCache.Entry(preview: preview, path: file.path, size: file.size) }
        if let base64 = file.data, let data = Data(base64Encoded: base64), case .success = ImageProbe.probe(data, path: file.path),
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 2 * CanvasFileCard.width,
           ] as CFDictionary) {
            return found(.image(NSImage(cgImage: thumbnail, size: .zero), bytes: file.size))
        }
        let head = (file.text ?? "").split(separator: "\n", maxSplits: CanvasFileCard.lines, omittingEmptySubsequences: false)
            .prefix(CanvasFileCard.lines).joined(separator: "\n")
        return found(.text(head, patch: nil))
    }

    /// openFile opens a card as a ⌘-click on its path would: a local row's image, markdown or text page, a remote
    /// row's click forwarded to the host the path names a file on.
    func openFile(_ path: String) {
        let origin: LinkPolicy.ClickOrigin = remoteHost ? .remotePane(sessionID) : .pane(sessionID)
        LinkOpener.shared.follow(hostPath(for: path) ?? path, from: origin, pane: paneIdentity, cwd: nil, intent: .normal,
                                 remote: remoteHost ? sessionID : nil)
    }
}

/// CanvasFileCards previews a block's paths: readable files first as cards, then the gone ones as `∅ name` chips.
struct CanvasFileCards: View {
    let paths: [String]
    let more: Int
    let patch: [ControlTranscriptHunk]?
    let patchPath: String?
    let model: PaneCanvasModel
    @State private var previews: [String: CanvasFilePreview] = [:]

    var body: some View {
        let missing = paths.filter { previews[$0]?.isMissing == true }
        VStack(alignment: .leading, spacing: 4) {
            CanvasFlow(spacing: 6) {
                ForEach(paths.filter { previews[$0]?.isMissing != true }, id: \.self) { path in
                    CanvasFileCard(path: path, preview: previews[path], patch: path == patchPath ? patch : nil) { model.openFile(path) }
                }
                if more > 0 {
                    Text(verbatim: "+\(more)").font(.system(size: 11)).opacity(0.7)
                }
            }
            if !missing.isEmpty {
                CanvasFlow(spacing: 4) {
                    ForEach(missing, id: \.self) { CanvasMissingChip(path: $0) }
                }
            }
        }
        .task(id: paths) {
            for path in paths where previews[path] == nil {
                let preview = await model.preview(for: path)
                if Task.isCancelled { return }
                previews[path] = preview
            }
        }
    }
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

    private var name: String { (path as NSString).lastPathComponent }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                thumbnail
                    .frame(width: CGFloat(Self.width), height: CGFloat(Self.height), alignment: .topLeading)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)) }
                Text(verbatim: name)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: CGFloat(Self.width), alignment: .leading)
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
                Image(systemName: "doc").font(.system(size: 28)).opacity(0.4).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                code(head.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
            }
        case .missing, nil:
            Color.secondary.opacity(0.08)
        }
    }

    private func code(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
                    .font(.system(size: 4, design: .monospaced))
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
                .font(.system(size: 11))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), the file is gone")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                Text("the file is gone").font(.system(size: 11)).foregroundStyle(.secondary)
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
            .font(.system(size: 11))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.14), in: Capsule())
            .accessibilityLabel("pasted image, \(size)")
    }
}
