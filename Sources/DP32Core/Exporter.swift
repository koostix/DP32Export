import Foundation

public struct ExportOptions: Equatable {
    /// Make every stem as long as the longest one.
    public var padToSongLength: Bool
    /// Optional custom name for the exported folder and file prefixes. Nil or blank uses `song.name`.
    public var customSongName: String?
    /// Stem IDs to include. Nil means include all stems.
    public var includedStemIDs: Set<Int>?
    /// Optional custom track labels keyed by `stem.id` (e.g. "Kick", "Overheads").
    public var trackLabels: [Int: String]
    /// Odd track numbers in 9...31 to interleave with `track + 1` as stereo WAVs when both are included.
    public var stereoPairs: Set<Int>
    /// Whether to copy stereo master WAVs (`{song}.WAV`, `{song}_z.WAV`).
    public var includeMasters: Bool
    /// Whether to place stems in `Stems/` and masters in `Masters/`.
    public var organizeIntoSubfolders: Bool
    /// Whether to generate a REAPER project (`.rpp`) referencing the exported stems.
    public var generateReaperProject: Bool

    public init(padToSongLength: Bool = false,
                customSongName: String? = nil,
                includedStemIDs: Set<Int>? = nil,
                trackLabels: [Int: String] = [:],
                stereoPairs: Set<Int> = [],
                includeMasters: Bool = true,
                organizeIntoSubfolders: Bool = false,
                generateReaperProject: Bool = false) {
        self.padToSongLength = padToSongLength
        self.customSongName = customSongName
        self.includedStemIDs = includedStemIDs
        self.trackLabels = trackLabels
        self.stereoPairs = stereoPairs
        self.includeMasters = includeMasters
        self.organizeIntoSubfolders = organizeIntoSubfolders
        self.generateReaperProject = generateReaperProject
    }
}

public struct PlannedOutputStem: Equatable {
    public let left: StemPlan
    public let right: StemPlan?
    public let suffix: String
    public let label: String?
    public let frames: UInt64
    public var channels: Int { right == nil ? 1 : 2 }
    public var clipCount: Int { left.clipCount + (right?.clipCount ?? 0) }
}

public struct ExportedStem: Equatable {
    public let fileName: String
    public let relativePath: String
    public let trackDescription: String
    public let displayName: String
    public let channels: Int
    public let frames: UInt64
    public let clipCount: Int
}

public struct ExportResult {
    public let folder: URL
    public let stemFiles: [String]
    public let masterFiles: [String]
    public let reaperProjectFile: String?
    public let notes: [String]
}

public enum Exporter {
    public static let reportName = "Export Report.txt"

