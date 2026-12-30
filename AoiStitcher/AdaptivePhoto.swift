import SwiftUI
import AppKit
import ImageIO

/// A file-backed photo keeps its oriented geometry even while showing a small image.
nonisolated struct PhotoSource: Equatable, Sendable {
    let url: URL
    let revision: SourceFileRevision
    let size: CGSize

    init?(_ url: URL, expecting: SourceFileRevision? = nil) {
        guard let stamp = SourceFileRevision(url), expecting == nil || expecting == stamp,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, Double(width) * Double(height) <= 160_000_000 else { return nil }
        self.url = url
        revision = stamp
        let rotated = (5...8).contains(info[kCGImagePropertyOrientation] as? Int ?? 1)
        size = CGSize(width: rotated ? height : width, height: rotated ? width : height)
    }

    func pixels(maximum: Int = Int.max) throws -> CGImage {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        try revision.validate(url)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maximum, Int(max(size.width, size.height))),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw ExportFileError.changedSource(url.lastPathComponent) }
        try revision.validate(url)
        return image
    }
}

/// A normalized window in the oriented photograph. Only retain the visible
/// part of a large zoomed image, including a guard band for small pans.
nonisolated struct DetailRequest: Equatable, Sendable {
    let url: URL
    let revision: SourceFileRevision?
    let limit: Int
    let region: CGRect
    let token: UUID

    init?(url: URL?, revision: SourceFileRevision?, token: UUID, base: CGImage,
          frame: CGRect, visible: CGRect, scale: CGFloat) {
        let clip = frame.intersection(visible)
        let pixels = max(frame.width, frame.height) * scale
        guard let url, !clip.isNull, !clip.isEmpty, pixels.isFinite, pixels > CGFloat(max(base.width, base.height)),
              scale > 0, frame.width > 0, frame.height > 0 else { return nil }
        self.url = url
        self.revision = revision
        self.token = token
        limit = Int(ceil(min(pixels, 160_000_000) / 256)) * 256
        let box = clip.insetBy(dx: -48 / scale, dy: -48 / scale).intersection(frame)
        region = CGRect(x: (box.minX - frame.minX) / frame.width, y: (box.minY - frame.minY) / frame.height,
                        width: box.width / frame.width, height: box.height / frame.height)
    }
}

nonisolated struct DetailTile: Sendable {
    let request: DetailRequest
    let image: CGImage
    let region: CGRect

    func rect(in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + region.minX * frame.width, y: frame.minY + region.minY * frame.height,
               width: region.width * frame.width, height: region.height * frame.height)
    }

    func covers(_ next: DetailRequest) -> Bool {
        request.token == next.token && request.url == next.url && request.revision == next.revision &&
            (request.region == next.region || region.contains(next.region))
    }
}

/// Serialize expensive ImageIO jobs across the three editors. Cancellation
/// invalidates queued work as well as a stale result of an in-flight decode.
actor DetailDecoder {
    static let shared = DetailDecoder()
    func tile(_ request: DetailRequest) -> DetailTile? {
        autoreleasepool {
            guard !Task.isCancelled,
                  let source = PhotoSource(request.url, expecting: request.revision),
                  let full = try? source.pixels(maximum: request.limit), !Task.isCancelled else { return nil }
            let width = CGFloat(full.width), height = CGFloat(full.height)
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let window = request.region.applying(.init(scaleX: width, y: height)).integral.intersection(bounds)
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            guard window.width * window.height < width * height * 0.8 else {
                return DetailTile(request: request, image: full, region: unit)
            }
            // CGImage.cropping alone can retain the full source bitmap.
            guard let piece = full.cropping(to: window),
                  let context = CGContext(data: nil, width: piece.width, height: piece.height,
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(piece, in: CGRect(origin: .zero, size: window.size))
            guard let image = context.makeImage() else { return nil }
            return DetailTile(request: request, image: image,
                              region: window.applying(.init(scaleX: 1 / width, y: 1 / height)))
        }
    }
}

struct AdaptivePhoto: View {
    let base: CGImage
    let url: URL?
    let revision: SourceFileRevision?
    let token: UUID
    let frame: CGRect
    let visible: CGRect
    var magnification: CGFloat = 1
    @Environment(\.displayScale) private var scale
    @State private var tile: DetailTile?

    var body: some View {
        let request = DetailRequest(url: url, revision: revision, token: token, base: base,
                                    frame: frame, visible: visible, scale: scale * magnification)
        let current = tile.flatMap { value in request.flatMap { value.covers($0) ? value : nil } }
        let rect = current?.rect(in: frame) ?? frame
        Image(decorative: current?.image ?? base, scale: 1)
            .resizable().interpolation(.high)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .task(id: request) {
                guard let request else { tile = nil; return }
                if tile?.request == request { return }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                let result = await DetailDecoder.shared.tile(request)
                guard !Task.isCancelled else { return }
                tile = result
            }
            .onDisappear { tile = nil }
    }
}
