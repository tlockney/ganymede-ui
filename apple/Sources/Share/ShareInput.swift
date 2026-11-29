import DeviceBridge
import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// What was shared, as `device.input` (#435, #476): the first text, the first
// web link, and every file, each up to the bridge's 16 MiB. Non-URL items are
// loaded through `loadFileRepresentation` first so large attachments are sized
// on disk before reading their bytes into memory; image providers that yield a
// `UIImage` or `NSImage` are encoded as PNG (or JPEG if PNG exceeds budget).

enum ShareInput {
    #if os(macOS)
    typealias PlatformImage = NSImage
    #else
    typealias PlatformImage = UIImage
    #endif

    /// One shared item, once loaded.
    enum Item: Equatable {
        case text(String)
        case link(URL)
        case file(name: String, type: String, data: Data)
    }

    /// Outcome of attempting `loadFileRepresentation` on one type identifier.
    private enum FileRepresentationOutcome {
        case loaded(Item)
        /// The temporary file existed on disk and exceeded `budget` — do not
        /// fall back to loading it wholly into memory via `loadItem`.
        case overBudget
        /// No file representation was available for this type identifier.
        case unavailable
    }

    /// The first text and link, and files while their total stays within
    /// the bridge's 16 MiB: an extension gets far less memory than an app,
    /// and the files are copied again as base64 into the script.
    static func input(_ items: [Item]) -> RunInput {
        var input = RunInput()
        var total = 0
        for item in items {
            switch item {
            case let .text(text) where input.text == nil: input.text = text
            case let .link(url) where input.url == nil: input.url = url
            case let .file(name, type, data) where total + data.count <= DeviceBridge.maxBinaryBytes:
                total += data.count
                input.files.append(RunFile(name: name, type: type, data: data))
            default: break
            }
        }
        return input
    }

    /// Loads the providers' items: a file URL as a file, a web link as a
    /// link, plain text as text, and any other data as a file. Files stop
    /// loading once their total passes `budget` (16 MiB by default), and a
    /// file is sized before it's read.
    static func load(_ providers: [NSItemProvider], budget: Int = DeviceBridge.maxBinaryBytes) async -> [Item] {
        var items: [Item] = []
        var remaining = budget
        for provider in providers {
            guard let item = await load(provider, budget: remaining) else { continue }
            if case let .file(_, _, data) = item { remaining -= data.count }
            items.append(item)
        }
        return items
    }

