import SwiftUI
import Combine
import AppKit
import ImageIO
import UniformTypeIdentifiers

nonisolated struct CanvasColor: Equatable {
    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat
    var alpha: CGFloat = 1

    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.deviceRGB) ?? .white
        red = rgb.redComponent; green = rgb.greenComponent
        blue = rgb.blueComponent; alpha = rgb.alphaComponent
    }

    var nsColor: NSColor { NSColor(deviceRed: red, green: green, blue: blue, alpha: alpha) }
    var cgColor: CGColor { nsColor.cgColor }
    static let white = CanvasColor(.white)
    static let clear = CanvasColor(.clear)
}

nonisolated enum CanvasLayerKind: String { case photo, paper }
nonisolated enum CanvasPaperPlacement: String, CaseIterable, Identifiable, Sendable {
    case contain, cover
    var id: String { rawValue }
    var title: String { self == .contain ? "完整适配" : "铺满画布" }
}
nonisolated enum CanvasArrangementDirection: Equatable { case horizontal, vertical }
nonisolated struct CanvasArrangement: Equatable {
    var direction: CanvasArrangementDirection
    var margin: CGFloat
    var gap: CGFloat
}

nonisolated enum CanvasAspectRatio: String, CaseIterable, Identifiable {
    case square = "1:1", landscapePhoto = "3:2", portraitPhoto = "2:3"
    case landscape = "4:3", portrait = "3:4", widescreen = "16:9", tall = "9:16"
    case custom = "自定义"
    var id: String { rawValue }
    var value: CGFloat? {
        let parts = rawValue.split(separator: ":")
        guard parts.count == 2, let width = Double(parts[0]), let height = Double(parts[1]) else { return nil }
        return CGFloat(width / height)
    }

    /// Logical composition dimensions. Export pixels are selected separately.
    func size(forWidth width: CGFloat) -> CGSize? {
        guard let ratio = value, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: width / ratio)
    }

    static func ratio(width: CGFloat, height: CGFloat) -> CGFloat? {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return width / height
    }

    static func matching(_ size: CGSize) -> Self {
        guard let ratio = ratio(width: size.width, height: size.height) else { return .custom }
        return allCases.first { preset in
            guard let value = preset.value else { return false }
            return abs(ratio - value) < 0.000001
        } ?? .custom
    }
}

/// Canvas layers are stored in paint order (bottom to top). Papers are a
/// dedicated background group and must never paint above photos.
nonisolated enum CanvasLayerOrdering {
    static func normalized(_ layers: [CanvasLayer]) -> [CanvasLayer] {
        layers.filter { $0.kind == .paper } + layers.filter { $0.kind == .photo }
    }
}

nonisolated enum CanvasPaperStyle: String, CaseIterable, Identifiable {
    case plain = "纯色色纸", warm = "米色纸", fiber = "纤维纸", grid = "方格纸"
    var id: String { rawValue }
    var color: CanvasColor {
        switch self {
        case .plain: return .white
        case .warm: return CanvasColor(NSColor(deviceRed: 0.95, green: 0.91, blue: 0.82, alpha: 1))
        case .fiber: return CanvasColor(NSColor(deviceRed: 0.93, green: 0.94, blue: 0.92, alpha: 1))
        case .grid: return CanvasColor(NSColor(deviceWhite: 0.98, alpha: 1))
        }
    }
}

struct CanvasLayer: Identifiable {
    var id = UUID()
    var name: String
    var kind: CanvasLayerKind
    var image: CGImage?
    var previewImage: CGImage?
    var texture: CGImage?
    var photo: StitchItem?
    var center: CGPoint
    var size: CGSize
    var rotation: CGFloat = 0
    var opacity: CGFloat = 1
    var locked = false
    var color: CanvasColor = .white
    var paperSourceURL: URL? = nil
    var paperLibraryID: UUID? = nil
    var paperPlacement: CanvasPaperPlacement? = nil
    var preservesAspect: Bool { kind == .photo || image != nil }
}

struct CanvasDocument {
    var size = CGSize(width: 800, height: 600)
    var background = CanvasColor.white
    // Additive field for newer documents; legacy documents infer this from
    // their color and paper layers.
    var backgroundIsExplicit = false
    // Array order is the paint order, bottom to top.
    var layers: [CanvasLayer] = []
    var arrangement: CanvasArrangement?

    // Keep the pre-backgroundIsExplicit memberwise call shape available to
    // project files and older callers.
    init(size: CGSize = CGSize(width: 800, height: 600),
         background: CanvasColor = .white,
         layers: [CanvasLayer] = [],
         backgroundIsExplicit: Bool = false,
         arrangement: CanvasArrangement? = nil) {
        self.size = size
        self.background = background
        self.layers = layers
        self.backgroundIsExplicit = backgroundIsExplicit
        self.arrangement = arrangement
    }