    public static var defaultDestination: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
            .appendingPathComponent("DP32 Exports", isDirectory: true)
    }

    /// Sanitizes a user-supplied song or track name so it is safe as a single path component.
    public static func sanitizeName(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\0").union(.controlCharacters)
        let scalars = raw.unicodeScalars.map { forbidden.contains($0) ? Character(" ") : Character($0) }
        var cleaned = String(scalars)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if cleaned == "." || cleaned == ".." { cleaned = "" }
        return cleaned
    }

    /// Resolves the effective export folder / prefix name for a song.
    public static func resolvedSongName(for song: SongPlan, options: ExportOptions) -> String {
        if let custom = options.customSongName {
            let cleaned = sanitizeName(custom)
            if !cleaned.isEmpty { return cleaned }
        }
        return song.name
    }

    /// Resolves the ordered list of mono and paired stereo outputs for `song` under `options`.
    public static func plannedStems(for song: SongPlan, options: ExportOptions) -> [PlannedOutputStem] {
        let included = song.stems.filter { stem in
            guard let allow = options.includedStemIDs else { return true }
            return allow.contains(stem.id)
        }
        var consumed = Set<Int>()
        var result = [PlannedOutputStem]()
        for stem in included {
            if consumed.contains(stem.id) { continue }
            // Check if this is the odd (left) track of a requested stereo pair in 9...31.
            if stem.track >= 9, stem.track % 2 == 1, options.stereoPairs.contains(stem.track),
               let partner = included.first(where: { $0.track == stem.track + 1 && $0.virtual == stem.virtual && !consumed.contains($0.id) }) {
                consumed.insert(stem.id)
                consumed.insert(partner.id)
                var suffix = String(format: "_TRK%02d-%02d", stem.track, partner.track)
                if stem.suffix.contains("_V") || partner.suffix.contains("_V") {
                    suffix += "_V\(stem.virtual + 1)"
                }
                let rawLabel = options.trackLabels[stem.id] ?? options.trackLabels[partner.id] ?? ""
                let cleanLabel = sanitizeName(rawLabel)
                result.append(PlannedOutputStem(
                    left: stem,
                    right: partner,
                    suffix: suffix,
                    label: cleanLabel.isEmpty ? nil : cleanLabel,
                    frames: max(stem.frames, partner.frames)))
            } else {
                consumed.insert(stem.id)
                let rawLabel = options.trackLabels[stem.id] ?? ""
                let cleanLabel = sanitizeName(rawLabel)
                result.append(PlannedOutputStem(
                    left: stem,
                    right: nil,
                    suffix: stem.suffix,
                    label: cleanLabel.isEmpty ? nil : cleanLabel,
                    frames: stem.frames))
            }
        }
        return result
    }

    /// Returns the existing exported folder for `songName` inside `destination`, if one already exists.
    /// Checks `<songName>` first, and requires `Export Report.txt` so unrelated folders aren't flagged.
    public static func existingExportFolder(for songName: String, in destination: URL) -> URL? {
        let candidate = destination.appendingPathComponent(songName, isDirectory: true)
        guard entryKind(candidate.path) == .directory else { return nil }
        let reportPath = candidate.appendingPathComponent(reportName).path
        return entryKind(reportPath) == .file ? candidate : nil
    }

    /// Available disk space in bytes for the volume containing `destination` (or its nearest existing ancestor).
    public static func availableDiskSpace(at destination: URL) -> UInt64? {
        var current = destination.standardizedFileURL
        while true {
            if entryKind(current.path) == .directory {
                if let values = try? current.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
                    if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                        return UInt64(important)
                    }
                    if let standard = values.volumeAvailableCapacity, standard >= 0 {
                        return UInt64(standard)
                    }
                }
                return nil
            }
            if current.pathComponents.count <= 1 { return nil }
            current = current.deletingLastPathComponent().standardizedFileURL
        }
    }

    /// The real path of `url`: symlinks resolved for the part that exists, the rest appended.
    static func canonical(_ url: URL) -> URL {
        var current = url.standardizedFileURL
        var missing = [String]()
        while true {
            if let real = realpath(current.path, nil) {
                var resolved = URL(fileURLWithPath: String(cString: real), isDirectory: true)
                free(real)
                for name in missing.reversed() { resolved.appendPathComponent(name) }
                return resolved
            }
            if current.pathComponents.count <= 1 { return url.standardizedFileURL }
            missing.append(current.lastPathComponent)
            current = current.deletingLastPathComponent().standardizedFileURL
        }
    }

    private static func components(_ url: URL) -> [String] {
        canonical(url).pathComponents
    }

    private static func isSameOrInside(_ inner: [String], _ outer: [String]) -> Bool {
        inner.count >= outer.count && Array(inner[0..<outer.count]) == outer
    }

    /// Throws when exports must not be written under `destination`.
    public static func checkDestination(_ destination: URL, song: URL) throws {
        if let card = Card.cardRoot(containing: canonical(destination)) ?? Card.cardRoot(containing: destination) {
            throw Refusal("the export folder is on the card (\(card.path)). The card is only ever read; choose a folder on the Mac")
        }
        let d = components(destination)
        let s = components(song)
        if isSameOrInside(d, s) { throw Refusal("the export folder is inside the song folder. Choose a folder somewhere else") }
        if isSameOrInside(s, d) { throw Refusal("the export folder contains the song folder. Choose a folder somewhere else") }
    }

    /// Makes "<name>", or "<name> 2", "<name> 3" … Never returns a folder that already existed.
    static func makeNewFolder(named name: String, in parent: URL) throws -> URL {
        do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
        catch { throw Refusal("the export folder \(parent.path) could not be created") }
        for attempt in 1...9999 {
            let candidate = parent.appendingPathComponent(attempt == 1 ? name : "\(name) \(attempt)", isDirectory: true)
            if mkdir(candidate.path, 0o755) == 0 { return candidate }
            if errno != EEXIST { break }
        }
        throw Refusal("a new folder for \(name) could not be created in \(parent.path)")
    }

    private static func copy(from source: String, to target: String, isCancelled: () -> Bool) throws {
        let input = try ReadOnlyFile(path: source)
        let output = try NewFile(path: target)
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var offset: UInt64 = 0
        while offset < input.size {
            if isCancelled() { throw Cancelled() }
            let count = Int(min(UInt64(buffer.count), input.size - offset))
            try buffer.withUnsafeMutableBytes { bytes in
                let slice = UnsafeMutableRawBufferPointer(rebasing: bytes[0..<count])
                try input.read(at: offset, into: slice)
                try output.append(UnsafeRawBufferPointer(slice))
            }
            offset += UInt64(count)
        }
        try output.finish()
    }

    /// Exports one song into a new folder under `destination`. `progress` gets 0...1.
    /// `onStep` reports the current item label and 1-based step index out of total output stems.
    /// On failure or cancellation the new folder is removed again.
    public static func export(_ song: SongPlan, to destination: URL, options: ExportOptions = ExportOptions(),
                              progress: (Double) -> Void = { _ in },
                              onStep: (String, Int, Int) -> Void = { _, _, _ in },
                              isCancelled: () -> Bool = { false }) throws -> ExportResult {
        try checkDestination(destination, song: song.folder)
        let exportName = resolvedSongName(for: song, options: options)
        let planned = plannedStems(for: song, options: options)
        guard !planned.isEmpty else {
            throw Refusal("no tracks are selected to export")
        }
        let songFrames = song.frames
        let lengths = planned.map { options.padToSongLength ? songFrames : $0.frames }
        let totalFrames = max(lengths.reduce(0, +), 1)
        let stemCount = planned.count

        let folder = try makeNewFolder(named: exportName, in: destination)
        do {
            let stemsDir: URL
            let mastersDir: URL
            if options.organizeIntoSubfolders {
                stemsDir = folder.appendingPathComponent("Stems", isDirectory: true)
                guard mkdir(stemsDir.path, 0o755) == 0 else {
                    throw Refusal("could not create Stems subfolder")
                }
                if options.includeMasters && !song.masters.isEmpty {
                    mastersDir = folder.appendingPathComponent("Masters", isDirectory: true)
                    guard mkdir(mastersDir.path, 0o755) == 0 else {
                        throw Refusal("could not create Masters subfolder")
                    }
                } else {
                    mastersDir = folder
                }
            } else {
                stemsDir = folder
                mastersDir = folder
            }

            var done: UInt64 = 0
            var stemFiles = [String]()
            var exportedStems = [ExportedStem]()
            for (index, (item, length)) in zip(planned, lengths).enumerated() {
                let labelSuffix = item.label.map { "_" + $0 } ?? ""
                let fileName = exportName + item.suffix + labelSuffix + ".WAV"
                let relativePath = options.organizeIntoSubfolders ? "Stems/" + fileName : fileName
                let stepLabel = item.suffix.hasPrefix("_") ? String(item.suffix.dropFirst()) : item.suffix
                onStep(stepLabel, index + 1, stemCount)

                let outPath = stemsDir.appendingPathComponent(fileName).path
                if let right = item.right {
                    try Renderer.renderStereo(left: item.left, right: right, song: song, to: outPath,
                                              totalFrames: length,
                                              progress: { frames in
                                                  done += frames
                                                  progress(Double(done) / Double(totalFrames))
                                              },
                                              isCancelled: isCancelled)
                } else {
                    try Renderer.render(stem: item.left, song: song, to: outPath,
                                        totalFrames: length,
                                        progress: { frames in
                                            done += frames
                                            progress(Double(done) / Double(totalFrames))
                                        },
                                        isCancelled: isCancelled)
                }
                stemFiles.append(fileName)

                let trackDesc: String
                if let right = item.right {
                    let virt = item.suffix.contains("_V") ? ", virtual track \(item.left.virtual + 1)" : ""
                    trackDesc = "tracks \(item.left.track)-\(right.track) (stereo)\(virt)"
                } else {
                    let virt = item.suffix.contains("_V") ? ", virtual track \(item.left.virtual + 1)" : ""
                    trackDesc = "track \(item.left.track)\(virt)"
                }
                let displayName = item.label.map { "\(stepLabel) - \($0)" } ?? stepLabel
                exportedStems.append(ExportedStem(
                    fileName: fileName,
                    relativePath: relativePath,
                    trackDescription: trackDesc,
                    displayName: displayName,
                    channels: item.channels,
                    frames: length,
                    clipCount: item.clipCount))
            }

            var masterFiles = [String]()
            var reaperMasters = [(name: String, relativePath: String, frames: UInt64, isPrevious: Bool)]()
            if options.includeMasters {
                for master in song.masters {
                    let outName: String
                    if exportName != song.name && (master.exportName == song.name + ".WAV" || master.exportName == song.name + "_z.WAV") {
                        outName = exportName + (master.isPrevious ? "_z.WAV" : ".WAV")
                    } else {
                        outName = master.exportName
                    }
                    onStep(outName, stemCount, stemCount)
                    let targetPath = mastersDir.appendingPathComponent(outName).path
                    try copy(from: master.path, to: targetPath, isCancelled: isCancelled)
                    masterFiles.append(outName)

                    let masterFrames: UInt64
                    if let f = try? ReadOnlyFile(path: master.path), let info = try? Wav.info(of: f) {
                        masterFrames = info.frames
                    } else {
                        masterFrames = songFrames
                    }
                    let relPath = options.organizeIntoSubfolders ? "Masters/" + outName : outName
                    reaperMasters.append((outName, relPath, masterFrames, master.isPrevious))
                }
            }

            var reaperFileName: String? = nil
            if options.generateReaperProject {
                let rppName = exportName + ".rpp"
                let rppContent = ReaperProject.render(
                    songName: exportName,
                    sampleRate: song.sampleRate,
                    stems: exportedStems,
                    masters: reaperMasters)
                let rppFile = try NewFile(path: folder.appendingPathComponent(rppName).path)
                try rppFile.append(Array(rppContent.utf8))
                try rppFile.finish()
                reaperFileName = rppName
            }

            let report = Report.text(song: song, exportName: exportName, options: options,
                                     stems: exportedStems, masterFiles: masterFiles,
                                     reaperProjectFile: reaperFileName, folder: folder)
            let reportFile = try NewFile(path: folder.appendingPathComponent(reportName).path)
            try reportFile.append(Array(report.utf8))
            try reportFile.finish()
            progress(1)
            return ExportResult(folder: folder, stemFiles: stemFiles, masterFiles: masterFiles,
                                reaperProjectFile: reaperFileName, notes: song.notes)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}
