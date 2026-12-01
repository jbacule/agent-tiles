import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// A file waiting in the message box.
struct PendingAttachment: Identifiable {
    let id = UUID()
    var name: String
    var data: Data
    /// Set for pictures.
    var preview: UIImage?

    static let maxFileBytes = 20 * 1024 * 1024
    static let maxTotalBytes = 40 * 1024 * 1024

    /// A photo from the library: scaled to fit 2048px and saved as JPEG (Claude doesn't need more, and it keeps
    /// the upload small).
    static func photo(_ data: Data, index: Int) -> PendingAttachment? {
        guard let image = UIImage(data: data) else { return nil }
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 2048 / max(longest, 1))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let jpeg = scaled.jpegData(compressionQuality: 0.85) else { return nil }
        let stamp = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash))
        return PendingAttachment(name: "Photo \(stamp) \(index).jpg", data: jpeg, preview: scaled)
    }

    /// A file picked in Files. Nil (with a reason) when it can't be read or is too big.
    static func file(at url: URL) -> Result<PendingAttachment, PickError> {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return .failure(.unreadable(url.lastPathComponent)) }
        guard data.count <= maxFileBytes else { return .failure(.tooBig(url.lastPathComponent)) }
        let isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
        return .success(PendingAttachment(name: url.lastPathComponent, data: data,
                                          preview: isImage ? UIImage(data: data) : nil))
    }

    enum PickError: Error {
        case unreadable(String)
        case tooBig(String)

        var message: String {
            switch self {
            case .unreadable(let name): "Couldn't read \(name)."
            case .tooBig(let name): "\(name) is over 20 MB."
            }
        }
    }
}

/// The files waiting to be sent, above the message box, as chips like Claude's terminal prompt shows them:
/// `[Image #3]` for pictures (numbered as Claude will number them), the file name for other files.
struct AttachmentStrip: View {
    @Binding var attachments: [PendingAttachment]
    var firstImageNumber = 1

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(labels.enumerated()), id: \.element.id) { _, item in
                    HStack(spacing: 6) {
                        if let preview = item.attachment.preview {
                            Image(uiImage: preview).resizable().scaledToFill()
                                .frame(width: 20, height: 20)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        } else {
                            Image(systemName: "doc").font(.system(size: 12)).foregroundStyle(Theme.accent)
                        }
                        Text(item.label)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .lineLimit(1)
                        Button { attachments.removeAll { $0.id == item.id } } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.muted)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(item.label)")
                    }
                    .padding(.leading, 6).padding(.trailing, 4).frame(height: 30)
                    .background(Capsule().fill(Theme.accent.opacity(0.14)))
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.3)))
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var labels: [(id: UUID, label: String, attachment: PendingAttachment)] {
        var number = firstImageNumber
        return attachments.map { item in
            guard item.preview != nil else { return (item.id, item.name, item) }
            defer { number += 1 }
            return (item.id, "[Image #\(number)]", item)
        }
    }
}

/// Pictures in a conversation item. One shows large; several sit in a row. Tap one to see it full screen.
struct ImageGallery: View {
    let images: [Data]
    var alignment: HorizontalAlignment = .leading
    @State private var opened: OpenedImage?

    var body: some View {
        let decoded = images.compactMap(UIImage.init(data:))
        Group {
            if decoded.count == 1, let image = decoded.first {
                thumb(image, maxHeight: 260)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(decoded.enumerated()), id: \.offset) { _, image in thumb(image, maxHeight: 150) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
        .fullScreenCover(item: $opened) { ImageViewer(image: $0.image) }
    }

    private func thumb(_ image: UIImage, maxHeight: CGFloat) -> some View {
        Button { opened = OpenedImage(image: image) } label: {
            // Sized to the picture's own shape, so the rounded border hugs it.
            let ratio = image.size.height > 0 ? image.size.width / image.size.height : 1
            Image(uiImage: image)
                .resizable()
                .aspectRatio(ratio, contentMode: .fit)
                .frame(maxWidth: maxHeight * ratio, maxHeight: maxHeight)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Picture")
    }
}

private struct OpenedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// A picture full screen: pinch to zoom, double-tap to toggle zoom, share or save it.
private struct ImageViewer: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(offset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gesture(
                    MagnifyGesture()
                        .onChanged { scale = min(max(lastScale * $0.magnification, 1), 6) }
                        .onEnded { _ in
                            lastScale = scale
                            if scale == 1 { offset = .zero; lastOffset = .zero }
                        }
                        .simultaneously(with: DragGesture()
                            .onChanged { value in
                                guard scale > 1 else { return }
                                offset = CGSize(width: lastOffset.width + value.translation.width,
                                                height: lastOffset.height + value.translation.height)
                            }
                            .onEnded { _ in lastOffset = offset })
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeOut(duration: 0.2)) {
                        scale = scale > 1 ? 1 : 2.5
                        lastScale = scale
                        offset = .zero
                        lastOffset = .zero
                    }
                }
            HStack(spacing: 10) {
                ShareLink(item: Image(uiImage: image), preview: SharePreview("Picture", image: Image(uiImage: image))) {
                    circle("square.and.arrow.up")
                }
                .accessibilityLabel("Share")
                Button { dismiss() } label: { circle("xmark") }
                    .accessibilityLabel("Close")
            }
            .padding(16)
        }
    }

    private func circle(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Circle().fill(.white.opacity(0.18)))
    }
}
