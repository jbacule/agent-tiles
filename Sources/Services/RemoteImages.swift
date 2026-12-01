import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures for the iPhone chat: any image (PNG, JPEG, HEIC, GIF, WebP…) scaled to fit 1600px and saved as JPEG,
/// so a screenshot or photo travels in a few hundred KB.
enum RemoteImages {
    static let maxPixels = 1600
    /// Image files larger than this aren't read.
    static let maxFileBytes = 30 * 1024 * 1024
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "bmp"]

    static func thumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Absolute image paths a reply mentions (`/…/shot.png`, `~/Desktop/a.jpg`), for files that exist.
    static func paths(in text: String) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var found: [String] = []
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`\"'()[]<>"))
        for raw in text.components(separatedBy: separators) {
            var token = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?*"))
            if token.hasPrefix("~/") { token = home + token.dropFirst() }
            guard token.hasPrefix("/"), imageExtensions.contains((token as NSString).pathExtension.lowercased()),
                  !found.contains(token) else { continue }
            let attributes = try? FileManager.default.attributesOfItem(atPath: token)
            guard let size = attributes?[.size] as? Int, size > 0, size <= maxFileBytes else { continue }
            found.append(token)
        }
        return Array(found.prefix(6))
    }

    /// Where files sent from the phone are saved: one folder per prompt, in the Mac's temporary folder.
    static func saveUploads(_ files: [RemoteFile]) throws -> [URL] {
        let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Agent Tiles Uploads", isDirectory: true)
            .appendingPathComponent(stamp + "-" + UUID().uuidString.prefix(4), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var used: Set<String> = []
        return try files.map { file in
            var name = (file.name as NSString).lastPathComponent
            if name.isEmpty || name.hasPrefix(".") { name = "file" + name }
            let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
            var n = 2
            while used.contains(name) {
                name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
                n += 1
            }
            used.insert(name)
            let url = dir.appendingPathComponent(name)
            try file.data.write(to: url)
            return url
        }
    }
}
