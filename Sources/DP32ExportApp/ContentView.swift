import SwiftUI
import UniformTypeIdentifiers
import DP32Core

private func formatByteCount(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var preview: AudioPreview
    @State private var isDropTargeted = false

    init(preview: AudioPreview) {
        self.preview = preview
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                songListPane
                    .frame(minWidth: 440, idealWidth: 560, maxWidth: .infinity)
                SongInspectorView(preview: preview)
                    .frame(minWidth: 300, idealWidth: 360, maxWidth: 480)
            }
            Divider()
            footer
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 4]))
                .background(Color.accentColor.opacity(0.06))
                .padding(6)
                .opacity(isDropTargeted ? 1 : 0)
                .allowsHitTesting(false)
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url, url.isFileURL {
                        lock.lock()
                        urls.append(url)
                        lock.unlock()
                    }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { model.handleDroppedURLs(urls) }
        }
        return !providers.isEmpty
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: model.cards.isEmpty ? "sdcard" : "sdcard.fill")
                .font(.title2)
                .foregroundColor(model.cards.isEmpty ? .secondary : .accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.cards.isEmpty ? "No DP-32SD card found" : "Card: " + model.cards.map { $0.path }.joined(separator: ", "))
                    .font(.headline)
                Text(model.cards.isEmpty
                     ? "Connect the DP-32SD by USB, insert its SD card, or drag a song folder here."
                     : "\(model.rows.count) songs found. The card is only ever read.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("Use at your own risk. Back up your card before exporting.")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            Spacer()
            Button("Open Folder…") { model.openFolder() }
            Button("Rescan") { model.rescan() }
                .disabled(model.exporting)
        }
        .padding(12)
    }

    private var songListPane: some View {
        VStack(spacing: 0) {
            listToolbar
            Divider()
            if model.rows.isEmpty {
                emptyState
            } else if model.filteredRows.isEmpty {
                filteredEmptyState
            } else {
                List(selection: $model.selection) {
                    ForEach(model.filteredRows) { row in
                        SongRowView(row: row, preview: preview, reveal: { model.reveal($0) })
                            .tag(row.id)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    private var listToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                TextField("Search songs…", text: $model.searchText)
                    .textFieldStyle(.plain)
                if !model.searchText.isEmpty {
                    Button {
                        model.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor))
            .cornerRadius(6)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 1))

            Picker("Filter", selection: $model.filter) {
                ForEach(SongFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .labelsHidden()
            .frame(width: 118)

            Picker("Sort", selection: $model.sortOrder) {
                ForEach(SongSort.allCases) { s in
                    Text(s.rawValue).tag(s)
                }
            }
            .labelsHidden()
            .frame(width: 130)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 32))
                .foregroundColor(.secondary)
            Text("No songs to show")
                .font(.title3)
            Text("Songs appear here when a DP-32SD card is mounted. You can also click Open Folder… or drag a song folder onto this window.")
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var filteredEmptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Text("No matching songs")
                .font(.headline)
            Text("Try clearing your search or changing the filter.")
                .foregroundColor(.secondary)
            Button("Reset Filter") {
                model.searchText = ""
                model.filter = .all
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.message.isEmpty {
                Text(model.message)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.isLowOnDiskSpace, let available = model.availableDestinationBytes {
                let needed = model.estimatedBytes(for: model.activeExportTargetRows)
                Label("Not enough free space on destination volume: need about \(formatByteCount(needed)), only \(formatByteCount(available)) available.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.red)
                    .font(.caption)
            }
            HStack(spacing: 8) {
                Text("Export to:")
                Text(model.destination.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundColor(.secondary)
                    .help(model.destination.path)
                if let available = model.availableDestinationBytes {
                    Text("(\(formatByteCount(available)) free)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Button("Change…") { model.chooseDestination() }
                    .disabled(model.exporting)
                Spacer()
            }
            HStack(spacing: 14) {
                Toggle("Pad stems to song length", isOn: $model.padToSongLength)
                    .help("Pad shorter stems with trailing silence so every WAV is the exact length of the song.")
                Toggle("Include masters", isOn: $model.includeMasters)
                    .help("Copy the song's stereo master WAV(s) alongside the stems.")
                Toggle("Stems/ & Masters/ folders", isOn: $model.organizeIntoSubfolders)
                    .help("Organize exported files into Stems/ and Masters/ subfolders.")
                Toggle("REAPER (.rpp)", isOn: $model.generateReaperProject)
                    .help("Generate a ready-to-open REAPER project file with all stems time-aligned at 0:00.")
                Spacer()
            }
            .font(.caption)
            .disabled(model.exporting)
            HStack(spacing: 8) {
                Text(model.exporting && !model.exportBatchStatus.isEmpty ? model.exportBatchStatus : summary)
                    .foregroundColor(.secondary)
                Spacer()
                if model.exporting {
                    Button("Cancel") { model.cancel() }
                } else if !model.notExportedReadyRows.isEmpty && model.notExportedReadyRows.count < model.readyRows.count {
                    Button("Export New (\(model.notExportedReadyRows.count))") {
                        model.export(model.notExportedReadyRows)
                    }
                }
                Button(exportSelectedTitle) { model.export(model.selectedReadyRows) }
                    .disabled(model.exporting || model.selectedReadyRows.isEmpty)
                Button("Export All") { model.export(model.readyRows) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.exporting || model.readyRows.isEmpty)
            }
        }
        .padding(12)
    }

    private var exportSelectedTitle: String {
        model.selectedReadyRows.isEmpty ? "Export Selected" : "Export Selected (\(model.selectedReadyRows.count))"
    }

    private var summary: String {
        let ready = model.readyRows.count
        let refused = model.rows.filter { if case .refused = $0.check { return true } else { return false } }.count
        var parts = ["\(ready) ready"]
        if refused > 0 { parts.append("\(refused) cannot be exported") }
        if !model.selection.isEmpty { parts.append("\(model.selection.count) selected") }
        let est = model.estimatedBytes(for: model.activeExportTargetRows)
        if est > 0 {
            let scope = model.selectedReadyRows.isEmpty ? "all" : "selected"
            parts.append("~\(formatByteCount(est)) (\(scope))")
        }
        return parts.joined(separator: " • ")
    }
}

struct SongRowView: View {
    @EnvironmentObject var model: AppModel
    let row: SongRow
    @ObservedObject var preview: AudioPreview
    let reveal: (URL) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            if let master = row.primaryMaster {
                let active = preview.isLoaded(path: master.path) && preview.isPlaying
                Button {
                    preview.toggle(path: master.path, title: master.sourceName)
                } label: {
                    Image(systemName: active ? "pause.circle.fill" : "play.circle")
                        .font(.title3)
                        .foregroundColor(active ? .accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .help(active ? "Pause preview" : "Preview stereo master (\(master.sourceName))")
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(.body.weight(.medium))
                    let custom = model.resolvedExportName(for: row)
                    if custom != row.name {
                        Text("→ \(custom)")
                            .font(.caption)
                            .foregroundColor(.accentColor)
                            .lineLimit(1)
                    }
                    if let plan = row.plan, !plan.notes.isEmpty {
                        Label("\(plan.notes.count)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundColor(.orange)
                            .help(plan.notes.joined(separator: "\n\n"))
                    }
                }
                detail
            }
            Spacer(minLength: 10)
            status
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var detail: some View {
        switch row.check {
        case .checking:
            Text("Reading…")
                .font(.caption)
                .foregroundColor(.secondary)
        case .ready(let plan):
            Text("\(plan.formatText)  •  \(formatDuration(plan.seconds))  •  Tracks \(plan.trackText)")
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        case .refused(let reason):
            Text("Cannot export: \(reason).")
                .font(.caption)
                .foregroundColor(.red)
                .lineLimit(2)
        }
    }

    @ViewBuilder private var status: some View {
        switch row.export {
        case .idle:
            switch row.check {
            case .checking:
                ProgressView().controlSize(.small)
            case .ready:
                if let existing = row.existingExport {
                    HStack(spacing: 6) {
                        Text("In Destination")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("Reveal") { reveal(existing) }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                } else {
                    Text("Ready")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.green)
                }
            case .refused:
                Text("Not exportable")
                    .font(.caption)
                    .foregroundColor(.red)
            }
        case .waiting:
            Text("Waiting…")
                .font(.caption)
                .foregroundColor(.secondary)
        case .running(let fraction, let label):
            VStack(alignment: .trailing, spacing: 2) {
                ProgressView(value: fraction)
                    .frame(width: 130)
                if !label.isEmpty {
                    Text(label)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        case .done(let folder, let notes):
            HStack(spacing: 6) {
                Text(notes == 0 ? "Exported" : "Exported (notes)")
                    .font(.caption.weight(.medium))
                    .foregroundColor(.green)
                Button("Reveal") { reveal(folder) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        case .failed(let reason):
            Text("Failed: \(reason)")
                .font(.caption)
                .foregroundColor(.red)
                .frame(maxWidth: 220, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SongInspectorView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var preview: AudioPreview
    @State private var selectedMasterIndex = 0

    var body: some View {
        let selected = model.selectedRows
        Group {
            if selected.isEmpty {
                emptyInspector
            } else if selected.count > 1 {
                multiSelectionInspector(selected)
            } else if let row = selected.first {
                singleSongInspector(row)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var emptyInspector: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "sidebar.right")
                .font(.system(size: 28))
                .foregroundColor(.secondary)
            Text("Song Inspector")
                .font(.headline)
            Text("Select a song to inspect its tracks, read warnings, and preview the stereo master.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 220)
            Spacer()
        }
        .padding()
    }

    private func multiSelectionInspector(_ rows: [SongRow]) -> some View {
        let ready = rows.compactMap { $0.plan }
        let refused = rows.filter { if case .refused = $0.check { return true } else { return false } }.count
        let already = rows.filter { $0.isAlreadyExported }.count
        let totalSeconds = ready.reduce(0.0) { $0 + $1.seconds }
        let totalStems = ready.reduce(0) { $0 + $1.stems.count }
        let estBytes = model.estimatedBytes(for: rows)

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(rows.count) Songs Selected")
                    .font(.title3.weight(.semibold))
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    inspectorRow("Ready to export", "\(ready.count)")
                    if refused > 0 { inspectorRow("Not exportable", "\(refused)") }
                    if already > 0 { inspectorRow("Already in destination", "\(already)") }
                    inspectorRow("Total stems", "\(totalStems)")
                    inspectorRow("Combined duration", formatDuration(totalSeconds))
                    inspectorRow("Estimated size", formatByteCount(estBytes))
                }
                Spacer()
            }
            .padding(14)
        }
    }

    private func singleSongInspector(_ row: SongRow) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.name)
                        .font(.title3.weight(.semibold))
                    HStack(spacing: 8) {
                        Text("Source: \(row.source)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("Reveal Source") { model.reveal(row.url) }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    if let existing = row.existingExport {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                                .font(.caption)
                            Text("Already exported in destination")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Button("Reveal") { model.reveal(existing) }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                }

                Divider()

                switch row.check {
                case .checking:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading edit list and clip files…")
                            .foregroundColor(.secondary)
                    }
                case .refused(let reason):
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Cannot Export", systemImage: "xmark.octagon.fill")
                            .font(.headline)
                            .foregroundColor(.red)
                        Text(reason)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08))
                    .cornerRadius(8)

                case .ready(let plan):
                    // Export name customization
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Export Name")
                            .font(.subheadline.weight(.semibold))
                        HStack(spacing: 6) {
                            TextField(row.name, text: Binding(
                                get: { model.customization(for: row.id).customName },
                                set: { model.setCustomName($0, for: row.id) }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .disabled(model.exporting)
                            if !model.customization(for: row.id).customName.isEmpty {
                                Button {
                                    model.setCustomName("", for: row.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Reset to original song folder name")
                            }
                        }
                        let resolved = model.resolvedExportName(for: row)
                        if !model.customization(for: row.id).customName.isEmpty && resolved != model.customization(for: row.id).customName {
                            Text("Will export as: \(resolved)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    // Metadata summary
                    VStack(alignment: .leading, spacing: 5) {
                        inspectorRow("Format", plan.formatText)
                        inspectorRow("Length", formatDuration(plan.seconds))
                        inspectorRow("Selected stems", "\(model.includedStemCount(for: row)) of \(plan.stems.count)")
                        inspectorRow("Estimated size", formatByteCount(plan.estimatedExportBytes(options: model.exportOptions(for: row))))
                        if let date = plan.modifiedDate {
                            inspectorRow("Modified", date.formatted(date: .abbreviated, time: .shortened))
                        }
                    }

                    // Audio preview
                    previewSection(for: plan)

                    // Warnings / Notes
                    if !plan.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(plan.notes.count == 1 ? "1 Note" : "\(plan.notes.count) Notes",
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.orange)
                            ForEach(plan.notes, id: \.self) { note in
                                Text("• \(note)")
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.1))
                        .cornerRadius(8)
                    }

                    // Tracks (with selection, custom labels, and stereo pairs)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("Tracks (\(model.includedStemCount(for: row))/\(plan.stems.count))")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if !plan.pairableStereoTracks.isEmpty {
                                let allPaired = Set(plan.pairableStereoTracks).isSubset(of: model.customization(for: row.id).stereoPairs)
                                Button(allPaired ? "Unpair 9–32" : "Pair 9–32") {
                                    model.toggleAllStereoPairs(for: row)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(model.exporting)
                                .help("Interleave paired stereo tracks (9/10–31/32) into stereo WAVs")
                            }
                            Button("All") { model.setAllStemsIncluded(true, for: row) }
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(model.exporting)
                            Button("None") { model.setAllStemsIncluded(false, for: row) }
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(model.exporting)
                        }
                        VStack(spacing: 6) {
                            ForEach(plan.stems) { stem in
                                let included = model.isStemIncluded(stem.id, in: row.id)
                                let isOddPairable = stem.track >= 9 && stem.track % 2 == 1
                                    && plan.stems.contains(where: { $0.track == stem.track + 1 && $0.virtual == stem.virtual })
                                let isPairedPartner = stem.track >= 10 && stem.track % 2 == 0
                                    && model.isStereoPairEnabled(stem.track - 1, in: row.id)
                                    && included
                                    && plan.stems.contains(where: { $0.track == stem.track - 1 && $0.virtual == stem.virtual && model.isStemIncluded($0.id, in: row.id) })

                                HStack(spacing: 6) {
                                    Toggle("", isOn: Binding(
                                        get: { included },
                                        set: { model.setStemIncluded($0, stemID: stem.id, in: row.id) }
                                    ))
                                    .labelsHidden()
                                    .disabled(model.exporting)

                                    Text(stem.suffix.hasPrefix("_") ? String(stem.suffix.dropFirst()) : stem.suffix)
                                        .font(.system(.caption, design: .monospaced).weight(.medium))
                                        .foregroundColor(included ? .primary : .secondary)
                                        .frame(width: 56, alignment: .leading)

                                    if isPairedPartner {
                                        Text("Paired with TRK\(String(format: "%02d", stem.track - 1))")
                                            .font(.caption2)
                                            .foregroundColor(.accentColor)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    } else {
                                        TextField("Label…", text: Binding(
                                            get: { model.trackLabel(for: stem.id, in: row.id) },
                                            set: { model.setTrackLabel($0, for: stem.id, in: row.id) }
                                        ))
                                        .textFieldStyle(.plain)
                                        .font(.caption)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color(nsColor: .textBackgroundColor).opacity(included ? 1 : 0.4))
                                        .cornerRadius(4)
                                        .disabled(!included || model.exporting)
                                    }

                                    if isOddPairable && included {
                                        let paired = model.isStereoPairEnabled(stem.track, in: row.id)
                                        Button(paired ? "Stereo" : "Mono") {
                                            model.setStereoPair(!paired, oddTrack: stem.track, in: row.id)
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                        .tint(paired ? .accentColor : .secondary)
                                        .disabled(model.exporting)
                                        .help("Toggle stereo interleaving for tracks \(stem.track) & \(stem.track + 1)")
                                    }

                                    Text(formatDuration(Double(stem.frames) / Double(plan.sampleRate)))
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .frame(width: 42, alignment: .trailing)
                                }
                                .opacity(included ? 1.0 : 0.55)
                            }
                        }
                        .padding(8)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .cornerRadius(6)
                    }

                    // Masters
                    if !plan.masters.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Stereo Masters")
                                .font(.subheadline.weight(.semibold))
                            VStack(spacing: 4) {
                                ForEach(plan.masters, id: \.path) { master in
                                    HStack {
                                        Text(master.sourceName)
                                            .font(.caption)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        if master.isPrevious {
                                            Text("Previous")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Text(formatByteCount(master.size))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                            .padding(8)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .cornerRadius(6)
                        }
                    }
                }
            }
            .padding(14)
        }
        .onChange(of: row.id) { _ in
            selectedMasterIndex = 0
        }
    }

    @ViewBuilder
    private func previewSection(for plan: SongPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Audio Preview")
                .font(.subheadline.weight(.semibold))

            if plan.masters.isEmpty {
                Text("No stereo master WAV was found in this song folder. Bounce a master on the DP-32SD to preview it here.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                let idx = min(selectedMasterIndex, plan.masters.count - 1)
                let master = plan.masters[idx]
                let loaded = preview.isLoaded(path: master.path)

                if plan.masters.count > 1 {
                    Picker("Master", selection: $selectedMasterIndex) {
                        ForEach(plan.masters.indices, id: \.self) { i in
                            Text(plan.masters[i].isPrevious ? "Previous Master" : "Stereo Master").tag(i)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                HStack(spacing: 10) {
                    Button {
                        preview.toggle(path: master.path, title: master.sourceName)
                    } label: {
                        Image(systemName: loaded && preview.isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderedProminent)

                    VStack(alignment: .leading, spacing: 2) {
                        Slider(
                            value: Binding(
                                get: { loaded ? preview.currentTime : 0 },
                                set: { newVal in
                                    if !loaded {
                                        preview.play(path: master.path, title: master.sourceName)
                                    }
                                    preview.seek(to: newVal)
                                }
                            ),
                            in: 0...max(loaded ? preview.duration : 1, 0.1)
                        )
                        HStack {
                            Text(formatDuration(loaded ? preview.currentTime : 0))
                            Spacer()
                            Text(loaded && preview.duration > 0 ? formatDuration(preview.duration) : master.sourceName)
                        }
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.secondary)
                    }
                }

                if let err = preview.errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(8)
    }

    private func inspectorRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
        }
    }
}