    var aspectRatio: CGFloat { size.width / max(1, size.height) }
    var aspectPreset: CanvasAspectRatio { CanvasAspectRatio.matching(size) }
    var hasChosenBase: Bool { backgroundIsExplicit || background != .white }
    var showsCanvas: Bool { !layers.isEmpty || hasChosenBase }
    var hasContent: Bool { !layers.isEmpty || (hasChosenBase && background.alpha > 0) }
}

nonisolated enum CanvasGeometry {
    static func rotate(_ point: CGPoint, by degrees: CGFloat) -> CGPoint {
        let angle = degrees * .pi / 180
        return CGPoint(x: point.x * cos(angle) - point.y * sin(angle),
                       y: point.x * sin(angle) + point.y * cos(angle))
    }

    static func localPoint(_ point: CGPoint, center: CGPoint, rotation: CGFloat) -> CGPoint {
        rotate(CGPoint(x: point.x - center.x, y: point.y - center.y), by: -rotation)
    }

    static func worldPoint(_ point: CGPoint, center: CGPoint, rotation: CGFloat) -> CGPoint {
        let rotated = rotate(point, by: rotation)
        return CGPoint(x: center.x + rotated.x, y: center.y + rotated.y)
    }
}

nonisolated struct CanvasLoadedImage {
    var url: URL
    var image: CGImage
    var preview: CGImage
    var source: PhotoSource? = nil
    var size: CGSize { source?.size ?? CGSize(width: image.width, height: image.height) }
}

