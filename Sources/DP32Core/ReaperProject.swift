import Foundation

/// Generates a plain-text REAPER project (.rpp) referencing exported WAVs by relative path.
public enum ReaperProject {
    private static func quoted(_ value: String) -> String {
        let cleaned = value
            .replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"\(cleaned)\""
    }

    public static func render(songName: String,
                              sampleRate: Int,
                              stems: [ExportedStem],
                              masters: [(name: String, relativePath: String, frames: UInt64, isPrevious: Bool)]) -> String {
        var lines = [String]()
        lines.append("<REAPER_PROJECT 0.1 \"7.0\" \(Int(Date().timeIntervalSince1970))")
        lines.append("  RIPPLE 0")
        lines.append("  GROUPOVERRIDE 0 0 0")
        lines.append("  AUTOXFADE 129")
        lines.append("  SAMPLERATE \(sampleRate) 1 0")
        lines.append("  TEMPO 120 4 4")
        lines.append("  MASTER_NCH 2 2")
        lines.append("  NOTES 0 2")
        lines.append("  |Exported from Tascam DP-32SD by DP32Export (\(songName)).")
        lines.append("  |All stems start at 0:00.000.")
        lines.append("  >")

        for stem in stems {
            let duration = String(format: "%.6f", Double(stem.frames) / Double(sampleRate))
            let channels = stem.channels == 2 ? 2 : 2 // REAPER tracks default to 2-ch bus; source handles mono/stereo cleanly
            lines.append("  <TRACK")
            lines.append("    NAME \(quoted(stem.displayName))")
            lines.append("    VOLPAN 1 0 -1 -1 1")
            lines.append("    MUTESOLO 0 0 0")
            lines.append("    NCHAN \(channels)")
            lines.append("    <ITEM")
            lines.append("      POSITION 0")
            lines.append("      LENGTH \(duration)")
            lines.append("      LOOP 0")
            lines.append("      ALLTAKES 0")
            lines.append("      FADEIN 1 0 0 1 0 0 0")
            lines.append("      FADEOUT 1 0 0 1 0 0 0")
            lines.append("      MUTE 0 0")
            lines.append("      NAME \(quoted(stem.fileName))")
            lines.append("      VOLPAN 1 0 1 -1")
            lines.append("      SOFFS 0")
            lines.append("      PLAYRATE 1 1 0 -1 0 0.0025")
            lines.append("      <SOURCE WAVE")
            lines.append("        FILE \(quoted(stem.relativePath))")
            lines.append("      >")
            lines.append("    >")
            lines.append("  >")
        }

        for master in masters {
            let duration = String(format: "%.6f", Double(master.frames) / Double(sampleRate))
            let title = master.isPrevious ? "Previous Master (Muted Ref)" : "Stereo Master (Muted Ref)"
            lines.append("  <TRACK")
            lines.append("    NAME \(quoted(title))")
            lines.append("    VOLPAN 1 0 -1 -1 1")
            lines.append("    MUTESOLO 1 0 0")
            lines.append("    NCHAN 2")
            lines.append("    <ITEM")
            lines.append("      POSITION 0")
            lines.append("      LENGTH \(duration)")
            lines.append("      LOOP 0")
            lines.append("      ALLTAKES 0")
            lines.append("      FADEIN 1 0 0 1 0 0 0")
            lines.append("      FADEOUT 1 0 0 1 0 0 0")
            lines.append("      MUTE 0 0")
            lines.append("      NAME \(quoted(master.name))")
            lines.append("      VOLPAN 1 0 1 -1")
            lines.append("      SOFFS 0")
            lines.append("      PLAYRATE 1 1 0 -1 0 0.0025")
            lines.append("      <SOURCE WAVE")
            lines.append("        FILE \(quoted(master.relativePath))")
            lines.append("      >")
            lines.append("    >")
            lines.append("  >")
        }

        lines.append(">")
        lines.append("")
        return lines.joined(separator: "\n")
    }
}
