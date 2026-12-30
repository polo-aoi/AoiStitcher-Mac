import AppKit
import Foundation
import UniformTypeIdentifiers

/// Configure native panels without presenting them or accessing user files.
@MainActor enum AppFilePanelsRegressionTests {
    static func run() throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ description: String) throws {
            guard condition() else {
                throw NSError(domain: "AppFilePanelsRegressionTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: description])
            }
            checks += 1
        }

        _ = NSApplication.shared
        let open = AppFilePanels.open(title: "导入素材", prompt: "导入图片",
                                      message: "请选择照片，原始文件会保留。")
        open.allowedContentTypes = [.image]
        open.allowsMultipleSelection = true
        open.canChooseFiles = true
        open.canChooseDirectories = false
        try check(open.title == "导入素材" && open.prompt == "导入图片" &&
                  open.message == "请选择照片，原始文件会保留。",
                  "Image imports show their operation-specific Chinese instructions")
        try check(open.allowedContentTypes == [.image] && open.allowsMultipleSelection &&
                  open.canChooseFiles && !open.canChooseDirectories,
                  "Shared panel labels preserve the caller's image and multi-selection rules")

        let folder = AppFilePanels.open(title: "迁移素材库", prompt: "选择位置")
        folder.canChooseFiles = false
        folder.canChooseDirectories = true
        folder.allowsMultipleSelection = false
        try check(!folder.canChooseFiles && folder.canChooseDirectories && !folder.allowsMultipleSelection,
                  "The same factory supports single-folder selection without permitting files")
        try check(open !== folder && open.allowsMultipleSelection && !open.canChooseDirectories,
                  "Configuring another operation does not overwrite an existing import panel")

        let fileName = "My Holiday 中文照片.png"
        let save = AppFilePanels.save(title: "导出自由画布", fileName: fileName)
        save.allowedContentTypes = [.png]
        try check(save.title == "导出自由画布" && save.prompt == "导出" &&
                  save.nameFieldLabel == "文件名：",
                  "Exports consistently name the operation, action and filename field in Chinese")
        try check(save.nameFieldStringValue == fileName && save.allowedContentTypes == [.png],
                  "The save factory preserves multilingual filenames and the requested image format")
        try check(save.canCreateDirectories && !save.isExtensionHidden,
                  "Exports permit new folders and keep their image extension visible")
        let otherSave = AppFilePanels.save(title: "保存纸张", fileName: "纸张.jpg", prompt: "保存")
        otherSave.allowedContentTypes = [.jpeg]
        try check(otherSave !== save && otherSave.prompt == "保存" &&
                  otherSave.allowedContentTypes == [.jpeg] && save.allowedContentTypes == [.png],
                  "Independent exports retain their own action and file-format settings")
        try check(!open.isVisible && !folder.isVisible && !save.isVisible && !otherSave.isVisible,
                  "Configuring file operations never presents a modal dialog")

        let permission = NSError(domain: NSCocoaErrorDomain,
                                 code: CocoaError.fileWriteNoPermission.rawValue,
                                 userInfo: [NSLocalizedDescriptionKey: "You don't have permission."])
        let permissionMessage = AppUserFacingError.message(for: permission, action: "导出")
        try check(permissionMessage.hasPrefix("导出失败：") && permissionMessage.contains("权限") &&
                  !permissionMessage.contains("You don't"),
                  "An English system permission failure becomes an actionable Chinese export message")
        let space = NSError(domain: NSPOSIXErrorDomain, code: 28)
        try check(AppUserFacingError.message(for: space, action: "保存").contains("磁盘空间不足"),
                  "Low-level disk-full failures also explain how to recover in Chinese")
        let missing = NSError(domain: NSCocoaErrorDomain,
                              code: CocoaError.fileReadNoSuchFile.rawValue,
                              userInfo: [NSFilePathErrorKey: "/Volumes/Travel Disk/Holiday.jpg"])
        let wrapper = NSError(domain: "ExportWrapper", code: 1,
                              userInfo: [NSUnderlyingErrorKey: missing])
        try check(AppUserFacingError.message(for: wrapper, action: "打开").contains("重新选择"),
                  "Wrapped file failures keep the useful recovery instruction")
        let unknown = NSError(domain: "ThirdPartyDecoder", code: 999,
                              userInfo: [NSLocalizedDescriptionKey: "Decoder unavailable for Holiday.jpg"])
        let unknownMessage = AppUserFacingError.message(for: unknown, action: "读取")
        try check(unknownMessage.hasPrefix("读取失败") && unknownMessage.contains("999") &&
                  !unknownMessage.contains("Decoder unavailable"),
                  "Unknown failures keep the main message Chinese and retain a diagnostic code")
        try check(AppUserFacingError.details(for: unknown) == "Decoder unavailable for Holiday.jpg",
                  "Original diagnostic information and user filenames remain available unchanged")
        let custom = ChineseFileError()
        try check(AppUserFacingError.message(for: custom, action: "导出").contains("照片「Holiday.jpg」已移动"),
                  "App-provided Chinese explanations preserve the actual source filename")
        let cancelled = NSError(domain: NSCocoaErrorDomain, code: CocoaError.userCancelled.rawValue)
        try check(AppUserFacingError.message(for: cancelled, action: "导入") == "已取消操作。",
                  "Cancellation is not presented as a failed file operation")
        return checks
    }

    nonisolated private struct ChineseFileError: LocalizedError {
        var errorDescription: String? { "照片「Holiday.jpg」已移动，请重新选择。" }
    }
}
