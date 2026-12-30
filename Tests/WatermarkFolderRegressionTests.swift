import AppKit
import SwiftUI

@main struct WatermarkFolderRegressionTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let domain = "AoiStitcher.watermark-tests." + UUID().uuidString
        let base = fm.temporaryDirectory.appendingPathComponent(domain, isDirectory: true)
        let defaults = UserDefaults(suiteName: domain)!
        defaults.set(true, forKey: LongStitchPreferences.migrationKey)
        defer { try? fm.removeItem(at: base); defaults.removePersistentDomain(forName: domain) }
        var checks = 0
        func check(_ condition: Bool, _ message: String) throws {
            if !condition { throw NSError(domain: "WatermarkTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
            checks += 1
        }
        func folder(_ name: String) throws -> URL {
            let url = base.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func png(_ n: Int) -> Data {
            let ctx = CGContext(data: nil, width: n, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(gray: 0,alpha: 0.6))
            ctx.fill(CGRect(x:0,y:0,width:n,height:10))
            return NSBitmapImageRep(cgImage:ctx.makeImage()!).representation(using:.png,properties:[:])!
        }
        let panel = AssetManagement.destinationPanel()
        try check(panel.directoryURL?.path == fm.urls(for: .picturesDirectory, in: .userDomainMask).first?.path &&
                  panel.canChooseDirectories && !panel.canChooseFiles && !panel.allowsMultipleSelection, "Start in Pictures")
        let root = try folder("素材")
        let paper = try folder("素材/aoi纸张素材")
        let project = try folder("项目")
        defaults.set(paper.path, forKey: PaperLibraryLocation.preferenceKey)
        defaults.set(project.path, forKey: AppPreferences.projectRootKey)
        let legacy = try folder("旧水印库")
        let id = UUID()
        let source = legacy.appendingPathComponent(id.uuidString + ".png")
        let payload = png(16)
        try payload.write(to: source)
        let old = ["version":1, "items":[["fileName":source.lastPathComponent, "id":id.uuidString,
                                           "name":"婚礼签名", "note":"白色"]]] as [String:Any]
        try JSONSerialization.data(withJSONObject: old).write(to:legacy.appendingPathComponent("index.json"))
        let marks = root.appendingPathComponent("aoi水印素材", isDirectory:true)
        let store = WatermarkLibraryStore(directoryURL: marks, defaults: defaults, legacyDirectory: legacy)
        try check(store.directory.path == marks.path && store.loadError == nil, "Watermarks beside papers: \(store.loadError ?? "-")")
        let migrated = marks.appendingPathComponent("婚礼签名.png")
        try check(store.items.count == 1 && store.items[0].id == id && store.items[0].note == "白色", "Preserve identity and notes")
        try check(fm.contentsEqual(atPath:source.path,andPath:migrated.path), "Copy, never move, legacy files")
        let session = LongStitchPreferences(defaults:defaults, library:store)
        session.selectWatermark(id, for:.bottom)
        try check(store.image(for:id)?.size.width == 16 && store.thumbnail(for:id) != nil, "Initial decode")
        try png(37).write(to:migrated,options:.atomic)
        store.refreshFromDisk()
        for _ in 0..<80 where store.image(for:id)?.size.width != 37 { try await Task.sleep(for:.milliseconds(30)) }
        try check(store.image(for:id)?.size.width == 37 && store.thumbnail(for:id)?.size.width == 37, "Replacement invalidates caches")
        let group = try folder("素材/aoi水印素材/婚礼/白色")
        let moved = group.appendingPathComponent("新版签名.png")
        try fm.moveItem(at:migrated,to:moved)
        store.reload()
        try check(store.item(id:id)?.name == "新版签名" && store.item(id:id)?.folder == "婚礼/白色" &&
                  session.settings.bottom.watermarkID == id, "Rename and move preserve selection")
        try store.update(id:id,name:"签名 2026",note:"测试")
        let renamed = group.appendingPathComponent("签名 2026.png")
        try check(fm.fileExists(atPath:renamed.path) && store.item(id:id)?.note == "测试", "App rename writes to disk")
        let direct = marks.appendingPathComponent("新增.png")
        try png(15).write(to:direct)
        try Data("fake".utf8).write(to:marks.appendingPathComponent("损坏.png"))
        try fm.createSymbolicLink(at:marks.appendingPathComponent("alias"),withDestinationURL:legacy)
        try fm.createSymbolicLink(at:marks.appendingPathComponent("link.png"),withDestinationURL:source)
        let extra = try folder("素材/aoi水印素材/品牌")
        let external = try folder("外部").appendingPathComponent("新增.png")
        try png(20).write(to:external)
        for _ in 0..<100 where !store.items.contains(where: { $0.name == "新增" }) { try await Task.sleep(for:.milliseconds(55)) }
        try check(store.items.count == 2 && store.folders.contains("品牌"), "Timer detects Finder additions, skips links and damaged files")
        let imported = try store.importImage(from:external,name:"",note:"")
        try check(imported.fileName == "新增 2.png" && fm.contentsEqual(atPath: external.path, andPath: store.imageURL(for:imported).path), "No overwrite or re-encoding")
        let again = try store.importImage(from:external,name:"",note:"")
        try check(again.id == imported.id && store.items.count == 3,"Re-import is idempotent")
        let grouped = try store.importImage(from:external,name:"",note:"",into:"品牌")
        try check(store.imageURL(for:grouped).path == extra.appendingPathComponent("新增.png").path,"Import to chosen subfolder")
        do { _ = try store.importImage(from:external,name:"",note:"",into:"../")
             try check(false,"Escaped root") } catch WatermarkLibraryError.invalidIndex { checks += 1 }
        do { _ = try store.importImage(from:external,name:"",note:"",into:"alias")
             try check(false,"Followed symlink") } catch WatermarkLibraryError.fileOperation { checks += 1 }
        let paused = root.appendingPathComponent("offline")
        try fm.moveItem(at:marks,to:paused)
        store.reload()
        try check(store.loadError != nil && session.settings.bottom.watermarkID == id, "Offline disk does not discard assignments")
        try fm.moveItem(at:paused,to:marks)
        store.reload()
        try check(session.libraryError == nil && session.watermark(for:.bottom) != nil, "Reconnect")
        let papers = PaperLibraryStore(directory:paper,trashOnDelete:false)
        if let folder = ProcessInfo.processInfo.environment["AOI_PREVIEW"] {
            let preview = AppSettingsView(activeProjectRoot:project,defaults:defaults,preferences:session,
                                           papers:papers,initialPage:.storage)
                .buttonStyle(.appSecondary).textFieldStyle(.appRoundedBorder).tint(AppPalette.accent).defaultAppStorage(defaults)
            let host = NSHostingView(rootView:preview)
            let w = NSWindow(contentRect:CGRect(origin:.zero,size:host.fittingSize),styleMask:[.borderless],backing:.buffered,defer:false)
            w.setFrameOrigin(NSPoint(x:-6000,y:-6000)); w.contentView = host; w.orderBack(nil)
            try await Task.sleep(for:.milliseconds(400))
            host.layoutSubtreeIfNeeded()
            let image = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:image)
            try image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:folder).appendingPathComponent("settings.png"))
            w.orderOut(nil)
        }
        let target = try folder("目标")
        defaults.set(marks.path, forKey: WatermarkLocation.key)
        let sheet = papers.createColor(named: "蓝纸", color: .blue, parentID: nil)!
        PaperRecentHistory.record(sheet.id, for: .freeCanvas, root: paper, defaults: defaults)
        let migration = ManagedLibraryMigration(root: target, previousParent: root, legacyProjects: nil,
                                               defaults: defaults, previousDefaults: defaults)
        let newMarks = target.appendingPathComponent("Assets/Watermarks")
        let newPaper = target.appendingPathComponent("Assets/Papers")
        let oldProject = UUID()
        let oldFolder = try folder("项目/" + oldProject.uuidString)
        let copies = try folder("项目/" + oldProject.uuidString + "/Originals")
        try payload.write(to: copies.appendingPathComponent("copy.png"))
        try payload.write(to: copies.appendingPathComponent("unused.png"))
        let legacyAsset = ProjectAsset(id: UUID(), fileName: "copy.png", name: "copy", position: .zero)
        let ref = ProjectAsset(id: UUID(), fileName: "ref.png", name: "reference", sourcePath: external.path,
                               position: .zero, isReference: true)
        let doc = ProjectDocument(id: oldProject, name: "Mixed", createdAt: Date(), modifiedAt: Date(),
                                  assets: [legacyAsset, ref], exports: [], thumbnailSize: 128)
        let metadata = try JSONEncoder().encode(doc)
        try metadata.write(to: oldFolder.appendingPathComponent("project.json"))
        try payload.write(to: oldFolder.appendingPathComponent(".thumbnails"))
        try fm.moveItem(at: marks, to: paused)
        let pending = try migration.prepare()
        try check(pending.count == 1 && !fm.fileExists(atPath: newMarks.appendingPathComponent(".managed-v1").path),
                  "An offline custom library remains pending")
        let migratedProject = target.appendingPathComponent("Projects/" + oldProject.uuidString)
        let savedMetadata = try Data(contentsOf: migratedProject.appendingPathComponent("project.json"))
        try check(savedMetadata == metadata && fm.fileExists(atPath: external.path) &&
                  fm.fileExists(atPath: oldFolder.appendingPathComponent("project.json").path), "Photo references stay intact")
        let copiedFiles = try fm.contentsOfDirectory(atPath: migratedProject.appendingPathComponent("Originals").path)
        try check(copiedFiles == ["copy.png"] && !fm.fileExists(atPath: migratedProject.appendingPathComponent(".thumbnails").path),
                  "Only referenced legacy managed copies are imported, no old cache")
        try fm.moveItem(at: paused, to: marks)
        let remaining = try migration.prepare()
        try check(remaining.isEmpty, "Retry imports the reconnected library")
        let second = WatermarkLibraryStore(directoryURL: newMarks, defaults: defaults)
        try check(second.items.count == 4 && second.item(id:id)?.note == "测试" && second.item(id:id)?.folder == "婚礼/白色",
                  "Nested marks, IDs and notes survive one-time import")
        let newStore = PaperLibraryStore(directory: newPaper, trashOnDelete: false)
        try check(newStore.items.first?.id == sheet.id && PaperRecentHistory.ids(for: .freeCanvas, root: newPaper,
                  defaults: defaults).first == sheet.id && fm.fileExists(atPath: papers.url(for: sheet).path),
                  "Paper identity, history and source preserved")
        let start = AssetLocation.stored(in: defaults)!
        let projectsRoot = target.appendingPathComponent("Projects")
        let previews = base.appendingPathComponent("Previews")
        let remote = try folder("其他磁盘").appendingPathComponent("AoiStitcher Assets", isDirectory: true)
        try check(start.online && start.url.path == newPaper.deletingLastPathComponent().path,
                  "Managed roots share the Assets parent")
        func move(_ from: AssetLocation, _ to: URL) throws -> AssetTransfer.Receipt {
            try AssetTransfer.migrate(from, to: to, standard: start.url, projects: projectsRoot, cache: previews,
                                      defaults: defaults) { _ in }
        }
        for bad in [newPaper.appendingPathComponent("Nested"), projectsRoot.appendingPathComponent("Nested"),
                    try folder("同名目录")] {
            do { _ = try move(start, bad); try check(false, "Accepted a conflicting destination") }
            catch is LibraryLocation.LocationError { checks += 1 }
            catch is AssetTransfer.Problem { checks += 1 }
        }
        let cancellation = Task.detached {
            try AssetTransfer.migrate(start, to: remote, standard: start.url, projects: projectsRoot,
                                      cache: previews, defaults: defaults) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await cancellation.value; try check(false, "Cancelled transfer succeeded") }
        catch is CancellationError { checks += 1 }
        let debris = try fm.contentsOfDirectory(atPath: remote.deletingLastPathComponent().path)
        try check(debris.isEmpty && AssetLocation.stored(in: defaults) == start, "Cancellation cleans its own staging only")
        let receipt = try move(start, remote)
        try check(receipt.new.online && start.online && AssetLocation.stored(in: defaults) == receipt.new,
                  "Two libraries switch together, old folder retained")
        let otherPapers = remote.appendingPathComponent("Papers")
        let paperCopy = PaperLibraryStore(directory: otherPapers, trashOnDelete: false)
        let marksCopy = WatermarkLibraryStore(directoryURL: remote.appendingPathComponent("Watermarks"), defaults: defaults)
        try check(paperCopy.items.first?.id == sheet.id && paperCopy.items.first?.color == sheet.color &&
                  PaperRecentHistory.ids(for: .freeCanvas, root: otherPapers, defaults: defaults).first == sheet.id,
                  "Pure colors, IDs and recents survive reindex")
        try check(marksCopy.item(id:id)?.note == "测试" && marksCopy.item(id:id)?.folder == "婚礼/白色" &&
                  fm.contentsEqual(atPath: marksCopy.imageURL(for: marksCopy.item(id:id)!).path, andPath: renamed.path),
                  "Mark IDs, subfolders, notes and bytes preserved")
        try AssetTransfer.checkCleanup(receipt, defaults: defaults)
        checks += 1
        let activeMetadata = migratedProject.appendingPathComponent("project.json")
        var referenced = doc
        referenced.assets[1].sourcePath = newStore.url(for: sheet).path
        try JSONEncoder().encode(referenced).write(to: activeMetadata)
        do { try AssetTransfer.checkCleanup(receipt, defaults: defaults); try check(false, "A project still references an original") }
        catch is AssetTransfer.Problem { checks += 1 }
        try metadata.write(to: activeMetadata)
        let disconnected = base.appendingPathComponent("disconnected")
        try fm.moveItem(at: remote, to: disconnected)
        _ = try migration.prepare()
        try check(!receipt.new.online && !fm.fileExists(atPath: remote.path) &&
                  AssetLocation.stored(in: defaults) == receipt.new, "Offline startup never recreates a disconnected root")
        try fm.createDirectory(at: remote, withIntermediateDirectories: false)
        for name in ["Papers", "Watermarks"] {
            try fm.createDirectory(at: remote.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        try check(!receipt.new.online, "A different volume with matching directory names cannot pass the identity check")
        try fm.removeItem(at: remote)
        try fm.moveItem(at: disconnected, to: remote)
        try check(receipt.new.online, "Remount restores the original identity")
        let addition = newPaper.appendingPathComponent("keep.txt")
        try payload.write(to: addition)
        do { try AssetTransfer.trashOld(receipt, defaults: defaults); try check(false, "Cleanup ignored a source change") }
        catch is AssetTransfer.Problem { checks += 1 }
        try check(fm.fileExists(atPath: addition.path), "Changing a source prevents cleanup")
        let back = try move(receipt.new, start.url)
        try check(back.new.online && receipt.new.online && back.backup.map { fm.fileExists(atPath: $0.appendingPathComponent("Papers/keep.txt").path) } == true,
                  "Restore archives the old default without overwriting its contents")
        second.activate(start.url)
        try fm.removeItem(at: second.imageURL(for: second.item(id:id)!))
        second.reload()
        defaults.set(paused.path, forKey: WatermarkLocation.key)
        let nextLaunch = try migration.prepare()
        second.reload()
        try check(nextLaunch.isEmpty && second.items.count == 3 && second.item(id:id) == nil &&
                  fm.fileExists(atPath: renamed.path), "Never re-import removed items or follow stale preferences")
        try fm.removeItem(at:store.imageURL(for:store.item(id:id)!))
        store.reload()
        try check(store.item(id:id) == nil && !session.settings.bottom.usesWatermark, "Remove in Finder clears reference")
        try check(!WatermarkFolder.safePath("../x") && !WatermarkFolder.safePath("/etc/name"), "Reject unsafe paths")
        let upgrade = try folder("Build15")
        let domain15 = domain + "-upgrade"
        let prior = UserDefaults(suiteName: domain15)!
        defer { prior.removePersistentDomain(forName: domain15) }
        let oldSheets = try folder("Build15/Papers")
        let oldLogos = try folder("Build15/Watermarks")
        _ = try folder("Build15/Watermarks/空分类")
        let legacyPaperStore = PaperLibraryStore(directory: oldSheets, trashOnDelete: false)
        let legacySheet = legacyPaperStore.createColor(named: "green", color: .green, parentID: nil)!
        let legacyMarkStore = WatermarkLibraryStore(directoryURL: oldLogos, defaults: prior)
        let logo = try legacyMarkStore.importImage(from: external, name: "logo", note: "keep")
        for url in [oldSheets, oldLogos] { try Data().write(to: url.appendingPathComponent(".managed-v1")) }
        PaperRecentHistory.record(legacySheet.id, for: .gridCollage, root: oldSheets, defaults: prior)
        prior.set(256, forKey: PreviewCache.limitKey)
        let updater = ManagedLibraryMigration(root: upgrade, previousParent: base, legacyProjects: nil,
                                              defaults: prior, previousDefaults: prior)
        let firstRun = try updater.prepare()
        let relaunch = try updater.prepare()
        let currentRoot = AssetLocation.stored(in: prior)!.url
        let upgradedPaper = PaperLibraryStore(directory: currentRoot.appendingPathComponent("Papers"), trashOnDelete: false)
        let upgradedMarks = WatermarkLibraryStore(directoryURL: currentRoot.appendingPathComponent("Watermarks"), defaults: prior)
        try check(firstRun.isEmpty && relaunch.isEmpty && upgradedPaper.items.count == 1 &&
                  upgradedPaper.items.first?.color == legacySheet.color && upgradedPaper.items.first?.id == legacySheet.id &&
                  PaperRecentHistory.ids(for: .gridCollage, root: upgradedPaper.directory, defaults: prior) == [legacySheet.id],
                  "Build 15 paper identity and recents survive upgrades exactly once")
        try check(upgradedMarks.items.count == 1 && upgradedMarks.item(id: logo.id)?.note == "keep" &&
                  upgradedMarks.folders.contains("空分类") && prior.integer(forKey: PreviewCache.limitKey) == 256,
                  "Build 15 marks, empty folders and cache budget retained")
        try check(fm.fileExists(atPath: legacyPaperStore.url(for: legacySheet).path) &&
                  fm.fileExists(atPath: legacyMarkStore.imageURL(for: logo).path), "Build 15 source unchanged")
        print("Managed migration and watermark folder: \(checks) checks passed")
    }
}
