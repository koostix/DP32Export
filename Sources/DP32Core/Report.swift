import Foundation

public enum Report {
    public static func text(song: SongPlan, exportName: String, options: ExportOptions,
                            stems: [ExportedStem], masterFiles: [String],
                            reaperProjectFile: String?, folder: URL) -> String {
        func time(_ frames: UInt64) -> String {
            String(format: "%.3f s", Double(frames) / Double(song.sampleRate))
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let hasStereo = stems.contains { $0.channels == 2 }
        var lines = [String]()
        lines.append("DP-32 Export report")
        lines.append("")
        lines.append("Song:      \(exportName)" + (exportName == song.name ? "" : "  (source folder: \(song.name))"))
        lines.append("Read from: \(song.folder.path)")
        lines.append("Written:   \(stamp)")
        lines.append("Format:    \(song.formatText), \(hasStereo ? "mono & stereo stems" : "mono stems")")
        lines.append("Length:    \(song.frames) samples (\(time(song.frames)))")
        lines.append("Padding:   " + (options.padToSongLength
            ? "every stem padded with silence to the song length"
            : "off; each stem ends 10 ms after its last clip, as the unit's own export does"))
        if options.organizeIntoSubfolders {
            lines.append("Layout:    Stems/ and Masters/ subfolders")
        }
        if let rpp = reaperProjectFile {
            lines.append("DAW file:  \(rpp) (REAPER project)")
        }
        lines.append("")
        lines.append("Every stem starts at time zero of the song.")
        lines.append("")
        lines.append("Stems")
        for stem in stems {
            lines.append("  \(stem.relativePath)   \(stem.trackDescription)   \(stem.frames) samples (\(time(stem.frames)))   \(stem.clipCount) clip\(stem.clipCount == 1 ? "" : "s")")
        }
        if let allow = options.includedStemIDs {
            let skipped = song.stems.count - song.stems.filter { allow.contains($0.id) }.count
            if skipped > 0 {
                lines.append("  (\(skipped) track\(skipped == 1 ? "" : "s") excluded by selection)")
            }
        }
        lines.append("")
        lines.append("Masters")
        if !options.includeMasters {
            lines.append("  skipped by export option")
        } else if masterFiles.isEmpty {
            lines.append("  none in the song folder")
        } else {
            for (master, outName) in zip(song.masters, masterFiles) {
                let rel = options.organizeIntoSubfolders ? "Masters/" + outName : outName
                let renamed = master.sourceName == outName ? "" : "   (copied from \(master.sourceName))"
                lines.append("  \(rel)   \(master.isPrevious ? "previous stereo master" : "stereo master")\(renamed)")
            }
        }
        lines.append("")
        lines.append("Warnings")
        if song.notes.isEmpty {
            lines.append("  none")
        }
        for note in song.notes {
            lines.append("  - \(note)")
        }
        lines.append("")
        lines.append("How close this is to the unit's own export")
        lines.append("  Audio outside clip edges is copied bit for bit. The first 10 ms of each clip and")
        lines.append("  the 10 ms after it are faded the way the unit does it. Against the one hardware")
        lines.append("  export available (24-bit / 48 kHz, 48 million samples) 7 samples differed, each by")
        lines.append("  1 LSB, all inside those fades. See docs/FORMAT.md in the DP32Export project.")
        lines.append("")
        lines.append("Provided as is, without warranty. Use at your own risk; keep a backup of your card")
        lines.append("and listen to these files before deleting anything from it.")
        lines.append("https://github.com/koostix/DP32Export")
        lines.append("")
        return lines.joined(separator: "\n")
    }
}
