import Foundation
import CoreGraphics

nonisolated enum ExportEdge: String, CaseIterable, Identifiable, Codable {
    case short, long

    var id: String { rawValue }
    var title: String { self == .short ? "短边" : "长边" }
}

nonisolated enum ExportSizingError: LocalizedError {
    case invalidSize, tooLarge

    var errorDescription: String? {
        switch self {
        case .invalidSize: return "导出像素需为 200 至 16384 的整数。"
        case .tooLarge: return "导出尺寸超过 6400 万像素或单边 16384 像素，请减小像素值。"
        }
    }
}

nonisolated enum ExportSizing {
    static let minimumPixels = 200
    static let maximumDimension = 16_384
    static let maximumPixelCount: Int64 = 64_000_000

    static func outputSize(for logicalSize: CGSize, pixels: Int, edge: ExportEdge) throws -> CGSize {
        let widthIsFixed = edge == .short
            ? logicalSize.width <= logicalSize.height
            : logicalSize.width >= logicalSize.height
        return try outputSize(for: logicalSize, pixels: pixels, widthIsFixed: widthIsFixed)
    }

    static func outputSize(for logicalSize: CGSize, width: Int) throws -> CGSize {
        try outputSize(for: logicalSize, pixels: width, widthIsFixed: true)
    }

    private static func outputSize(for logicalSize: CGSize, pixels: Int,
                                   widthIsFixed: Bool) throws -> CGSize {
        guard (minimumPixels...maximumDimension).contains(pixels),
              logicalSize.width.isFinite, logicalSize.height.isFinite,
              logicalSize.width > 0, logicalSize.height > 0 else {
            throw ExportSizingError.invalidSize
        }
        let other = (CGFloat(pixels) * (widthIsFixed
            ? logicalSize.height / logicalSize.width
            : logicalSize.width / logicalSize.height)).rounded()
        guard other.isFinite, other >= 1, other <= CGFloat(maximumDimension) else {
            throw ExportSizingError.tooLarge
        }
        let width = widthIsFixed ? pixels : Int(other)
        let height = widthIsFixed ? Int(other) : pixels
        guard Int64(width) * Int64(height) <= maximumPixelCount else {
            throw ExportSizingError.tooLarge
        }
        return CGSize(width: width, height: height)
    }
}