nonisolated enum CanvasImageLoader {
    static func loadPhoto(_ url: URL, maximum: Int = 1024) -> CanvasLoadedImage? {
        guard let source = PhotoSource(url), let preview = try? source.pixels(maximum: maximum) else { return nil }
        return CanvasLoadedImage(url: url, image: preview, preview: preview, source: source)
    }

    static func load(_ url: URL) -> CanvasLoadedImage? {
        guard let full = loadFullImage(url) else { return nil }
        return CanvasLoadedImage(url: url, image: full, preview: thumbnail(full))
    }

    static func loadFullImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
        // Decode with EXIF orientation applied, retaining the original pixel dimensions.
        let longest = max(width.intValue, height.intValue)
        guard longest > 0, Double(width.intValue) * Double(height.intValue) <= 160_000_000 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func thumbnail(_ image: CGImage, maximum: CGFloat = 1600) -> CGImage {
        let scale = min(1, maximum / CGFloat(max(image.width, image.height)))
        guard scale < 1,
              let context = CGContext(data: nil, width: max(1, Int(CGFloat(image.width) * scale)),
                                      height: max(1, Int(CGFloat(image.height) * scale)),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage() ?? image
    }

    static func paperTexture(_ style: CanvasPaperStyle) -> CGImage? {
        guard style != .plain else { return nil }
        let side = 512
        var seed: UInt32 = 42
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for index in stride(from: 0, to: side * side * 4, by: 4) {
            seed = seed &* 1664525 &+ 1013904223
            let grain = UInt8(225 + seed % 31)
            pixels[index] = grain; pixels[index + 1] = grain; pixels[index + 2] = grain
            pixels[index + 3] = 255
        }
        if style == .grid {
            context.setStrokeColor(CGColor(gray: 0.65, alpha: 1)); context.setLineWidth(0.7)
            for coordinate in stride(from: 0, through: side, by: 32) {
                context.move(to: CGPoint(x: coordinate, y: 0)); context.addLine(to: CGPoint(x: coordinate, y: side))
                context.move(to: CGPoint(x: 0, y: coordinate)); context.addLine(to: CGPoint(x: side, y: coordinate))
            }
            context.strokePath()
        } else if style == .fiber {
            context.setStrokeColor(CGColor(gray: 0.76, alpha: 0.5)); context.setLineWidth(0.6)
            for _ in 0..<1400 {
                seed = seed &* 1664525 &+ 1013904223
                let x = CGFloat(seed % 512)
                seed = seed &* 1664525 &+ 1013904223
                let y = CGFloat(seed % 512)
                context.move(to: CGPoint(x: x, y: y))
                context.addLine(to: CGPoint(x: x + CGFloat(seed % 12) - 6, y: y + CGFloat(seed % 5) - 2))
            }
            context.strokePath()
        }
        return context.makeImage()
    }
}

@MainActor final class CanvasStore: ObservableObject {
    static let maximumPaperLayers = 5
    @Published private(set) var document = CanvasDocument() {
        didSet { documentRevision &+= 1 }
    }
    private(set) var documentRevision: UInt64 = 0
    @Published var selectedID: UUID?
    @Published var isLoading = false
    @Published var isExporting = false
    @Published var message: String?
    @Published var fitRequest = 0
    @Published var displayedZoom: CGFloat = 1
    @Published private(set) var undoCount = 0
    @Published private(set) var redoCount = 0
    private var undoStack: [CanvasDocument] = []
    private var redoStack: [CanvasDocument] = []
    private var continuousChange = false
    private var lastColorEdit: (revision: UInt64, time: TimeInterval)?
    var selectedLayer: CanvasLayer? { document.layers.first { $0.id == selectedID } }
    var photoCount: Int { document.layers.filter { $0.kind == .photo }.count }
    var paperCount: Int { document.layers.filter { $0.kind == .paper }.count }

    /// An intentional transparent base needs no missing-background prompt.
    var hasBackground: Bool {
        paperCount > 0 || (document.hasChosenBase && document.background.alpha > 0)
    }
    var shouldWarnMissingBackground: Bool { photoCount > 0 && !hasBackground && !document.hasChosenBase }
    var missingBackgroundMessage: String? {
        shouldWarnMissingBackground ? "当前没有背景，是否继续导出？" : nil
    }

    /// Plain choices replace the complete paper stack in a single undo step.
    /// Coalesce only adjacent color-well changes, never other canvas edits.
    func setBackground(_ color: CanvasColor, fromColorPicker: Bool = false) {
        guard !isLoading, !isExporting else { return }
        guard !document.layers.contains(where: { $0.kind == .paper && $0.locked }) else {
            message = "有纸张图层已锁定，请先在「调节」的「画布图层」中解锁，再更换背景。"
            return
        }
        guard paperCount > 0 || !document.backgroundIsExplicit || document.background != color else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let coalesce = fromColorPicker && lastColorEdit?.revision == documentRevision
            && now - (lastColorEdit?.time ?? 0) < 0.6
        mutate(coalescing: coalesce) { doc in
            doc.layers.removeAll { $0.kind == .paper }
            doc.background = color
            doc.backgroundIsExplicit = true
        }
        lastColorEdit = fromColorPicker ? (documentRevision, now) : nil
        validateSelection()
    }

    func clearBackground() {
        setBackground(.clear)
    }

    func mutate(preservingArrangement: Bool = false, coalescing: Bool = false,
                _ action: (inout CanvasDocument) -> Void) {
        if !continuousChange && !coalescing { rememberChange() }
        var updated = document
        action(&updated)
        updated.layers = CanvasLayerOrdering.normalized(updated.layers)
        if !preservingArrangement, updated.arrangement != nil {
            let previousPhotos = document.layers.filter { $0.kind == .photo }
            let updatedPhotos = updated.layers.filter { $0.kind == .photo }
            let geometryChanged = document.size != updated.size || previousPhotos.count != updatedPhotos.count
                || zip(previousPhotos, updatedPhotos).contains { previous, next in
                    previous.id != next.id || previous.center != next.center || previous.size != next.size
                        || previous.rotation != next.rotation || previous.locked != next.locked
                        || previous.image !== next.image
                }
            if geometryChanged { updated.arrangement = nil }
        }
        document = updated
    }

    /// A native drag keeps its intermediate geometry outside the document.
    /// Commit once, and never overwrite an import, undo or another edit that
    /// arrived while that drag was in progress.
    @discardableResult
    func commitTransform(_ layer: CanvasLayer, expectedRevision: UInt64) -> Bool {
        guard expectedRevision == documentRevision,
              let current = document.layers.first(where: { $0.id == layer.id }),
              !current.locked,
              layer.center.x.isFinite, layer.center.y.isFinite,
              layer.size.width.isFinite, layer.size.height.isFinite,
              layer.size.width > 0, layer.size.height > 0, layer.rotation.isFinite,
              current.center != layer.center || current.size != layer.size || current.rotation != layer.rotation else { return false }
        editLayer(layer.id) {
            $0.center = layer.center
            $0.size = layer.size
            $0.rotation = layer.rotation
        }
        return true
    }

    private func rememberChange() {
        undoStack.append(document)
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
        updateHistoryCounts()
    }

    func beginContinuousChange() {
        guard !continuousChange else { return }
        rememberChange(); continuousChange = true
    }

    func endContinuousChange() { continuousChange = false }
    private func updateHistoryCounts() { undoCount = undoStack.count; redoCount = redoStack.count }
    func undo() {
        endContinuousChange()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document); document = previous; validateSelection(); updateHistoryCounts()
    }

    func redo() {
        endContinuousChange()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document); document = next; validateSelection(); updateHistoryCounts()
    }

    private func validateSelection() {
        if !document.layers.contains(where: { $0.id == selectedID }) { selectedID = nil }
    }

    func editSelected(_ action: (inout CanvasLayer) -> Void) {
        guard let id = selectedID else { return }
        editLayer(id, action)
    }

    func editLayer(_ id: UUID, preservingPaperPlacement: Bool = false,
                   _ action: (inout CanvasLayer) -> Void) {
        guard let index = document.layers.firstIndex(where: { $0.id == id }),
              !document.layers[index].locked else { return }
        mutate { doc in
            let previous = doc.layers[index]
            action(&doc.layers[index])
            if !preservingPaperPlacement, previous.kind == .paper,
               previous.center != doc.layers[index].center || previous.size != doc.layers[index].size
                || previous.rotation != doc.layers[index].rotation {
                doc.layers[index].paperPlacement = nil
            }
        }
    }

    func resizeCanvas(_ size: CGSize) {
        guard size.width.isFinite, size.height.isFinite else { return }
        let newSize = CGSize(width: min(8000, max(200, size.width)), height: min(8000, max(200, size.height)))
        guard newSize != document.size else { return }
        mutate { doc in
            let sx = newSize.width / doc.size.width, sy = newSize.height / doc.size.height
            // Preserve photo size relative to the artboard's short edge. Taking the
            // smaller per-step scale would shrink a layer on every ratio round trip.
            let scale = min(newSize.width, newSize.height) / min(doc.size.width, doc.size.height)
            for index in doc.layers.indices {
                if doc.layers[index].kind == .paper,
                   let placement = doc.layers[index].paperPlacement {
                    doc.layers[index].center = CGPoint(x: newSize.width / 2, y: newSize.height / 2)
                    doc.layers[index].size = paperSize(for: doc.layers[index], in: newSize, placement: placement)
                } else if !doc.layers[index].locked {
                    doc.layers[index].center.x *= sx; doc.layers[index].center.y *= sy
                    doc.layers[index].size.width *= scale; doc.layers[index].size.height *= scale
                }
            }
            doc.size = newSize
        }
        fitRequest += 1
    }

    /// Applies a preset ratio while retaining the current logical canvas
    /// width. Export pixels remain controlled by the export-width setting.
    func resizeCanvas(to ratio: CanvasAspectRatio) {
        guard let size = ratio.size(forWidth: document.size.width) else { return }
        resizeCanvas(size)
    }

    /// Applies a custom ratio while retaining the current logical canvas width.
    func resizeCanvas(toRatio ratio: CGFloat) {
        guard ratio.isFinite, ratio > 0 else { return }
        resizeCanvas(CGSize(width: document.size.width, height: document.size.width / ratio))
    }

    func swapCanvasOrientation() {
        let oldSize = document.size
        guard oldSize.width != oldSize.height else { return }
        let newSize = CGSize(width: oldSize.height, height: oldSize.width)
        // Resize the sheet around its center. Photos keep their size and rotation.
        let offset = CGPoint(x: (newSize.width - oldSize.width) / 2,
                             y: (newSize.height - oldSize.height) / 2)
        mutate { doc in
            doc.size = newSize
            for index in doc.layers.indices {
                if doc.layers[index].kind == .paper,
                   let placement = doc.layers[index].paperPlacement {
                    doc.layers[index].center = CGPoint(x: newSize.width / 2, y: newSize.height / 2)
                    doc.layers[index].size = paperSize(for: doc.layers[index], in: newSize, placement: placement)
                } else if !doc.layers[index].locked {
                    doc.layers[index].center.x += offset.x
                    doc.layers[index].center.y += offset.y
                }
            }
        }
        fitRequest += 1
    }

    @discardableResult func addPaper(_ style: CanvasPaperStyle) -> Bool {
        guard paperCount < Self.maximumPaperLayers else {
            message = "纸张最多添加 \(Self.maximumPaperLayers) 层。"
            return false
        }
        let layer = CanvasLayer(name: style.rawValue, kind: .paper,
                                texture: CanvasImageLoader.paperTexture(style),
                                center: CGPoint(x: document.size.width / 2, y: document.size.height / 2),
                                size: document.size, color: style.color, paperPlacement: .cover)
        mutate { doc in
            let firstPhoto = doc.layers.firstIndex { $0.kind == .photo } ?? doc.layers.count
            doc.layers.insert(layer, at: firstPhoto)
        }
        selectedID = layer.id
        return true
    }

    private enum PaperDestination {
        case replace(UUID)
        case append(resetBase: Bool)
    }

    private func paperDestination(addingLayer: Bool) -> PaperDestination? {
        if !addingLayer,
           let target = (selectedLayer?.kind == .paper ? selectedLayer : nil)
                ?? document.layers.first(where: { $0.kind == .paper }) {
            guard !target.locked else {
                message = "请先解锁当前纸张，再更换背景。"
                return nil
            }
            return .replace(target.id)
        }
        guard paperCount < Self.maximumPaperLayers else {
            message = "纸张最多添加 \(Self.maximumPaperLayers) 层。"
            return nil
        }
        return .append(resetBase: !addingLayer)
    }

    func usePaperImage(at url: URL, name: String, libraryID: UUID? = nil, addingLayer: Bool = false,
                       placement: CanvasPaperPlacement = .contain, onSuccess: (() -> Void)? = nil) {
        guard !isLoading, !isExporting, let destination = paperDestination(addingLayer: addingLayer) else { return }
        let revision = documentRevision
        isLoading = true
        let accessed = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = CanvasImageLoader.load(url)
            if accessed { url.stopAccessingSecurityScopedResource() }
            DispatchQueue.main.async {
                defer { self.isLoading = false }
                guard self.documentRevision == revision else { return }
                guard let loaded else {
                    self.message = "无法读取这张纸张，当前背景保持不变。"
                    return
                }
                self.installPaper(name: name, image: loaded.image, preview: loaded.preview,
                                  color: .white, source: loaded.url, libraryID: libraryID, destination: destination,
                                  placement: placement)
                onSuccess?()
            }
        }
    }

    @discardableResult
    func usePaperColor(_ color: CanvasColor, name: String, libraryID: UUID? = nil, addingLayer: Bool = false) -> Bool {
        guard !isLoading, !isExporting, let destination = paperDestination(addingLayer: addingLayer) else { return false }
        installPaper(name: name, image: nil, preview: nil, color: color,
                     libraryID: libraryID, destination: destination, placement: .cover)
        return true
    }

    private func installPaper(name: String, image: CGImage?, preview: CGImage?,
                              color: CanvasColor, source: URL? = nil, libraryID: UUID?, destination: PaperDestination,
                              placement: CanvasPaperPlacement) {
        var layer = CanvasLayer(name: name, kind: .paper, image: image, previewImage: preview,
                                center: CGPoint(x: document.size.width / 2, y: document.size.height / 2),
                                size: document.size, color: color, paperSourceURL: source, paperLibraryID: libraryID,
                                paperPlacement: placement)
        if image != nil {
            layer.size = paperSize(for: layer, in: document.size, placement: placement)
        }
        switch destination {
        case .replace(let id):
            guard let index = document.layers.firstIndex(where: { $0.id == id }),
                  document.layers[index].kind == .paper, !document.layers[index].locked else { return }
            layer.id = id
            mutate { $0.layers[index] = layer }
        case .append(let resetBase):
            guard paperCount < Self.maximumPaperLayers else { return }
            mutate { doc in
                // A regular library click replaces a plain base. An explicit
                // extra layer or drop retains the base underneath the paper.
                if resetBase {
                    doc.background = .white
                    doc.backgroundIsExplicit = false
                }
                let firstPhoto = doc.layers.firstIndex(where: { $0.kind == .photo }) ?? doc.layers.count
                doc.layers.insert(layer, at: firstPhoto)
            }
        }
        selectedID = layer.id
    }

    /// A library replacement permanently updates its linked image resources.
    /// Refresh history as well, so undo can restore placement without restoring cropped pixels.
    func refreshPaperLibraryImage(id: UUID, name: String, image: CGImage, preview: CGImage) {
        let aspect = CGFloat(image.width) / CGFloat(image.height)
        func refreshed(_ snapshot: CanvasDocument) -> CanvasDocument {
            var doc = snapshot
            let canvasCenter = CGPoint(x: doc.size.width / 2, y: doc.size.height / 2)
            func near(_ first: CGFloat, _ second: CGFloat) -> Bool {
                abs(first - second) <= max(1, abs(second)) * 0.000001
            }
            for index in doc.layers.indices where doc.layers[index].kind == .paper
                && doc.layers[index].paperLibraryID == id {
                var layer = doc.layers[index]
                let previousAspect = layer.image.map { CGFloat($0.width) / CGFloat($0.height) }
                    ?? layer.size.width / max(1, layer.size.height)
                let previousFill = fittedSize(aspect: previousAspect, in: doc.size, fill: true)
                let wasDefaultBackground = near(layer.center.x, canvasCenter.x)
                    && near(layer.center.y, canvasCenter.y)
                    && near(layer.rotation.truncatingRemainder(dividingBy: 360), 0)
                    && near(layer.size.width, previousFill.width)
                    && near(layer.size.height, previousFill.height)
                layer.name = name
                layer.image = image
                layer.previewImage = preview
                if let placement = layer.paperPlacement {
                    layer.size = paperSize(for: layer, in: doc.size, placement: placement)
                } else if wasDefaultBackground {
                    layer.size = fittedSize(aspect: aspect, in: doc.size, fill: true)
                } else {
                    layer.size = CGSize(width: layer.size.width, height: layer.size.width / aspect)
                }
                doc.layers[index] = layer
            }
            return doc
        }
        undoStack = undoStack.map(refreshed)
        redoStack = redoStack.map(refreshed)
        if document.layers.contains(where: { $0.kind == .paper && $0.paperLibraryID == id }) {
            document = refreshed(document)
        }
    }

    func importImages(as kind: CanvasLayerKind = .photo) {
        let panel = AppFilePanels.open(title: kind == .photo ? "导入画布照片" : "导入纸张图片", prompt: "导入")
        panel.allowedContentTypes = [.image]; panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = kind == .photo ? "选择要放入画布的照片" : "选择纸张纹理或背景图片"
        if panel.runModal() == .OK { importURLs(panel.urls, as: kind) }
    }

    func importURLs(_ urls: [URL], as kind: CanvasLayerKind = .photo, at point: CGPoint? = nil,
                    projectMode: ProjectImportMode? = nil,
                    paperPlacement: CanvasPaperPlacement = .contain) {
        guard !urls.isEmpty, !isLoading else { return }
        isLoading = true
        let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = urls.compactMap { kind == .photo ? CanvasImageLoader.loadPhoto($0) : CanvasImageLoader.load($0) }
            accessed.forEach { $0.stopAccessingSecurityScopedResource() }
            DispatchQueue.main.async {
                let failures = urls.count - loaded.count
                if projectMode != nil, failures > 0 {
                    self.message = "有 \(failures) 张照片无法读取，此次未导入，原有画布保持不变。"
                    self.isLoading = false
                    return
                }
                if projectMode == .replace {
                    self.beginContinuousChange()
                    self.clear()
                }
                self.addLoadedImages(loaded, as: kind, at: point, paperPlacement: paperPlacement)
                self.isLoading = false
                if failures > 0 { self.message = "有 \(failures) 个文件未能读取。请使用 PNG、JPEG、HEIC 或 TIFF 图片，单张图片不超过 1.6 亿像素。" }
            }
        }
    }

    func addLoadedImages(_ loaded: [CanvasLoadedImage], as kind: CanvasLayerKind, at point: CGPoint? = nil,
                         paperPlacement: CanvasPaperPlacement = .contain) {
        guard !loaded.isEmpty else { return }
        let assets: ArraySlice<CanvasLoadedImage>
        if kind == .paper {
            let available = max(0, Self.maximumPaperLayers - paperCount)
            guard available > 0 else {
                message = "纸张最多添加 \(Self.maximumPaperLayers) 层。"
                return
            }
            assets = loaded.prefix(available)
            if loaded.count > available {
                message = "已添加 \(available) 张纸张，纸张最多保留 \(Self.maximumPaperLayers) 层。"
            }
        } else {
            assets = loaded[...]
        }
        let wasEmpty = photoCount == 0
        beginContinuousChange()
        for (index, asset) in assets.enumerated() {
            let aspect = asset.size.width / asset.size.height
            let width = min(document.size.width * 0.42, document.size.height * 0.7 * aspect)
            let offset = CGFloat(index % 8) * 20
            let center = kind == .paper
                ? CGPoint(x: document.size.width / 2, y: document.size.height / 2)
                : point.map { CGPoint(x: $0.x + offset, y: $0.y + offset) }
                    ?? CGPoint(x: document.size.width / 2 + offset, y: document.size.height / 2 + offset)
            let image = NSImage(cgImage: asset.image, size: asset.size)
            var layer = CanvasLayer(name: asset.url.lastPathComponent, kind: kind,
                                    image: asset.image, previewImage: asset.preview,
                                    photo: kind == .photo ? StitchItem(url: asset.url, image: image, source: asset.source) : nil,
                                    center: center,
                                    size: kind == .paper ? document.size : CGSize(width: width, height: width / aspect),
                                    paperSourceURL: kind == .paper ? asset.url : nil,
                                    paperPlacement: kind == .paper ? paperPlacement : nil)
            if kind == .paper {
                layer.size = paperSize(for: layer, in: document.size, placement: paperPlacement)
            }
            mutate { doc in
                if kind == .paper {
                    // Paint order is bottom-to-top: insert after existing
                    // papers so a new paper sits above old papers but below
                    // every photo.
                    let firstPhoto = doc.layers.firstIndex { $0.kind == .photo } ?? doc.layers.count
                    doc.layers.insert(layer, at: firstPhoto)
                } else {
                    doc.layers.append(layer)
                }
            }
            selectedID = layer.id
        }
        if kind == .photo && wasEmpty && point == nil { arrange(horizontal: true, margin: 40, gap: 24, split: 0.5) }
        endContinuousChange()
        if wasEmpty { fitRequest += 1 }
    }

    var maximumArrangementGap: CGFloat {
        guard let arrangement = document.arrangement else { return 0 }
        let count = document.layers.filter { $0.kind == .photo && !$0.locked }.count
        let dimension = arrangement.direction == .horizontal ? document.size.width : document.size.height
        return maximumGap(count: count, dimension: dimension, margin: arrangement.margin)
    }

    func updateArrangement(margin: CGFloat? = nil, gap: CGFloat? = nil) {
        guard let arrangement = document.arrangement else { return }
        guard margin.map({ $0 != arrangement.margin }) == true || gap.map({ $0 != arrangement.gap }) == true else { return }
        arrange(horizontal: arrangement.direction == .horizontal,
                margin: margin ?? arrangement.margin, gap: gap ?? arrangement.gap)
    }

    private func maximumGap(count: Int, dimension: CGFloat, margin: CGFloat) -> CGFloat {
        guard count > 1 else { return 0 }
        // Reserve positive space for the photos even at the slider's endpoint.
        return max(0, (dimension - 2 * margin - 1) / CGFloat(count - 1))
    }

    func arrange(horizontal: Bool, margin: CGFloat, gap: CGFloat, split: CGFloat = 0.5) {
        let indices = document.layers.indices.filter { document.layers[$0].kind == .photo && !document.layers[$0].locked }
        guard !indices.isEmpty, margin.isFinite, gap.isFinite else { return }
        mutate(preservingArrangement: true) { doc in
            let dimension = horizontal ? doc.size.width : doc.size.height
            let otherDimension = horizontal ? doc.size.height : doc.size.width
            let safeMargin = min(max(0, margin), min(dimension, otherDimension) * 0.4)
            let available = dimension - safeMargin * 2
            let safeGap = min(max(0, gap), maximumGap(count: indices.count, dimension: dimension, margin: safeMargin))
            let ratios = indices.map { index -> CGFloat in
                let layer = doc.layers[index]
                let aspect: CGFloat
                if let photo = layer.photo, photo.source != nil {
                    aspect = photo.displayAspect
                } else if let image = layer.image {
                    aspect = CGFloat(image.width) / CGFloat(image.height)
                } else {
                    aspect = layer.size.width / max(0.000001, layer.size.height)
                }
                return horizontal ? max(0.000001, aspect) : 1 / max(0.000001, aspect)
            }
            let content = available - CGFloat(indices.count - 1) * safeGap
            let commonSide = min(otherDimension - 2 * safeMargin, content / ratios.reduce(0, +))
            let totalLength = commonSide * ratios.reduce(0, +) + CGFloat(indices.count - 1) * safeGap
            var position = (dimension - totalLength) / 2
            for (order, index) in indices.enumerated() {
                let length = commonSide * ratios[order]
                doc.layers[index].size = horizontal ? CGSize(width: length, height: commonSide)
                                                    : CGSize(width: commonSide, height: length)
                doc.layers[index].center = horizontal ? CGPoint(x: position + length / 2, y: otherDimension / 2)
                                                       : CGPoint(x: otherDimension / 2, y: position + length / 2)
                doc.layers[index].rotation = 0
                position += length + safeGap
            }
            doc.arrangement = CanvasArrangement(direction: horizontal ? .horizontal : .vertical,
                                                margin: safeMargin, gap: safeGap)
        }
    }

    private func fittedSize(aspect: CGFloat, in box: CGSize, fill: Bool = false) -> CGSize {
        let width = fill ? max(box.width, box.height * aspect) : min(box.width, box.height * aspect)
        return CGSize(width: max(1, width), height: max(1, width / max(0.001, aspect)))
    }

    private func paperSize(for layer: CanvasLayer, in canvas: CGSize,
                           placement: CanvasPaperPlacement) -> CGSize {
        guard let image = layer.image else { return canvas }
        let aspect = CGFloat(image.width) / CGFloat(image.height)
        let radians = layer.rotation * .pi / 180
        let cosine = abs(cos(radians)), sine = abs(sin(radians))
        let width: CGFloat
        if placement == .contain {
            width = min(canvas.width / (cosine + sine / aspect),
                        canvas.height / (sine + cosine / aspect))
        } else {
            width = max(cosine * canvas.width + sine * canvas.height,
                        aspect * (sine * canvas.width + cosine * canvas.height))
        }
        return CGSize(width: width, height: width / aspect)
    }

    func setSelectedPaperPlacement(_ placement: CanvasPaperPlacement) {
        guard let layer = selectedLayer, layer.kind == .paper else { return }
        let canvas = document.size
        editLayer(layer.id, preservingPaperPlacement: true) { paper in
            paper.paperPlacement = placement
            paper.center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            paper.size = paperSize(for: paper, in: canvas, placement: placement)
        }
    }

    func rotateSelectedPaper90() {
        guard let layer = selectedLayer, layer.kind == .paper, layer.image != nil else { return }
        let canvas = document.size
        editLayer(layer.id, preservingPaperPlacement: true) { paper in
            paper.rotation = (paper.rotation + 90).truncatingRemainder(dividingBy: 360)
            if let placement = paper.paperPlacement {
                paper.center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
                paper.size = paperSize(for: paper, in: canvas, placement: placement)
            }
        }
    }

    func fitSelected(fill: Bool) {
        guard let layer = selectedLayer else { return }
        if layer.kind == .paper {
            setSelectedPaperPlacement(fill ? .cover : .contain)
            return
        }
        let size = layer.preservesAspect ? fittedSize(aspect: layer.size.width / layer.size.height, in: document.size, fill: fill) : document.size
        let center = CGPoint(x: document.size.width / 2, y: document.size.height / 2)
        editSelected { $0.size = size; $0.center = center; $0.rotation = 0 }
    }

    func centerSelected() {
        let center = CGPoint(x: document.size.width / 2, y: document.size.height / 2)
        editSelected { $0.center = center }
    }

    func duplicateSelected() {
        guard var layer = selectedLayer else { return }
        if layer.kind == .paper && paperCount >= Self.maximumPaperLayers {
            message = "纸张最多添加 \(Self.maximumPaperLayers) 层。"
            return
        }
        layer.id = UUID(); layer.name += " 副本"; layer.locked = false
        layer.center.x += 20; layer.center.y += 20
        if layer.kind == .paper { layer.paperPlacement = nil }
        mutate { doc in
            let index = doc.layers.firstIndex(where: { $0.id == selectedID }) ?? doc.layers.count - 1
            doc.layers.insert(layer, at: min(doc.layers.count, index + 1))
        }
        selectedID = layer.id
    }

    func deleteSelected() {
        guard let layer = selectedLayer, !layer.locked else { return }
        mutate { $0.layers.removeAll { $0.id == layer.id } }; selectedID = nil
    }

    func toggleLock(_ id: UUID) {
        guard let index = document.layers.firstIndex(where: { $0.id == id }) else { return }
        mutate { $0.layers[index].locked.toggle() }
    }

    func reorderSelected(toTop: Bool) {
        guard let id = selectedID else { return }
        let rows = Array(CanvasLayerOrdering.normalized(document.layers).reversed())
        guard let layer = rows.first(where: { $0.id == id }) else { return }
        let photoRows = rows.filter { $0.kind == .photo }.count
        let index = toTop ? (layer.kind == .photo ? 0 : photoRows) : (layer.kind == .photo ? photoRows : rows.count)
        moveLayer(id, toListInsertionIndex: index)
    }

    // The list is top to bottom. The insertion index refers to the gap before
    // removing the dragged row, as supplied by NSTableView's drop indicator.
    @discardableResult func moveLayer(_ id: UUID, toListInsertionIndex insertion: Int) -> Bool {
        var layers = Array(CanvasLayerOrdering.normalized(document.layers).reversed())
        guard (0...layers.count).contains(insertion),
              let source = layers.firstIndex(where: { $0.id == id }),
              !layers[source].locked else { return false }
        let photoRows = layers.filter { $0.kind == .photo }.count
        let kind = layers[source].kind
        let lowerBound = kind == .photo ? 0 : photoRows
        let upperBound = kind == .photo ? photoRows : layers.count
        // A drop across the paper/photo boundary is clamped to the nearest
        // legal gap so the layer invariant cannot be violated.
        let legalInsertion = min(upperBound, max(lowerBound, insertion))
        let destination = legalInsertion > source ? legalInsertion - 1 : legalInsertion
        guard destination != source else { return false }
        let layer = layers.remove(at: source)
        layers.insert(layer, at: destination)
        mutate { $0.layers = Array(layers.reversed()) }
        selectedID = id
        return true
    }

    func updateCrop(_ item: StitchItem, layerID: UUID) {
        guard let image = item.displayImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        editLayer(layerID) {
            var saved = item
            if let original = $0.photo, original.source != nil { saved.image = original.image }
            $0.photo = saved; $0.image = image; $0.previewImage = CanvasImageLoader.thumbnail(image)
            $0.size.height = $0.size.width * CGFloat(image.height) / CGFloat(image.width)
        }
    }

    func replacePhoto(with url: URL, layerID: UUID) {
        guard !isLoading, !isExporting,
              let layer = document.layers.first(where: { $0.id == layerID }),
              layer.kind == .photo, !layer.locked else { return }
        let revision = documentRevision
        isLoading = true
        let accessed = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = CanvasImageLoader.loadPhoto(url)
            if accessed { url.stopAccessingSecurityScopedResource() }
            DispatchQueue.main.async {
                defer { self.isLoading = false }
                guard self.documentRevision == revision,
                      let current = self.document.layers.first(where: { $0.id == layerID }),
                      current.kind == .photo, !current.locked else { return }
                guard let loaded else {
                    self.message = "无法读取替换照片，原照片保持不变。"
                    return
                }
                let image = NSImage(cgImage: loaded.image, size: loaded.size)
                let item = StitchItem(url: loaded.url, image: image, source: loaded.source)
                self.editLayer(layerID) {
                    $0.name = loaded.url.lastPathComponent
                    $0.photo = item
                    $0.image = loaded.image
                    $0.previewImage = loaded.preview
                    $0.size.height = $0.size.width * loaded.size.height / loaded.size.width
                }
            }
        }
    }

    func replacePaperImage(with url: URL, layerID: UUID) {
        guard !isLoading, !isExporting,
              let layer = document.layers.first(where: { $0.id == layerID }),
              layer.kind == .paper, !layer.locked else { return }
        let revision = documentRevision
        isLoading = true
        let accessed = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = CanvasImageLoader.load(url)
            if accessed { url.stopAccessingSecurityScopedResource() }
            DispatchQueue.main.async {
                defer { self.isLoading = false }
                guard self.documentRevision == revision,
                      let current = self.document.layers.first(where: { $0.id == layerID }),
                      current.kind == .paper, !current.locked else { return }
                guard let loaded else {
                    self.message = "无法读取替换纸张，原纸张保持不变。"
                    return
                }
                let canvas = self.document.size
                self.editLayer(layerID, preservingPaperPlacement: true) { paper in
                    paper.name = loaded.url.deletingPathExtension().lastPathComponent
                    paper.image = loaded.image
                    paper.previewImage = loaded.preview
                    paper.texture = nil
                    paper.color = .white
                    paper.paperLibraryID = nil
                    paper.paperSourceURL = loaded.url
                    if let placement = paper.paperPlacement {
                        paper.size = self.paperSize(for: paper, in: canvas, placement: placement)
                        paper.center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
                    } else {
                        paper.size.height = paper.size.width * CGFloat(loaded.image.height) / CGFloat(loaded.image.width)
                    }
                }
            }
        }
    }

    func clear() {
        mutate { $0 = CanvasDocument(size: $0.size) }
        selectedID = nil
    }
}
