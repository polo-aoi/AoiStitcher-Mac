import AppKit
import ImageIO

@MainActor enum PaperLibraryRegressionTests {
    private struct LegacyIndex: Encodable {
        let version: Int
        let folders: [PaperLibraryFolder]
        let items: [PaperLibraryItem]
    }

    static func run() async throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ description: String) throws {
            guard condition() else {
                throw NSError(domain: "PaperLibraryRegressionTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: description])
            }
            checks += 1
        }

        let manager = FileManager.default
        let fixture = manager.temporaryDirectory.appendingPathComponent("paper-filesystem-tests-\(UUID().uuidString)")
        try manager.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: fixture) }
        let defaultsName = "paper-recent-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let sharedRoot = fixture.appendingPathComponent("共享纸张", isDirectory: true)
        let first = PaperLibraryStore(directory: sharedRoot, trashOnDelete: false)
        let second = PaperLibraryStore(directory: sharedRoot, trashOnDelete: false)
        let sharedColor = first.createColor(named: "共享蓝", color: .blue, parentID: nil)!
        let blueFile = try Data(contentsOf: first.url(for: sharedColor))
        let pixel = NSBitmapImageRep(data: blueFile)?.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB)
        try check(pixel?.alphaComponent == 1 && (pixel?.blueComponent ?? 0) > 0.95 &&
                  (pixel?.redComponent ?? 1) < 0.05,
                  "The on-disk PNG contains the selected blue pixel, not transparent black")
        second.refreshFromDisk()
        try await waitUntil { second.items.count == 1 }
        let reloaded = PaperLibraryStore(directory: sharedRoot, trashOnDelete: false)
        try check(second.items.first?.id == sharedColor.id && reloaded.items.first?.color == sharedColor.color
                  && reloaded.items.first?.id == sharedColor.id, "A stale refresh preserves another editor's color and identity")
        let folder = first.createFolder(named: "混合", parentID: nil)!
        let nestedFolderID = first.createFolder(named: "子文件夹", parentID: folder)!
        let hiddenDoc = first.url(for: nestedFolderID).appendingPathComponent("资料.txt")
        try Data("document".utf8).write(to: hiddenDoc)
        first.removeFolder(id: folder)
        try check(manager.fileExists(atPath: hiddenDoc.path) && first.message?.contains("资料.txt") == true,
                  "Folder deletion leaves unlisted documents and every parent intact")
        try manager.removeItem(at: hiddenDoc)
        let hidden = hiddenDoc.deletingLastPathComponent().appendingPathComponent(".data")
        try Data("keep".utf8).write(to: hidden)
        first.removeFolder(id: folder)
        try check(manager.fileExists(atPath: hidden.path), "Hidden files are protected even in nested folders")
        try manager.removeItem(at: hidden)
        try manager.createSymbolicLink(at: hidden, withDestinationURL: sharedRoot)
        first.removeFolder(id: folder)
        try check(manager.fileExists(atPath: hidden.path), "A link is never followed or moved with its folder")
        try manager.removeItem(at: hidden)
        first.removeFolder(id: folder)
        try check(!manager.fileExists(atPath: hiddenDoc.deletingLastPathComponent().path), "An empty tree can be removed")
        let movedLibrary = fixture.appendingPathComponent("新纸张库", isDirectory: true)
        try manager.createDirectory(at: movedLibrary, withIntermediateDirectories: true)
        try PaperLibraryStore.copyLibrary(from: sharedRoot, to: movedLibrary)
        let migratedStore = PaperLibraryStore(directory: movedLibrary, trashOnDelete: false)
        try check(migratedStore.items.first?.id == sharedColor.id && first.directory == sharedRoot &&
                  manager.fileExists(atPath: sharedRoot.appendingPathComponent(sharedColor.fileName).path),
                  "One-time copy preserves identity and leaves the original intact")
        let recursiveTarget = movedLibrary.appendingPathComponent("recursive")
        try manager.createDirectory(at: recursiveTarget, withIntermediateDirectories: false)
        var nestedRejected = false
        do { try PaperLibraryStore.copyLibrary(from: movedLibrary, to: recursiveTarget) }
        catch { nestedRejected = true }
        try check(nestedRejected && migratedStore.directory == movedLibrary, "Reject overlapping migration folders")
        try manager.removeItem(at: recursiveTarget)
        let recentIDs = (0..<12).map { _ in UUID() }
        let sharedOriginal = sharedRoot.appendingPathComponent(sharedColor.fileName)
        let sharedOriginalData = try Data(contentsOf: sharedOriginal)
        migratedStore.updateColor(id: sharedColor.id, color: .red)
        try PaperLibraryStore.copyLibrary(from: movedLibrary, to: sharedRoot)
        first.load()
        let retainedOriginalColor = try Data(contentsOf: sharedOriginal)
        try check(first.items.count == 2 && retainedOriginalColor == sharedOriginalData
                  && first.items.first(where: { $0.id == sharedColor.id })?.color == PaperLibraryColor(.red),
                  "Returning to an old library keeps its prior bytes alongside the active edited color")
        let staleRoot = fixture.appendingPathComponent("访达改动", isDirectory: true)
        let staleStore = PaperLibraryStore(directory: staleRoot, trashOnDelete: false)
        let stalePaper = staleStore.createColor(named: "蓝", color: .blue, parentID: nil)!
        let changedFile = staleStore.url(for: stalePaper)
        let changedData = try png(color: .green, width: 11, height: 12)
        try changedData.write(to: changedFile, options: .atomic)
        try check(staleStore.updateColorPaper(id: stalePaper.id, name: "蓝", color: .red) == nil,
                  "An edit cannot replace a newer Finder file using stale color metadata")
        staleStore.removeItem(id: stalePaper.id)
        let retainedData = try Data(contentsOf: changedFile)
        try check(retainedData == changedData, "A stale deletion request leaves newer image bytes alone")
        staleStore.load()
        let staleCrop = staleStore.items.first!
        let newerData = try png(color: .red, width: 20, height: 11)
        try newerData.write(to: changedFile, options: .atomic)
        var staleCropRejected = false
        do { _ = try await staleStore.saveCroppedImage(cgImage(from: changedData), for: staleCrop, asNew: false) }
        catch { staleCropRejected = true }
        let newerBytes = try Data(contentsOf: changedFile)
        try check(staleCropRejected && newerBytes == newerData, "Cropping cannot overwrite a later Finder replacement")
        staleStore.load()
        let staleFolder = staleStore.createFolder(named: "重定向", parentID: nil)!
        let external = fixture.appendingPathComponent("外部", isDirectory: true)
        try manager.createDirectory(at: external, withIntermediateDirectories: true)
        let redirected = staleStore.url(for: staleFolder)
        try manager.moveItem(at: redirected, to: fixture.appendingPathComponent("原目录"))
        try manager.createSymbolicLink(at: redirected, withDestinationURL: external)
        try check(staleStore.createFolder(named: "不应创建", parentID: staleFolder) == nil
                  && !manager.fileExists(atPath: external.appendingPathComponent("不应创建").path),
                  "A changed paper folder cannot redirect new files outside the library")
        try check(staleStore.createFolder(named: ".hidden", parentID: nil) == nil,
                  "A hidden folder cannot disappear immediately after creation")

        let recentRoot = fixture.appendingPathComponent("recent-a")
        let copiedRoot = fixture.appendingPathComponent("recent-b")
        for id in recentIDs { PaperRecentHistory.record(id, for: .freeCanvas, root: recentRoot, defaults: defaults) }
        try check(PaperRecentHistory.ids(for: .freeCanvas, root: recentRoot, defaults: defaults)
                  == Array(recentIDs.reversed().prefix(10))
                  && PaperRecentHistory.ids(for: .gridCollage, root: recentRoot, defaults: defaults).isEmpty,
                  "Recent papers are limited to ten and isolated by collage tool")
        PaperRecentHistory.record(recentIDs[5], for: .freeCanvas, root: recentRoot, defaults: defaults)
        PaperRecentHistory.record(recentIDs[0], for: .gridCollage, root: recentRoot, defaults: defaults)
        try check(PaperRecentHistory.ids(for: .freeCanvas, root: recentRoot, defaults: defaults).first == recentIDs[5]
                  && PaperRecentHistory.ids(for: .freeCanvas, root: recentRoot, defaults: defaults).count == 10,
                  "Using a paper again moves it to the front without duplication")
        PaperRecentHistory.copy(from: recentRoot, to: copiedRoot, defaults: defaults)
        try check(PaperRecentHistory.ids(for: .freeCanvas, root: copiedRoot, defaults: defaults)
                  == PaperRecentHistory.ids(for: .freeCanvas, root: recentRoot, defaults: defaults)
                  && PaperRecentHistory.ids(for: .gridCollage, root: copiedRoot, defaults: defaults) == [recentIDs[0]],
                  "Moving the shared library carries both independent recent lists")

        let bundled = fixture.appendingPathComponent("BundledPapers/纸纹", isDirectory: true)
        let installed = fixture.appendingPathComponent("installed", isDirectory: true)
        try manager.createDirectory(at: bundled, withIntermediateDirectories: true)
        try manager.createDirectory(at: installed, withIntermediateDirectories: true)
        let samplePaper = try png(color: .red, width: 2, height: 2)
        try samplePaper.write(to: bundled.appendingPathComponent("样本.png"))
        try PaperLibraryStore.installBundledPapers(from: bundled.deletingLastPathComponent(), into: installed)
        let installedPaper = installed.appendingPathComponent("纸纹/样本.png")
        let installedPaperBytes = try Data(contentsOf: installedPaper)
        try check(installedPaperBytes == samplePaper,
                  "Bundled papers are copied with their folder structure to the editable library")
        try manager.removeItem(at: installedPaper)
        try PaperLibraryStore.installBundledPapers(from: bundled.deletingLastPathComponent(), into: installed)
        try check(!manager.fileExists(atPath: installedPaper.path),
                  "A paper deleted after installation is not recreated on a later launch")
        try samplePaper.write(to: bundled.appendingPathComponent("新增.png"))
        try PaperLibraryStore.installBundledPapers(from: bundled.deletingLastPathComponent(), into: installed)
        try check(manager.fileExists(atPath: installed.appendingPathComponent("纸纹/新增.png").path),
                  "New papers in an app update are added without restoring deleted older papers")

        let root = fixture.appendingPathComponent("底图", isDirectory: true)
        let library = PaperLibraryStore(directory: root, trashOnDelete: false)
        let folderID = library.createFolder(named: "红色", parentID: nil)!
        let color = library.createColor(named: "苔绿", color: .green, parentID: folderID)!
        let colorURL = library.url(for: color)
        try check(manager.fileExists(atPath: root.appendingPathComponent("红色").path)
                  && manager.fileExists(atPath: colorURL.path)
                  && colorURL.pathExtension == "png",
                  "Folders and pure colors are visible as real Finder files")
        let sidecar = root.appendingPathComponent(".aoistitcher/index.json")
        try check(manager.fileExists(atPath: sidecar.path),
                  "The hidden index stores app identity without defining the visible hierarchy")

        let source = fixture.appendingPathComponent("来源", isDirectory: true)
        let nested = source.appendingPathComponent("细纹", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        let original = nested.appendingPathComponent("褶皱.png")
        let originalBytes = try png(color: .red, width: 2, height: 2)
        try originalBytes.write(to: original)
        try originalBytes.write(to: nested.appendingPathComponent(".隐藏.png"))
        try Data("ignore".utf8).write(to: nested.appendingPathComponent("说明.txt"))
        library.importURLs([source])
        try await waitForImport(in: library)
        guard let sourceFolder = library.folders.first(where: { $0.name == "来源" }),
              let nestedFolder = library.folders.first(where: { $0.name == "细纹" }),
              let imported = library.items.first(where: { $0.displayName == "褶皱" }) else {
            throw failure("The physical folder import did not appear")
        }
        let importedURL = library.url(for: imported)
        let copiedBytes = try Data(contentsOf: importedURL)
        let originalAfterImport = try Data(contentsOf: original)
        try check(imported.parentID == nestedFolder.id && nestedFolder.parentID == sourceFolder.id
                  && copiedBytes == originalBytes && originalAfterImport == originalBytes
                  && library.items.count == 2,
                  "Import copies images into matching folders, skips hidden or non-image files, and preserves originals")

        let reopened = PaperLibraryStore(directory: root, trashOnDelete: false)
        try check(reopened.items.first(where: { $0.id == imported.id }) != nil
                  && reopened.items.first(where: { $0.id == color.id })?.color == color.color,
                  "Reopening retains identity and editable pure-color metadata")

        let finderAdded = root.appendingPathComponent("访达添加.png")
        try originalBytes.write(to: finderAdded)
        library.refreshFromDisk()
        try await waitUntil { library.items.contains(where: { $0.displayName == "访达添加" }) }
        try check(library.items.contains(where: { $0.displayName == "访达添加" }),
                  "The asynchronous refresh discovers images added in Finder")
        try manager.removeItem(at: finderAdded)
        library.refreshFromDisk()
        try await waitUntil { !library.items.contains(where: { $0.displayName == "访达添加" }) }
        try check(!library.items.contains(where: { $0.displayName == "访达添加" }),
                  "The asynchronous refresh removes images deleted in Finder")

        let renamedFolder = root.appendingPathComponent("纹理", isDirectory: true)
        try manager.moveItem(at: root.appendingPathComponent("来源"), to: renamedFolder)
        library.load()
        try check(library.folders.first(where: { $0.id == sourceFolder.id })?.name == "纹理"
                  && library.items.first(where: { $0.id == imported.id })?.parentID == nestedFolder.id,
                  "A Finder folder rename preserves folder and image identities")

        let movedImage = root.appendingPathComponent("红色/褶皱.png")
        try manager.moveItem(at: renamedFolder.appendingPathComponent("细纹/褶皱.png"), to: movedImage)
        library.load()
        let moved = library.items.first(where: { $0.id == imported.id })
        try check(moved?.parentID == folderID && library.url(for: moved!).path == movedImage.path,
                  "A Finder image move updates its visible parent while retaining its identity")

        let oldRevision = moved?.contentRevision
        try png(color: .blue, width: 3, height: 2).write(to: movedImage, options: .atomic)
        try manager.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: movedImage.path)
        library.load()
        try check(library.items.first(where: { $0.id == imported.id })?.contentRevision != oldRevision
                  && library.items.contains(where: { $0.id == imported.id }),
                  "A Finder image edit invalidates its preview revision")

        try check(library.renameFolder(id: folderID, to: "背景")
                  && library.folders.first(where: { $0.id == folderID })?.name == "背景"
                  && manager.fileExists(atPath: root.appendingPathComponent("背景/褶皱.png").path),
                  "Renaming a folder in the app changes the real folder and retains its identity")
        try check(library.renameItem(id: imported.id, to: "纹理底图")
                  && library.items.first(where: { $0.id == imported.id })?.displayName == "纹理底图"
                  && manager.fileExists(atPath: root.appendingPathComponent("背景/纹理底图.png").path),
                  "Renaming an image in the app renames the Finder file")
        let extraFolder = library.createFolder(named: "备用", parentID: nil)!
        try check(library.moveItem(id: imported.id, to: extraFolder)
                  && library.items.first(where: { $0.id == imported.id })?.parentID == extraFolder
                  && manager.fileExists(atPath: root.appendingPathComponent("备用/纹理底图.png").path),
                  "Dragging an image between folders changes the real file location")
        try check(!library.moveFolder(id: extraFolder, to: extraFolder),
                  "Moving a folder into itself is rejected")

        let crop = try cgImage(from: png(color: .yellow, width: 1, height: 2))
        guard let cropSource = library.items.first(where: { $0.id == imported.id }) else {
            throw failure("The crop source disappeared")
        }
        let replaced = try await library.saveCroppedImage(crop, for: cropSource, asNew: false)
        let separate = try await library.saveCroppedImage(crop, for: replaced, asNew: true)
        try check(replaced.id == imported.id && separate.id != replaced.id
                  && library.items.contains(where: { $0.id == separate.id })
                  && manager.fileExists(atPath: library.url(for: separate).path),
                  "Crop replacement keeps identity and saving as new creates a visible PNG")
        let editedColor = library.updateColorPaper(id: color.id, name: "新绿", color: .blue)
        try check(editedColor?.id == color.id && editedColor?.color == PaperLibraryColor(.blue)
                  && manager.fileExists(atPath: root.appendingPathComponent("背景/新绿.png").path),
                  "Editing a pure color updates its visible PNG and keeps its identity")

        let colorBeforeFailure = try Data(contentsOf: library.url(for: editedColor!))
        let cropBeforeFailure = try Data(contentsOf: library.url(for: replaced))
        let indexDirectory = root.appendingPathComponent(".aoistitcher", isDirectory: true)
        let indexBackup = fixture.appendingPathComponent("索引备份", isDirectory: true)
        try manager.moveItem(at: indexDirectory, to: indexBackup)
        try Data("blocked".utf8).write(to: indexDirectory)
        let failedColorEdit = library.updateColorPaper(id: color.id, name: "新绿", color: .red)
        var failedCropEdit = false
        do { _ = try await library.saveCroppedImage(crop, for: replaced, asNew: false) }
        catch { failedCropEdit = true }
        let colorAfterFailure = try Data(contentsOf: library.url(for: editedColor!))
        let cropAfterFailure = try Data(contentsOf: library.url(for: replaced))
        try check(failedColorEdit == nil && failedCropEdit
                  && colorAfterFailure == colorBeforeFailure
                  && cropAfterFailure == cropBeforeFailure,
                  "A metadata write failure restores the original pure color and cropped image")
        try manager.removeItem(at: indexDirectory)
        try manager.moveItem(at: indexBackup, to: indexDirectory)
        library.load()

        let destination = fixture.appendingPathComponent("另一底图目录", isDirectory: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        var rejectedNestedRoot = false
        do { try PaperLibraryStore.copyLibrary(from: root, to: root.appendingPathComponent("背景")) }
        catch { rejectedNestedRoot = error.localizedDescription.contains("纸张目录重叠") }
        try check(rejectedNestedRoot, "A selected root cannot be nested inside the existing library")
        try png(color: .black, width: 1, height: 1)
            .write(to: destination.appendingPathComponent("独立.png"))
        try PaperLibraryStore.copyLibrary(from: root, to: destination)
        let copiedLibrary = PaperLibraryStore(directory: destination, trashOnDelete: false)
        try check(copiedLibrary.items.contains(where: { $0.displayName == "独立" })
                  && copiedLibrary.items.contains(where: { $0.id == color.id })
                  && copiedLibrary.folders.contains(where: { $0.id == folderID }),
                  "Switching roots merges existing files without losing current library identities")

        let editedColorURL = root.appendingPathComponent("背景/新绿.png")
        try png(color: .purple, width: 2, height: 2).write(to: editedColorURL, options: .atomic)
        try manager.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: editedColorURL.path)
        library.load()
        try check(library.items.first(where: { $0.id == color.id })?.color == nil,
                  "An externally replaced pure-color PNG becomes a regular image with the same identity")

        try manager.removeItem(at: editedColorURL)
        library.load()
        try check(!library.items.contains(where: { $0.id == color.id }),
                  "Deleting a file in Finder removes it from the app on refresh")

        let unrelatedIndexRoot = fixture.appendingPathComponent("已有资料目录", isDirectory: true)
        try manager.createDirectory(at: unrelatedIndexRoot, withIntermediateDirectories: true)
        try Data("{\"assets\":[]}".utf8).write(to: unrelatedIndexRoot.appendingPathComponent("index.json"))
        try originalBytes.write(to: unrelatedIndexRoot.appendingPathComponent("底图.png"))
        let unrelatedIndexLibrary = PaperLibraryStore(directory: unrelatedIndexRoot, trashOnDelete: false)
        try check(unrelatedIndexLibrary.items.map(\.displayName) == ["底图"]
                  && unrelatedIndexLibrary.message == nil,
                  "An unrelated index.json in a selected Finder folder is not treated as a legacy library")

        library.removeItem(id: separate.id)
        try check(!manager.fileExists(atPath: library.url(for: separate).path)
                  && !library.items.contains(where: { $0.id == separate.id }),
                  "Deleting a bottom image removes the real file and refreshes the list")
        library.removeFolder(id: extraFolder)
        try check(!manager.fileExists(atPath: root.appendingPathComponent("备用").path)
                  && !library.items.contains(where: { $0.id == imported.id }),
                  "Deleting a folder removes its real subtree")

        let legacyRoot = fixture.appendingPathComponent("旧库", isDirectory: true)
        try manager.createDirectory(at: legacyRoot, withIntermediateDirectories: true)
        let oldFolder = PaperLibraryFolder(id: UUID(), name: "旧分类")
        let oldChild = PaperLibraryFolder(id: UUID(), name: "子目录", parentID: oldFolder.id)
        let oldItem = PaperLibraryItem(id: UUID(), fileName: "old-id.png", displayName: "旧底图",
                                       parentID: oldChild.id)
        try originalBytes.write(to: legacyRoot.appendingPathComponent(oldItem.fileName))
        let oldColor = PaperLibraryItem(id: UUID(), fileName: "", displayName: "纯色",
                                        parentID: oldFolder.id, color: PaperLibraryColor(.red))
        let legacyData = try JSONEncoder().encode(LegacyIndex(version: 1, folders: [oldChild, oldFolder],
                                                               items: [oldItem, oldColor]))
        try legacyData.write(to: legacyRoot.appendingPathComponent("index.json"))
        let migrated = PaperLibraryStore(directory: legacyRoot, trashOnDelete: false)
        try check(migrated.folders.first?.id == oldFolder.id
                  && migrated.folders.first(where: { $0.id == oldChild.id })?.parentID == oldFolder.id
                  && Set(migrated.items.map(\.id)) == Set([oldItem.id, oldColor.id])
                  && manager.fileExists(atPath: legacyRoot.appendingPathComponent("旧分类/子目录/旧底图.png").path)
                  && manager.fileExists(atPath: legacyRoot.appendingPathComponent("旧分类/纯色.png").path)
                  && manager.fileExists(atPath: legacyRoot.appendingPathComponent(".aoistitcher/legacy-backup/old-id.png").path),
                  "Legacy virtual folders migrate to physical folders with IDs and originals preserved")

        let damagedRoot = fixture.appendingPathComponent("损坏", isDirectory: true)
        let damaged = PaperLibraryStore(directory: damagedRoot, trashOnDelete: false)
        let damagedIndex = damagedRoot.appendingPathComponent(".aoistitcher/index.json")
        try manager.createDirectory(at: damagedIndex.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("bad index".utf8).write(to: damagedIndex)
        damaged.load()
        let damagedStillPresent = try Data(contentsOf: damagedIndex)
        try check(damaged.createFolder(named: "不可覆盖", parentID: nil) == nil
                  && damagedStillPresent == Data("bad index".utf8),
                  "Unreadable identity metadata blocks app writes without replacing the file")

        let missingRoot = fixture.appendingPathComponent("离线目录", isDirectory: true)
        let missing = PaperLibraryStore(directory: missingRoot, trashOnDelete: false)
        try manager.removeItem(at: missingRoot)
        missing.load()
        try check(missing.createFolder(named: "不要新建", parentID: nil) == nil
                  && !manager.fileExists(atPath: missingRoot.path),
                  "An unavailable root is not silently recreated as an empty library")
        try manager.createDirectory(at: missingRoot, withIntermediateDirectories: true)
        missing.refreshFromDisk()
        try check(missing.createFolder(named: "已恢复", parentID: nil) != nil,
                  "A restored volume can be read again without restarting the app")
        return checks
    }

    private static func waitForImport(in library: PaperLibraryStore) async throws {
        let deadline = Date().addingTimeInterval(10)
        while library.isImporting && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard !library.isImporting else { throw failure("Import did not finish") }
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard condition() else { throw failure("Filesystem refresh did not finish") }
    }

    private static func png(color: NSColor, width: Int, height: Int) throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw failure("No bitmap") }
        for y in 0..<height { for x in 0..<width { bitmap.setColor(color, atX: x, y: y) } }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw failure("No PNG") }
        return data
    }

    private static func cgImage(from data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw failure("No CGImage") }
        return image
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "PaperLibraryRegressionTests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}
