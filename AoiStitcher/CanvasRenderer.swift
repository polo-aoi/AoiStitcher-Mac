import AppKit
import ImageIO
import UniformTypeIdentifiers

nonisolated struct CanvasRenderLayer {
    var id: UUID
    var image: CGImage?
    var source: PhotoSource?
    var detail: DetailTile?
    var texture: CGImage?
    var center: CGPoint
    var size: CGSize
    var rotation: CGFloat
    var opacity: CGFloat
    var color: CanvasColor
    var bounds: CGRect

    @MainActor init(_ layer: CanvasLayer, preview: Bool) {
        id = layer.id
        source = layer.photo?.croppedImage == nil ? layer.photo?.source : nil
        image = preview ? (layer.previewImage ?? layer.image) : layer.image
        texture = layer.texture; center = layer.center; size = layer.size
        rotation = layer.rotation; opacity = layer.opacity; color = layer.color
        let radians = layer.rotation * .pi / 180
        let width = abs(cos(radians)) * layer.size.width + abs(sin(radians)) * layer.size.height
        let height = abs(sin(radians)) * layer.size.width + abs(cos(radians)) * layer.size.height
        bounds = CGRect(x: layer.center.x - width / 2, y: layer.center.y - height / 2,
                        width: width, height: height)
    }
}

nonisolated struct CanvasRenderSnapshot {
    var size: CGSize
    var background: CanvasColor
    var layers: [CanvasRenderLayer]
    var sourceURLs: [URL]
    var protectedInputs: [URL]
    @MainActor init(_ document: CanvasDocument, preview: Bool = false) {
        size = document.size; background = document.background
        sourceURLs = document.layers.compactMap { $0.kind == .photo ? $0.photo?.url : nil }
        protectedInputs = sourceURLs + document.layers.compactMap(\.paperSourceURL)
        if !preview {
            protectedInputs += document.layers.flatMap { $0.photo?.watermarks.compactMap(\.sourceURL) ?? [] }
        }
        // Normalize here as a compatibility guard for documents created by
        // older builds or callers that construct a snapshot directly.
        layers = CanvasLayerOrdering.normalized(document.layers)
            .map { CanvasRenderLayer($0, preview: preview) }
    }
}

nonisolated enum CanvasExportError: LocalizedError {
    case invalidSize, tooLarge, renderFailed, encodeFailed
    var errorDescription: String? {
        switch self {
        case .invalidSize: return "导出像素需为 200 至 16384 的整数。"
        case .tooLarge: return "导出尺寸超过 6400 万像素或单边 16384 像素，请减小导出像素或调整画布比例。"
        case .renderFailed: return "无法分配导出图片所需的内存，请减小导出像素。"
        case .encodeFailed: return "无法生成图片文件，请重试。"
        }
    }
}

nonisolated enum CanvasRenderer {
    // All callers use top-left coordinates, including the bitmap exporter.
    static func draw(_ snapshot: CanvasRenderSnapshot, in context: CGContext,
                     interpolationQuality: CGInterpolationQuality = .high) {
        try? paint(snapshot, in: context, interpolationQuality: interpolationQuality, exporting: false)
    }

    private static func paint(_ snapshot: CanvasRenderSnapshot, in context: CGContext,
                              interpolationQuality: CGInterpolationQuality, exporting: Bool) throws {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: CGRect(origin: .zero, size: snapshot.size))
        context.setFillColor(snapshot.background.cgColor)
        context.fill(CGRect(origin: .zero, size: snapshot.size))
        context.interpolationQuality = interpolationQuality
        let visibleRect = context.boundingBoxOfClipPath
        for layer in snapshot.layers where layer.bounds.intersects(visibleRect) {
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: layer.center.x, y: layer.center.y)
            context.rotate(by: layer.rotation * .pi / 180)
            context.setAlpha(layer.opacity)
            let rectangle = CGRect(x: -layer.size.width / 2, y: -layer.size.height / 2,
                                   width: layer.size.width, height: layer.size.height)
            if exporting, let source = layer.source {
                try autoreleasepool { drawImage(try source.pixels(), in: rectangle, context: context) }
            } else if let tile = layer.detail {
                drawImage(tile.image, in: tile.rect(in: rectangle), context: context)
            } else if let image = layer.image {
                drawImage(image, in: rectangle, context: context)
            } else {
                context.setFillColor(layer.color.cgColor); context.fill(rectangle)
                if let texture = layer.texture {
                    context.setBlendMode(.multiply)
                    drawImage(texture, in: rectangle, context: context)
                }
            }
        }
    }

    static func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        // Quartz image data is bottom-up; flip locally to keep photographs upright.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    static func outputSize(for snapshot: CanvasRenderSnapshot, width: Int) throws -> CGSize {
        try checkedOutputSize { try ExportSizing.outputSize(for: snapshot.size, width: width) }
    }

    static func outputSize(for snapshot: CanvasRenderSnapshot, pixels: Int, edge: ExportEdge) throws -> CGSize {
        try checkedOutputSize { try ExportSizing.outputSize(for: snapshot.size, pixels: pixels, edge: edge) }
    }

    private static func checkedOutputSize(_ calculate: () throws -> CGSize) throws -> CGSize {
        do { return try calculate() }
        catch ExportSizingError.invalidSize { throw CanvasExportError.invalidSize }
        catch ExportSizingError.tooLarge { throw CanvasExportError.tooLarge }
    }

    static func makeImage(_ snapshot: CanvasRenderSnapshot, width: Int) throws -> CGImage {
        let size = try outputSize(for: snapshot, width: width)
        return try makeImage(snapshot, outputSize: size)
    }

    static func makeImage(_ snapshot: CanvasRenderSnapshot, pixels: Int, edge: ExportEdge) throws -> CGImage {
        let size = try outputSize(for: snapshot, pixels: pixels, edge: edge)
        return try makeImage(snapshot, outputSize: size)
    }

    private static func makeImage(_ snapshot: CanvasRenderSnapshot, outputSize size: CGSize,
                                  whiteMatte: Bool = false) throws -> CGImage {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CanvasExportError.renderFailed
        }
        if whiteMatte {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
        }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: size.width / snapshot.size.width, y: -size.height / snapshot.size.height)
        try paint(snapshot, in: context, interpolationQuality: .high, exporting: true)
        guard let image = context.makeImage() else { throw CanvasExportError.renderFailed }
        return image
    }

    static func export(_ snapshot: CanvasRenderSnapshot, width: Int, png: Bool, to url: URL) throws {
        let size = try outputSize(for: snapshot, width: width)
        try export(snapshot, outputSize: size, png: png, to: url)
    }

    static func export(_ snapshot: CanvasRenderSnapshot, pixels: Int, edge: ExportEdge,
                       png: Bool, to url: URL) throws {
        let size = try outputSize(for: snapshot, pixels: pixels, edge: edge)
        try export(snapshot, outputSize: size, png: png, to: url)
    }

    private static func export(_ snapshot: CanvasRenderSnapshot, outputSize size: CGSize,
                               png: Bool, to url: URL) throws {
        try ExportFileSafety.validate(destination: url, inputs: snapshot.protectedInputs)
        let image = try makeImage(snapshot, outputSize: size, whiteMatte: !png)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, (png ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil) else {
            throw CanvasExportError.encodeFailed
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CanvasExportError.encodeFailed }
        try ExportFileSafety.write(data as Data, to: url, protecting: snapshot.protectedInputs)
    }
}