    private static func load(_ provider: NSItemProvider, budget: Int) async -> Item? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) {
            if let url = loaded as? URL {
                return file(at: url, budget: budget)
            }
            if let data = loaded as? Data,
               let url = URL(dataRepresentation: data, relativeTo: nil),
               url.isFileURL {
                return file(at: url, budget: budget)
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
            return url.isFileURL ? file(at: url, budget: budget) : .link(url)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
            return .text(text)
        }

        // Load non-URL items through `loadFileRepresentation` first so the
        // temporary file's size is checked before reading its bytes into RAM.
        // Stop immediately on `.overBudget` so we never fall back to loading an
        // oversized attachment into memory via another representation or `loadItem`.
        for typeID in provider.registeredTypeIdentifiers {
            switch await fileRepresentation(from: provider, typeIdentifier: typeID, budget: budget) {
            case let .loaded(item): return item
            case .overBudget: return nil
            case .unavailable: continue
            }
        }

        // Fall back to `loadItem` for providers without a file representation
        // (such as in-memory `UIImage` / `NSImage` or raw `Data`).
        for typeID in provider.registeredTypeIdentifiers {
            guard let loaded = try? await provider.loadItem(forTypeIdentifier: typeID) else { continue }
            if let url = loaded as? URL, url.isFileURL { return file(at: url, budget: budget) }
            if let img = loaded as? PlatformImage {
                return image(img, suggestedName: provider.suggestedName, budget: budget)
            }
            if let data = loaded as? Data {
                let type = UTType(typeID)
                if type?.conforms(to: .image) == true, let img = unarchivedImage(from: data) {
                    return image(img, suggestedName: provider.suggestedName, budget: budget)
                }
                guard data.count <= budget else { return nil }
                return .file(
                    name: fileName(suggested: provider.suggestedName, url: nil, type: type),
                    type: mimeType(url: nil, type: type),
                    data: data
                )
            }
        }

        // Object-only image providers (`NSItemProviderReading`).
        if provider.canLoadObject(ofClass: PlatformImage.self),
           let img = await loadImage(from: provider) {
            return image(img, suggestedName: provider.suggestedName, budget: budget)
        }
        return nil
    }

    /// Loads a temporary file representation and inspects its size against
    /// `budget` inside the completion handler before reading any bytes.
    private static func fileRepresentation(
        from provider: NSItemProvider,
        typeIdentifier: String,
        budget: Int
    ) async -> FileRepresentationOutcome {
        let type = UTType(typeIdentifier)
        let suggestedName = provider.suggestedName
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                guard size <= budget else {
                    continuation.resume(returning: .overBudget)
                    return
                }
                guard let data = try? Data(contentsOf: url) else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                guard data.count <= budget else {
                    continuation.resume(returning: .overBudget)
                    return
                }
                let mime = mimeType(url: url, type: type)
                // Foundation bridges `NSItemProvider(item: image, typeIdentifier:)`
                // to a keyed-archive (`bplist00`) temp file for `loadFileRepresentation`.
                // Unarchive and encode as PNG/JPEG (#476).
                if type?.conforms(to: .image) == true {
                    if let img = unarchivedImage(from: data) {
                        if let encoded = image(img, suggestedName: suggestedName, budget: budget) {
                            continuation.resume(returning: .loaded(encoded))
                        } else {
                            continuation.resume(returning: .overBudget)
                        }
                        return
                    }
                    if data.starts(with: bplistMagic) {
                        continuation.resume(returning: .unavailable)
                        return
                    }
                    if type == .image,
                       mime == "image/tiff" || mime.isEmpty,
                       let img = PlatformImage(data: data) {
                        if let encoded = image(img, suggestedName: suggestedName, budget: budget) {
                            continuation.resume(returning: .loaded(encoded))
                        } else {
                            continuation.resume(returning: .overBudget)
                        }
                        return
                    }
                }
                let name = fileName(suggested: suggestedName, url: url, type: type)
                continuation.resume(returning: .loaded(.file(name: name, type: mime, data: data)))
            }
        }
    }

    private static func loadImage(from provider: NSItemProvider) async -> PlatformImage? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: PlatformImage.self) { object, _ in
                continuation.resume(returning: object as? PlatformImage)
            }
        }
    }

    /// Encodes a `UIImage` (iOS) or `NSImage` (macOS) as PNG, falling back to
    /// JPEG (quality 0.9) if PNG encoding fails or exceeds `budget`.
    static func image(_ image: PlatformImage, suggestedName: String? = nil, budget: Int) -> Item? {
        guard budget > 0 else { return nil }
        let base = imageBaseName(suggestedName)
        #if os(macOS)
        let rep: NSBitmapImageRep?
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            rep = NSBitmapImageRep(cgImage: cgImage)
        } else if let tiff = image.tiffRepresentation {
            rep = NSBitmapImageRep(data: tiff)
        } else {
            rep = nil
        }
        guard let rep else { return nil }
        if let png = rep.representation(using: .png, properties: [:]), png.count <= budget {
            return .file(name: "\(base).png", type: "image/png", data: png)
        }
        if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]), jpeg.count <= budget {
            return .file(name: "\(base).jpg", type: "image/jpeg", data: jpeg)
        }
        return nil
        #else
        if let png = image.pngData(), png.count <= budget {
            return .file(name: "\(base).png", type: "image/png", data: png)
        }
        if let jpeg = image.jpegData(compressionQuality: 0.9), jpeg.count <= budget {
            return .file(name: "\(base).jpg", type: "image/jpeg", data: jpeg)
        }
        return nil
        #endif
    }

    /// The file, if its size is known and within `budget`.
    static func file(at url: URL, budget: Int) -> Item? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= budget,
              let data = try? Data(contentsOf: url), data.count <= budget
        else { return nil }
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? ""
        return .file(name: url.lastPathComponent, type: type, data: data)
    }

    private static func fileName(suggested: String?, url: URL?, type: UTType?) -> String {
        let base: String
        if let suggested, !suggested.isEmpty {
            base = suggested
        } else if let last = url?.lastPathComponent, !last.isEmpty {
            base = last
        } else {
            base = "shared"
        }
        if !(base as NSString).pathExtension.isEmpty {
            return base
        }
        if let ext = url?.pathExtension, !ext.isEmpty {
            return "\(base).\(ext)"
        }
        if let ext = type?.preferredFilenameExtension, !ext.isEmpty {
            return "\(base).\(ext)"
        }
        return base
    }

    private static func mimeType(url: URL?, type: UTType?) -> String {
        if let mime = type?.preferredMIMEType, !mime.isEmpty {
            return mime
        }
        if let ext = url?.pathExtension, !ext.isEmpty,
           let inferred = UTType(filenameExtension: ext)?.preferredMIMEType {
            return inferred
        }
        return ""
    }

    private static let bplistMagic = Data("bplist00".utf8)

    private static func unarchivedImage(from data: Data) -> PlatformImage? {
        guard data.starts(with: bplistMagic) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: PlatformImage.self, from: data)
    }

    private static func imageBaseName(_ suggestedName: String?) -> String {
        guard let suggested = suggestedName, !suggested.isEmpty else { return "shared" }
        let ext = (suggested as NSString).pathExtension
        if !ext.isEmpty, let ut = UTType(filenameExtension: ext), ut.conforms(to: .image) {
            let stem = (suggested as NSString).deletingPathExtension
            return stem.isEmpty ? "shared" : stem
        }
        return suggested
    }
}
