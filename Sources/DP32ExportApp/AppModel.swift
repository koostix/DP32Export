import AppKit
import Foundation
import DP32Core

enum CheckState {
    case checking
    case ready(SongPlan)
    case refused(String)
}

enum ExportState {
    case idle
    case waiting
    case running(Double, String)
    case done(URL, Int)
    case failed(String)
}

enum SongFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case ready = "Ready"
    case notExported = "Not Exported"
    case refused = "Refused"
    var id: String { rawValue }
}

enum SongSort: String, CaseIterable, Identifiable {
    case nameAscending = "Name (A–Z)"
    case nameDescending = "Name (Z–A)"
    case newestFirst = "Newest First"
    case longestFirst = "Longest First"
    case mostTracks = "Most Tracks"
    var id: String { rawValue }
}

struct SongCustomization: Equatable {
    var customName: String = ""
    var excludedStemIDs: Set<Int> = []
    var trackLabels: [Int: String] = [:]
    var stereoPairs: Set<Int> = []
}

struct SongRow: Identifiable {
    let id: String
    let url: URL
    let source: String
    var check: CheckState = .checking
    var export: ExportState = .idle
    var existingExport: URL? = nil

    var name: String { url.lastPathComponent }
    var plan: SongPlan? {
        if case .ready(let plan) = check { return plan }
        return nil
    }
    var isAlreadyExported: Bool {
        if case .done = export { return true }
        return existingExport != nil
    }
    var primaryMaster: MasterFile? {
        plan?.masters.first(where: { !$0.isPrevious }) ?? plan?.masters.first
    }
}

