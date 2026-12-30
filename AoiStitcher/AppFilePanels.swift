import AppKit
import Foundation

/// App-owned labels live in the Chinese string catalog. AppKit localizes the
/// rest of the standard panel using the app bundle's supported languages.
@MainActor enum AppFilePanels {
    static func open(title: String, prompt: String = "打开", message: String? = nil) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = localized(title)
        panel.prompt = localized(prompt)
        if let message { panel.message = localized(message) }
        return panel
    }

    static func save(title: String, fileName: String, prompt: String = "导出") -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = localized(title)
        panel.prompt = localized(prompt)
        panel.nameFieldLabel = String(localized: "文件名：")
        panel.nameFieldStringValue = fileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        return panel
    }

    private static func localized(_ value: String) -> String {
        String(localized: String.LocalizationValue(stringLiteral: value))
    }
}

/// Give common file failures a useful Chinese explanation, even when macOS is
/// running in another language. Keep the original error available for details.
nonisolated enum AppUserFacingError {
    static func message(for error: Error, action: String = "操作") -> String {
        let nsError = error as NSError
        let explanation: String?
        if nsError.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: nsError.code) {
            case .fileReadNoPermission, .fileWriteNoPermission:
                explanation = String(localized: "没有访问该文件或文件夹的权限，请重新选择位置并授权访问。")
            case .fileNoSuchFile, .fileReadNoSuchFile:
                explanation = String(localized: "找不到该文件，它可能已被移动、改名或删除，请重新选择。")
            case .fileWriteOutOfSpace:
                explanation = String(localized: "磁盘空间不足，请释放空间或选择其他保存位置。")
            case .fileWriteVolumeReadOnly:
                explanation = String(localized: "所选磁盘或文件夹为只读，请选择可写入的保存位置。")
            case .fileWriteFileExists:
                explanation = String(localized: "已存在同名文件，请更改文件名或选择其他保存位置。")
            case .fileReadCorruptFile:
                explanation = String(localized: "文件已损坏或格式不受支持，请选择其他文件。")
            case .userCancelled:
                return String(localized: "已取消操作。")
            default:
                explanation = nil
            }
        } else if nsError.domain == NSPOSIXErrorDomain {
            switch nsError.code {
            case 1, 13:
                explanation = String(localized: "没有访问该文件或文件夹的权限，请重新选择位置并授权访问。")
            case 2:
                explanation = String(localized: "找不到该文件，它可能已被移动、改名或删除，请重新选择。")
            case 28:
                explanation = String(localized: "磁盘空间不足，请释放空间或选择其他保存位置。")
            case 30:
                explanation = String(localized: "所选磁盘或文件夹为只读，请选择可写入的保存位置。")
            default:
                explanation = nil
            }
        } else {
            explanation = nil
        }
        if let explanation { return String(localized: "\(action)失败：\(explanation)") }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return message(for: underlying, action: action)
        }
        if let description = (error as? LocalizedError)?.errorDescription, !description.isEmpty {
            return String(localized: "\(action)失败：\(description)")
        }
        return String(localized: "\(action)失败，请重试或选择其他文件和保存位置。错误代码：\(nsError.domain)（\(nsError.code)）。")
    }

    static func details(for error: Error) -> String {
        (error as NSError).localizedDescription
    }
}