final class CancelFlag {
    private let lock = NSLock()
    private var value = false
    func cancel() { lock.lock(); value = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// All state lives on the main thread. Reading cards and exporting happen on `work`.
final class AppModel: ObservableObject {
    @Published var rows: [SongRow] = []
    @Published var selection = Set<String>()
    @Published var cards: [URL] = []
    @Published var destination: URL
    @Published var padToSongLength: Bool {
        didSet { UserDefaults.standard.set(padToSongLength, forKey: "padToSongLength") }
    }
    @Published var includeMasters: Bool {
        didSet { UserDefaults.standard.set(includeMasters, forKey: "includeMasters") }
    }
    @Published var organizeIntoSubfolders: Bool {
        didSet { UserDefaults.standard.set(organizeIntoSubfolders, forKey: "organizeIntoSubfolders") }
    }
    @Published var generateReaperProject: Bool {
        didSet { UserDefaults.standard.set(generateReaperProject, forKey: "generateReaperProject") }
    }
    @Published var customizations: [String: SongCustomization] = [:]

    @Published var exporting = false
    @Published var exportBatchStatus = ""
    @Published var message = ""

    @Published var searchText = ""
    @Published var filter: SongFilter = .all
    @Published var sortOrder: SongSort = .nameAscending
    @Published var availableDestinationBytes: UInt64?

    let audioPreview = AudioPreview()

    private var openedFolders: [URL] = []
    private let work = DispatchQueue(label: "dp32export.work", qos: .userInitiated)
    private var cancelFlag = CancelFlag()
    private var observers: [NSObjectProtocol] = []

    init() {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: "destination") {
            destination = URL(fileURLWithPath: saved, isDirectory: true)
        } else {
            destination = Exporter.defaultDestination
        }
        padToSongLength = defaults.bool(forKey: "padToSongLength")
        includeMasters = defaults.object(forKey: "includeMasters") == nil ? true : defaults.bool(forKey: "includeMasters")
        organizeIntoSubfolders = defaults.bool(forKey: "organizeIntoSubfolders")
        generateReaperProject = defaults.bool(forKey: "generateReaperProject")

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.audioPreview.stop()
                self?.rescan()
            })
        }
        rescan()
    }

    deinit {
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    // MARK: - Per-song customization helpers

    func customization(for rowID: String) -> SongCustomization {
        customizations[rowID] ?? SongCustomization()
    }

    func setCustomName(_ name: String, for rowID: String) {
        var c = customization(for: rowID)
        c.customName = name
        customizations[rowID] = c
        if let index = rows.firstIndex(where: { $0.id == rowID }) {
            let resolved = resolvedExportName(for: rows[index])
            rows[index].existingExport = Exporter.existingExportFolder(for: resolved, in: destination)
        }
    }

    func isStemIncluded(_ stemID: Int, in rowID: String) -> Bool {
        !customization(for: rowID).excludedStemIDs.contains(stemID)
    }

    func setStemIncluded(_ included: Bool, stemID: Int, in rowID: String) {
        var c = customization(for: rowID)
        if included {
            c.excludedStemIDs.remove(stemID)
        } else {
            c.excludedStemIDs.insert(stemID)
        }
        customizations[rowID] = c
    }

    func setAllStemsIncluded(_ included: Bool, for row: SongRow) {
        guard let plan = row.plan else { return }
        var c = customization(for: row.id)
        if included {
            c.excludedStemIDs.removeAll()
        } else {
            c.excludedStemIDs = Set(plan.stems.map { $0.id })
        }
        customizations[row.id] = c
    }

    func includedStemCount(for row: SongRow) -> Int {
        guard let plan = row.plan else { return 0 }
        let excluded = customization(for: row.id).excludedStemIDs
        return plan.stems.filter { !excluded.contains($0.id) }.count
    }

    func trackLabel(for stemID: Int, in rowID: String) -> String {
        customization(for: rowID).trackLabels[stemID] ?? ""
    }

    func setTrackLabel(_ label: String, for stemID: Int, in rowID: String) {
        var c = customization(for: rowID)
        if label.isEmpty {
            c.trackLabels.removeValue(forKey: stemID)
        } else {
            c.trackLabels[stemID] = label
        }
        customizations[rowID] = c
    }

    func isStereoPairEnabled(_ oddTrack: Int, in rowID: String) -> Bool {
        customization(for: rowID).stereoPairs.contains(oddTrack)
    }

    func setStereoPair(_ enabled: Bool, oddTrack: Int, in rowID: String) {
        var c = customization(for: rowID)
        if enabled {
            c.stereoPairs.insert(oddTrack)
        } else {
            c.stereoPairs.remove(oddTrack)
        }
        customizations[rowID] = c
    }

    func toggleAllStereoPairs(for row: SongRow) {
        guard let plan = row.plan else { return }
        let pairable = Set(plan.pairableStereoTracks)
        guard !pairable.isEmpty else { return }
        var c = customization(for: row.id)
        if pairable.isSubset(of: c.stereoPairs) {
            c.stereoPairs.subtract(pairable)
        } else {
            c.stereoPairs.formUnion(pairable)
        }
        customizations[row.id] = c
    }

    func resolvedExportName(for row: SongRow) -> String {
        let custom = Exporter.sanitizeName(customization(for: row.id).customName)
        return custom.isEmpty ? row.name : custom
    }

    func exportOptions(for row: SongRow) -> ExportOptions {
        let c = customization(for: row.id)
        let includedIDs: Set<Int>?
        if let plan = row.plan, !c.excludedStemIDs.isEmpty {
            includedIDs = Set(plan.stems.map { $0.id }).subtracting(c.excludedStemIDs)
        } else {
            includedIDs = nil
        }
        return ExportOptions(
            padToSongLength: padToSongLength,
            customSongName: c.customName.isEmpty ? nil : c.customName,
            includedStemIDs: includedIDs,
            trackLabels: c.trackLabels,
            stereoPairs: c.stereoPairs,
            includeMasters: includeMasters,
            organizeIntoSubfolders: organizeIntoSubfolders,
            generateReaperProject: generateReaperProject
        )
    }

    // MARK: - Filtering, sorting, and disk space

    var filteredRows: [SongRow] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = rows.filter { row in
            switch filter {
            case .all: break
            case .ready:
                if row.plan == nil { return false }
            case .notExported:
                if row.plan == nil || row.isAlreadyExported { return false }
            case .refused:
                if case .refused = row.check { break } else { return false }
            }
            if !query.isEmpty {
                let matchesName = row.name.lowercased().contains(query)
                let matchesCustom = customization(for: row.id).customName.lowercased().contains(query)
                let matchesSource = row.source.lowercased().contains(query)
                if !matchesName && !matchesCustom && !matchesSource { return false }
            }
            return true
        }
        return filtered.sorted { a, b in
            switch sortOrder {
            case .nameAscending:
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .nameDescending:
                return a.name.localizedStandardCompare(b.name) == .orderedDescending
            case .newestFirst:
                let da = a.plan?.modifiedDate ?? .distantPast
                let db = b.plan?.modifiedDate ?? .distantPast
                if da != db { return da > db }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .longestFirst:
                let sa = a.plan?.seconds ?? -1
                let sb = b.plan?.seconds ?? -1
                if sa != sb { return sa > sb }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .mostTracks:
                let ta = a.plan?.stems.count ?? -1
                let tb = b.plan?.stems.count ?? -1
                if ta != tb { return ta > tb }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    var readyRows: [SongRow] { rows.filter { $0.plan != nil } }
    var visibleReadyRows: [SongRow] { filteredRows.filter { $0.plan != nil } }
    var selectedRows: [SongRow] { rows.filter { selection.contains($0.id) } }
    var selectedReadyRows: [SongRow] { readyRows.filter { selection.contains($0.id) } }
    var notExportedReadyRows: [SongRow] { readyRows.filter { !$0.isAlreadyExported } }

    func estimatedBytes(for chosen: [SongRow]) -> UInt64 {
        chosen.reduce(0) { total, row in
            guard let plan = row.plan else { return total }
            return total + plan.estimatedExportBytes(options: exportOptions(for: row))
        }
    }

    var activeExportTargetRows: [SongRow] {
        selectedReadyRows.isEmpty ? readyRows : selectedReadyRows
    }

    var isLowOnDiskSpace: Bool {
        guard let available = availableDestinationBytes else { return false }
        let needed = estimatedBytes(for: activeExportTargetRows)
        return needed > 0 && needed > available
    }

    func refreshDestinationStatus() {
        let dest = destination
        availableDestinationBytes = Exporter.availableDiskSpace(at: dest)
        for index in rows.indices {
            let name = resolvedExportName(for: rows[index])
            rows[index].existingExport = Exporter.existingExportFolder(for: name, in: dest)
        }
    }

    /// Finds mounted cards and rebuilds the song list, keeping what is already known.
    func rescan() {
        guard !exporting else { return }
        let found = Card.mountedCards()
        cards = found
        var fresh: [SongRow] = []
        var seen = Set<String>()
        func add(_ urls: [URL], source: String) {
            for url in urls {
                let id = url.standardizedFileURL.path
                if seen.contains(id) { continue }
                seen.insert(id)
                if let old = rows.first(where: { $0.id == id }) {
                    var kept = old
                    if case .refused = kept.check { kept.check = .checking }
                    kept.existingExport = Exporter.existingExportFolder(for: resolvedExportName(for: kept), in: destination)
                    fresh.append(kept)
                } else {
                    var row = SongRow(id: id, url: url, source: source)
                    row.existingExport = Exporter.existingExportFolder(for: resolvedExportName(for: row), in: destination)
                    fresh.append(row)
                }
            }
        }
        for card in found { add(Card.songFolders(in: card), source: card.lastPathComponent) }
        for folder in openedFolders { add(Card.songFolders(in: folder), source: folder.lastPathComponent) }
        rows = fresh
        selection = selection.intersection(seen)
        availableDestinationBytes = Exporter.availableDiskSpace(at: destination)
        checkPending()
    }

    private func checkPending() {
        for row in rows {
            guard case .checking = row.check else { continue }
            let id = row.id
            let url = row.url
            work.async { [weak self] in
                let status = Song.inspect(url)
                DispatchQueue.main.async {
                    guard let self = self, let index = self.rows.firstIndex(where: { $0.id == id }) else { return }
                    switch status {
                    case .ready(let plan): self.rows[index].check = .ready(plan)
                    case .refused(let reason): self.rows[index].check = .refused(reason)
                    }
                }
            }
        }
    }

    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a song folder, a folder of song folders, or a DP-32SD card"
        panel.prompt = "Open"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addFolders([url])
    }

    func handleDroppedURLs(_ urls: [URL]) {
        guard !exporting else { return }
        addFolders(urls)
    }

    private func addFolders(_ urls: [URL]) {
        var addedAny = false
        for url in urls {
            let songs = Card.songFolders(in: url)
            if !songs.isEmpty {
                addedAny = true
                if !openedFolders.contains(url) { openedFolders.append(url) }
            }
        }
        if !addedAny {
            let label = urls.count == 1 ? urls[0].lastPathComponent : "the dropped items"
            message = "No DP-32SD songs were found in \(label). A song folder holds an edltable.sys file."
            return
        }
        message = ""
        rescan()
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Each song is exported into its own new folder inside the folder you choose"
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let card = Card.cardRoot(containing: url) {
            message = "That folder is on the card (\(card.lastPathComponent)). The card is only ever read; choose a folder on the Mac."
            return
        }
        message = ""
        destination = url
        UserDefaults.standard.set(url.path, forKey: "destination")
        refreshDestinationStatus()
    }

    func selectAllVisible() {
        selection = Set(filteredRows.map { $0.id })
    }

    func selectNotExported() {
        selection = Set(filteredRows.filter { $0.plan != nil && !$0.isAlreadyExported }.map { $0.id })
    }

    func togglePreviewForSelection() {
        guard selectedRows.count == 1, let row = selectedRows.first, let master = row.primaryMaster else { return }
        audioPreview.toggle(path: master.path, title: master.sourceName)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func cancel() {
        cancelFlag.cancel()
    }

    func export(_ chosen: [SongRow]) {
        guard !exporting, !chosen.isEmpty else { return }
        audioPreview.stop()
        exporting = true
        message = ""
        let flag = CancelFlag()
        cancelFlag = flag
        let target = destination
        var jobs: [(String, SongPlan, ExportOptions)] = []
        for row in chosen {
            guard let plan = row.plan, let index = rows.firstIndex(where: { $0.id == row.id }) else { continue }
            rows[index].export = .waiting
            jobs.append((row.id, plan, exportOptions(for: row)))
        }
        let totalJobs = jobs.count
        work.async { [weak self] in
            for (jobIndex, (id, plan, options)) in jobs.enumerated() {
                func set(_ state: ExportState) {
                    DispatchQueue.main.async {
                        guard let self = self, let index = self.rows.firstIndex(where: { $0.id == id }) else { return }
                        self.rows[index].export = state
                    }
                }
                if flag.isCancelled { set(.idle); continue }
                let displayName = Exporter.resolvedSongName(for: plan, options: options)
                DispatchQueue.main.async {
                    self?.exportBatchStatus = totalJobs > 1
                        ? "Exporting \(jobIndex + 1) of \(totalJobs): \(displayName)"
                        : "Exporting \(displayName)…"
                }
                set(.running(0, "Starting…"))
                do {
                    var shown = 0
                    var currentLabel = ""
                    let result = try Exporter.export(plan, to: target, options: options, progress: { fraction in
                        let percent = Int(fraction * 100)
                        if percent != shown {
                            shown = percent
                            set(.running(fraction, currentLabel))
                        }
                    }, onStep: { label, step, total in
                        currentLabel = "\(label) (\(step)/\(total))"
                        set(.running(Double(shown) / 100.0, currentLabel))
                    }, isCancelled: { flag.isCancelled })
                    DispatchQueue.main.async {
                        guard let self = self, let index = self.rows.firstIndex(where: { $0.id == id }) else { return }
                        self.rows[index].export = .done(result.folder, result.notes.count)
                        self.rows[index].existingExport = result.folder
                    }
                } catch is Cancelled {
                    set(.idle)
                } catch {
                    set(.failed(error.localizedDescription))
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.exporting = false
                self.exportBatchStatus = ""
                self.availableDestinationBytes = Exporter.availableDiskSpace(at: self.destination)
                if flag.isCancelled { self.message = "Export cancelled. Songs that had not finished were removed again." }
            }
        }
    }
}
