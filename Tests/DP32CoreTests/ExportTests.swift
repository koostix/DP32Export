import XCTest
@testable import DP32Core

final class ExportTests: XCTestCase {
    /// Clip A: 5,000 samples used + 480 tail. Clip B: 3,000 used + 480 tail.
    let clipA = testSamples(count: 5_480, seed: 1)
    let clipB = testSamples(count: 3_480, seed: 2)

    /// Track 1: clip A from 0.
    /// Track 2: 1,000 of silence, clip B, then A[3000..<4500] starting exactly where B ends (a punch-out).
    /// Track 3: clip B, a 2,000-sample gap, clip A.
    private func makeSong(_ scratch: Scratch, name: String = "SONG", bits: Int = 24,
                          configure: (inout SyntheticEDL) -> Void = { _ in }) throws -> URL {
        let folder = try scratch.folder(name)
        var edl = SyntheticEDL()
        if bits == 16 { edl.bits = 16; edl.sampleRate = 44_100 }
        edl.files = [(0, "ZZ0000_1.wav"), (1, "ZZ0001_1.wav")]
        edl.versions[0] = [[.init(file: 0, length: 5_000)]]
        edl.versions[8] = [[.init(file: nil, length: 1_000), .init(file: 1, length: 3_000),
                            .init(file: 0, length: 1_500, source: 3_000, fadeOut: 0)]]
        edl.versions[16] = [[.init(file: 1, length: 3_000), .init(file: nil, length: 2_000), .init(file: 0, length: 5_000)]]
        configure(&edl)
        try scratch.write(edl.build(), to: folder.appendingPathComponent("edltable.sys"))
        try scratch.write([UInt8](repeating: 0, count: 2_996), to: folder.appendingPathComponent("song.sys"))
        let rate = bits == 16 ? 44_100 : 48_000
        try scratch.write(wavBytes(clipA, sampleRate: rate, bits: bits), to: folder.appendingPathComponent("ZZ0000_1.wav"))
        try scratch.write(wavBytes(clipB, sampleRate: rate, bits: bits), to: folder.appendingPathComponent("ZZ0001_1.wav"))
        return folder
    }

    private func plan(_ folder: URL) throws -> SongPlan {
        switch Song.inspect(folder) {
        case .ready(let plan): return plan
        case .refused(let reason): throw Refusal(reason)
        }
    }

    private func refusal(_ folder: URL) -> String {
        if case .refused(let reason) = Song.inspect(folder) { return reason }
        XCTFail("expected the song to be refused")
        return ""
    }

    func testEndToEndRender() throws {
        let scratch = try Scratch()
        let song = try plan(try makeSong(scratch))
        XCTAssertEqual(song.stems.map { $0.suffix }, ["_TRK01", "_TRK02", "_TRK03"])
        XCTAssertEqual(song.stems.map { $0.frames }, [5_480, 5_980, 10_480])
        XCTAssertEqual(song.frames, 10_480)

        let out = scratch.url.appendingPathComponent("exports")
        let result = try Exporter.export(song, to: out)
        XCTAssertEqual(result.folder.lastPathComponent, "SONG")
        XCTAssertEqual(result.stemFiles, ["SONG_TRK01.WAV", "SONG_TRK02.WAV", "SONG_TRK03.WAV"])
        let fade = EdgeFade(length: 480)

        // Track 1: fade-in, untouched body, fade-out past the end.
        let one = try readStem(result.folder.appendingPathComponent("SONG_TRK01.WAV").path)
        XCTAssertEqual(one.count, 5_480)
        for i in 0..<480 { XCTAssertEqual(one[i], fade.mix(outgoing: 0, incoming: clipA[i], at: i)) }
        XCTAssertEqual(Array(one[480..<5_000]), Array(clipA[480..<5_000]))
        for i in 0..<480 { XCTAssertEqual(one[5_000 + i], fade.mix(outgoing: clipA[5_000 + i], incoming: 0, at: i)) }

        // The header is the 44 bytes the unit writes.
        let header = try ReadOnlyFile(path: result.folder.appendingPathComponent("SONG_TRK01.WAV").path).bytes(at: 0, count: 44)
        XCTAssertEqual(header, Wav.header(sampleRate: 48_000, bits: 24, channels: 1, dataBytes: 5_480 * 3))

        // Track 2: leading silence, then the punch-out crossfade where B stops and A resumes.
        let two = try readStem(result.folder.appendingPathComponent("SONG_TRK02.WAV").path)
        XCTAssertEqual(two.count, 5_980)
        XCTAssertEqual(Array(two[0..<1_000]), [Int32](repeating: 0, count: 1_000))
        for i in 0..<480 { XCTAssertEqual(two[1_000 + i], fade.mix(outgoing: 0, incoming: clipB[i], at: i)) }
        XCTAssertEqual(Array(two[1_480..<4_000]), Array(clipB[480..<3_000]))
        for i in 0..<480 { XCTAssertEqual(two[4_000 + i], fade.mix(outgoing: clipB[3_000 + i], incoming: clipA[3_000 + i], at: i)) }
        XCTAssertEqual(Array(two[4_480..<5_500]), Array(clipA[3_480..<4_500]))
        for i in 0..<480 { XCTAssertEqual(two[5_500 + i], fade.mix(outgoing: clipA[4_500 + i], incoming: 0, at: i)) }

        // Track 3: a gap. B fades out into it, the rest of the gap is silent, A fades in.
        let three = try readStem(result.folder.appendingPathComponent("SONG_TRK03.WAV").path)
        XCTAssertEqual(three.count, 10_480)
        for i in 0..<480 { XCTAssertEqual(three[3_000 + i], fade.mix(outgoing: clipB[3_000 + i], incoming: 0, at: i)) }
        XCTAssertEqual(Array(three[3_480..<5_000]), [Int32](repeating: 0, count: 1_520))
        for i in 0..<480 { XCTAssertEqual(three[5_000 + i], fade.mix(outgoing: 0, incoming: clipA[i], at: i)) }
        XCTAssertEqual(Array(three[5_480..<10_000]), Array(clipA[480..<5_000]))

        // The report is there and names every stem and the gap.
        let report = try String(contentsOf: result.folder.appendingPathComponent(Exporter.reportName), encoding: .utf8)
        XCTAssertTrue(report.contains("SONG_TRK03.WAV"))
        XCTAssertTrue(report.contains("gap"))
        XCTAssertTrue(song.notes.contains { $0.contains("gap") })
    }

    func testChunkBoundariesDoNotChangeTheResult() throws {
        // A stem longer than one render pass, with a clip that starts just before a pass boundary.
        let scratch = try Scratch()
        let long = testSamples(count: 70_000 + 480, seed: 3)
        let folder = try makeSong(scratch) { edl in
            edl.files.append((2, "ZZ0002_1.wav"))
            edl.versions[24] = [[.init(file: nil, length: 65_300), .init(file: 2, length: 70_000)]]
        }
        try scratch.write(wavBytes(long), to: folder.appendingPathComponent("ZZ0002_1.wav"))
        let song = try plan(folder)
        let result = try Exporter.export(song, to: scratch.url.appendingPathComponent("exports"))
        let four = try readStem(result.folder.appendingPathComponent("SONG_TRK04.WAV").path)
        let fade = EdgeFade(length: 480)
        XCTAssertEqual(four.count, 65_300 + 70_000 + 480)
        XCTAssertEqual(Array(four[0..<65_300]), [Int32](repeating: 0, count: 65_300))
        for i in 0..<480 { XCTAssertEqual(four[65_300 + i], fade.mix(outgoing: 0, incoming: long[i], at: i)) }
        XCTAssertEqual(Array(four[65_780..<135_300]), Array(long[480..<70_000]))
        for i in 0..<480 { XCTAssertEqual(four[135_300 + i], fade.mix(outgoing: long[70_000 + i], incoming: 0, at: i)) }
    }

    func testPadMakesEveryStemTheSongLength() throws {
        let scratch = try Scratch()
        let song = try plan(try makeSong(scratch))
        let result = try Exporter.export(song, to: scratch.url.appendingPathComponent("exports"),
                                         options: ExportOptions(padToSongLength: true))
        let one = try readStem(result.folder.appendingPathComponent("SONG_TRK01.WAV").path)
        XCTAssertEqual(one.count, 10_480)
        XCTAssertEqual(Array(one[5_480..<10_480]), [Int32](repeating: 0, count: 5_000))
        XCTAssertEqual(Array(one[480..<5_000]), Array(clipA[480..<5_000]))
    }

    func testVirtualTracksGetSuffixOnlyWhenThereIsMoreThanOne() throws {
        let scratch = try Scratch()
        let folder = try makeSong(scratch) { edl in
            edl.versions[1] = [[.init(file: 1, length: 3_000)]]     // track 1, virtual track 2
            edl.versions[18] = [[.init(file: 1, length: 3_000)]]    // track 3, virtual track 3 as well as 1
        }
        let song = try plan(folder)
        XCTAssertEqual(song.stems.map { $0.suffix }, ["_TRK01_V1", "_TRK01_V2", "_TRK02", "_TRK03_V1", "_TRK03_V3"])
        XCTAssertTrue(song.notes.contains { $0.contains("virtual") })
    }

    func testNeverWritesIntoAnExistingFolder() throws {
        let scratch = try Scratch()
        let song = try plan(try makeSong(scratch))
        let out = scratch.url.appendingPathComponent("exports")
        XCTAssertEqual(try Exporter.export(song, to: out).folder.lastPathComponent, "SONG")
        XCTAssertEqual(try Exporter.export(song, to: out).folder.lastPathComponent, "SONG 2")
        XCTAssertEqual(try Exporter.export(song, to: out).folder.lastPathComponent, "SONG 3")
    }

    func testMastersAreFoundEvenWhenTheFolderWasRenamed() throws {
        let scratch = try Scratch()
        let folder = try makeSong(scratch, name: "Renamed On The Mac")
        let stereo = wavBytes(testSamples(count: 2_000, seed: 9), channels: 2)
        try scratch.write(stereo, to: folder.appendingPathComponent("20251102_0002.WAV"))
        try scratch.write(stereo, to: folder.appendingPathComponent("20251102_0002_z.WAV"))
        let song = try plan(folder)
        XCTAssertEqual(song.masters.map { $0.exportName }, ["Renamed On The Mac.WAV", "Renamed On The Mac_z.WAV"])
        let result = try Exporter.export(song, to: scratch.url.appendingPathComponent("exports"))
        XCTAssertEqual(result.masterFiles.count, 2)
        let copied = try Data(contentsOf: result.folder.appendingPathComponent("Renamed On The Mac.WAV"))
        XCTAssertEqual([UInt8](copied), stereo)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.folder.appendingPathComponent("Renamed On The Mac_TRK01.WAV").path))
    }

    func testRefusesDestinationsInsideTheSongAroundItOrOnACard() throws {
        let scratch = try Scratch()
        let folder = try makeSong(scratch)
        let song = try plan(folder)
        XCTAssertThrowsError(try Exporter.export(song, to: folder.appendingPathComponent("out")))
        XCTAssertThrowsError(try Exporter.export(song, to: folder))
        XCTAssertThrowsError(try Exporter.export(song, to: scratch.url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("out").path))

        let card = try scratch.folder("CARD")
        try scratch.write([0], to: card.appendingPathComponent("dp-24.sys"))
        _ = try scratch.folder("CARD/MUSIC")
        XCTAssertTrue(Card.isCardRoot(card))
        XCTAssertThrowsError(try Exporter.export(song, to: card.appendingPathComponent("AudioDepot/exports")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: card.appendingPathComponent("AudioDepot").path))
    }

    func testRefusesMissingShortOrWrongClipFiles() throws {
        let scratch = try Scratch()
        var folder = try makeSong(scratch, name: "MISSING")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("ZZ0001_1.wav"))
        XCTAssertTrue(refusal(folder).contains("ZZ0001_1.wav"))

        folder = try makeSong(scratch, name: "SHORT")
        try scratch.write(wavBytes(Array(clipA[0..<5_479])), to: folder.appendingPathComponent("ZZ0000_1.wav"))
        XCTAssertTrue(refusal(folder).contains("shorter"))

        folder = try makeSong(scratch, name: "STEREO")
        try scratch.write(wavBytes(clipA, channels: 2), to: folder.appendingPathComponent("ZZ0000_1.wav"))
        XCTAssertTrue(refusal(folder).contains("mono"))

        folder = try makeSong(scratch, name: "LINK")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("ZZ0000_1.wav"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("ZZ0000_1.wav"),
                                                   withDestinationURL: scratch.url.appendingPathComponent("SHORT/ZZ0001_1.wav"))
        XCTAssertTrue(refusal(folder).contains("ZZ0000_1.wav"))

        folder = try scratch.folder("EMPTY")
        XCTAssertTrue(refusal(folder).contains("edltable.sys"))
    }

    func testRefusesEdgeCasesTheHardwareWasNeverSeenDoing() throws {
        let scratch = try Scratch()
        var folder = try makeSong(scratch, name: "TINYGAP") { edl in
            edl.versions[24] = [[.init(file: 1, length: 3_000), .init(file: nil, length: 479), .init(file: 0, length: 5_000)]]
        }
        XCTAssertTrue(refusal(folder).contains("gap"))
        folder = try makeSong(scratch, name: "TINYCLIP") { edl in
            edl.versions[24] = [[.init(file: 1, length: 479)]]
        }
        XCTAssertTrue(refusal(folder).contains("shorter"))
        folder = try makeSong(scratch, name: "NOAUDIO") { edl in
            edl.versions[0] = [[]]; edl.versions[8] = [[]]; edl.versions[16] = [[]]
        }
        XCTAssertTrue(refusal(folder).contains("nothing"))
    }

    func testSixteenBitSongRendersAndIsFlaggedUnverified() throws {
        let scratch = try Scratch()
        let song = try plan(try makeSong(scratch, bits: 16))
        XCTAssertEqual(song.fadeLength, 441)
        XCTAssertTrue(song.notes.contains { $0.contains("16-bit") })
        let result = try Exporter.export(song, to: scratch.url.appendingPathComponent("exports"))
        let one = try readStem(result.folder.appendingPathComponent("SONG_TRK01.WAV").path)
        let fade = EdgeFade(length: 441)
        let a16 = clipA.map { ($0 >> 8) << 8 }     // what a 16-bit file holds, as 24-bit values
        XCTAssertEqual(one.count, 5_441)
        for i in 0..<441 { XCTAssertEqual(one[i], (fade.mix(outgoing: 0, incoming: a16[i], at: i) >> 8) << 8) }
        XCTAssertEqual(Array(one[441..<5_000]), Array(a16[441..<5_000]))
    }

    func testCancelRemovesTheNewFolder() throws {
        let scratch = try Scratch()
        let song = try plan(try makeSong(scratch))
        let out = scratch.url.appendingPathComponent("exports")
        XCTAssertThrowsError(try Exporter.export(song, to: out, isCancelled: { true }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathComponent("SONG").path))
    }

    func testSongFoldersAreFoundOnCardsAndInPlainFolders() throws {
        let scratch = try Scratch()
        let card = try scratch.folder("CARD")
        try scratch.write([0], to: card.appendingPathComponent("dp-24.sys"))
        let music = try scratch.folder("CARD/MUSIC")
        _ = try scratch.folder("CARD/AudioDepot")
        for name in ["B_SONG", "A_SONG"] {
            let song = try scratch.folder("CARD/MUSIC/" + name)
            try scratch.write([0], to: song.appendingPathComponent("edltable.sys"))
        }
        _ = try scratch.folder("CARD/MUSIC/not a song")
        XCTAssertEqual(Card.songFolders(in: card).map { $0.lastPathComponent }, ["A_SONG", "B_SONG"])
        XCTAssertEqual(Card.songFolders(in: music).map { $0.lastPathComponent }, ["A_SONG", "B_SONG"])
        XCTAssertEqual(Card.songFolders(in: music.appendingPathComponent("A_SONG")).count, 1)
        XCTAssertNotNil(Card.cardRoot(containing: music.appendingPathComponent("A_SONG/later/not/there")))
        XCTAssertNil(Card.cardRoot(containing: scratch.url))
    }

    func testEstimatedExportBytesExistingFolderAndDiskSpace() throws {
        let scratch = try Scratch()
        let folder = try makeSong(scratch, name: "SIZE_TEST")
        let stereo = wavBytes(testSamples(count: 1_000, seed: 7), channels: 2)
        try scratch.write(stereo, to: folder.appendingPathComponent("SIZE_TEST.WAV"))
        let song = try plan(folder)
        XCTAssertNotNil(song.modifiedDate)

        let stem1Bytes: UInt64 = 44 + 5_480 * 3
        let stem2Bytes: UInt64 = 44 + 5_980 * 3
        let stem3Bytes: UInt64 = 44 + 10_480 * 3
        let masterBytes = UInt64(stereo.count)
        let expectedUnpadded: UInt64 = 4_096 + stem1Bytes + stem2Bytes + stem3Bytes + masterBytes
        let expectedPadded: UInt64 = 4_096 + (3 * stem3Bytes) + masterBytes
        XCTAssertEqual(song.estimatedExportBytes(padToSongLength: false), expectedUnpadded)
        XCTAssertEqual(song.estimatedExportBytes(padToSongLength: true), expectedPadded)

        let out = scratch.url.appendingPathComponent("exports")
        XCTAssertNil(Exporter.existingExportFolder(for: "SIZE_TEST", in: out))
        XCTAssertNotNil(Exporter.availableDiskSpace(at: out.appendingPathComponent("not-yet-created")))

        // Unrelated folder without Export Report.txt is not flagged as an existing export.
        _ = try scratch.folder("exports/OTHER")
        XCTAssertNil(Exporter.existingExportFolder(for: "OTHER", in: out))

        var steps = [String]()
        let result = try Exporter.export(song, to: out, onStep: { label, idx, total in
            steps.append("\(label):\(idx)/\(total)")
        })
        XCTAssertEqual(Exporter.existingExportFolder(for: "SIZE_TEST", in: out)?.standardizedFileURL,
                       result.folder.standardizedFileURL)
        XCTAssertEqual(steps, ["TRK01:1/3", "TRK02:2/3", "TRK03:3/3", "SIZE_TEST.WAV:3/3"])
    }

    func testCustomNamingTrackSelectionLabelsSubfoldersAndReaperProject() throws {
        let scratch = try Scratch()
        let folder = try makeSong(scratch, name: "20261224_0001")
        let stereo = wavBytes(testSamples(count: 2_000, seed: 11), channels: 2)
        try scratch.write(stereo, to: folder.appendingPathComponent("20261224_0001.WAV"))
        let song = try plan(folder)

        XCTAssertEqual(Exporter.sanitizeName("  Midnight / Blues: Live.. "), "Midnight Blues Live")
        XCTAssertEqual(Exporter.sanitizeName(".."), "")

        let trk1 = song.stems[0]
        let trk3 = song.stems[2]
        let options = ExportOptions(
            padToSongLength: false,
            customSongName: "Midnight / Blues",
            includedStemIDs: [trk1.id, trk3.id],
            trackLabels: [trk1.id: "Kick", trk3.id: "Lead:Vox"],
            stereoPairs: [],
            includeMasters: true,
            organizeIntoSubfolders: true,
            generateReaperProject: true
        )

        let out = scratch.url.appendingPathComponent("exports")
        let result = try Exporter.export(song, to: out, options: options)
        XCTAssertEqual(result.folder.lastPathComponent, "Midnight Blues")
        XCTAssertEqual(result.stemFiles, ["Midnight Blues_TRK01_Kick.WAV", "Midnight Blues_TRK03_Lead Vox.WAV"])
        XCTAssertEqual(result.masterFiles, ["Midnight Blues.WAV"])
        XCTAssertEqual(result.reaperProjectFile, "Midnight Blues.rpp")

        XCTAssertTrue(FileManager.default.fileExists(atPath: result.folder.appendingPathComponent("Stems/Midnight Blues_TRK01_Kick.WAV").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.folder.appendingPathComponent("Masters/Midnight Blues.WAV").path))

        let rpp = try String(contentsOf: result.folder.appendingPathComponent("Midnight Blues.rpp"), encoding: .utf8)
        XCTAssertTrue(rpp.contains("SAMPLERATE 48000 1 0"))
        XCTAssertTrue(rpp.contains("NAME \"TRK01 - Kick\""))
        XCTAssertTrue(rpp.contains("FILE \"Stems/Midnight Blues_TRK01_Kick.WAV\""))
        XCTAssertTrue(rpp.contains("FILE \"Masters/Midnight Blues.WAV\""))
        XCTAssertTrue(rpp.contains("MUTESOLO 1 0 0"))

        // Empty track selection is refused cleanly.
        XCTAssertThrowsError(try Exporter.export(song, to: out, options: ExportOptions(includedStemIDs: [])))
    }

    func testStereoPairInterleavingMatchesMonoRenders() throws {
        let scratch = try Scratch()
        // Tracks 9 (key 64) and 10 (key 72) form a DP-32SD stereo pair with different lengths.
        let folder = try makeSong(scratch, name: "STEREO_PAIR") { edl in
            edl.versions[64] = [[.init(file: 0, length: 5_000)]] // Track 9: 5,480 frames
            edl.versions[72] = [[.init(file: 1, length: 3_000)]] // Track 10: 3,480 frames
        }
        let song = try plan(folder)
        XCTAssertEqual(song.pairableStereoTracks, [9])

        let trk9 = try XCTUnwrap(song.stems.first { $0.track == 9 })
        let trk10 = try XCTUnwrap(song.stems.first { $0.track == 10 })

        let outMono = scratch.url.appendingPathComponent("mono")
        let monoRes = try Exporter.export(song, to: outMono, options: ExportOptions(includedStemIDs: [trk9.id, trk10.id]))
        let leftMono = try readStem(monoRes.folder.appendingPathComponent("STEREO_PAIR_TRK09.WAV").path)
        let rightMono = try readStem(monoRes.folder.appendingPathComponent("STEREO_PAIR_TRK10.WAV").path)

        let outStereo = scratch.url.appendingPathComponent("stereo")
        let stereoRes = try Exporter.export(song, to: outStereo, options: ExportOptions(
            includedStemIDs: [trk9.id, trk10.id],
            trackLabels: [trk9.id: "Overheads"],
            stereoPairs: [9],
            includeMasters: false
        ))
        XCTAssertEqual(stereoRes.stemFiles, ["STEREO_PAIR_TRK09-10_Overheads.WAV"])
        XCTAssertEqual(stereoRes.masterFiles, [])

        let stereoPath = stereoRes.folder.appendingPathComponent("STEREO_PAIR_TRK09-10_Overheads.WAV").path
        let file = try ReadOnlyFile(path: stereoPath)
        let info = try Wav.info(of: file)
        XCTAssertEqual(info.channels, 2)
        XCTAssertEqual(info.sampleRate, 48_000)
        XCTAssertEqual(info.bitsPerSample, 24)
        XCTAssertEqual(info.frames, 5_480)

        let raw = try file.bytes(at: info.dataOffset, count: Int(info.dataBytes))
        for i in 0..<Int(info.frames) {
            let o = 6 * i
            let l = Int32(raw[o]) | (Int32(raw[o + 1]) << 8) | (Int32(Int8(bitPattern: raw[o + 2])) << 16)
            let r = Int32(raw[o + 3]) | (Int32(raw[o + 4]) << 8) | (Int32(Int8(bitPattern: raw[o + 5])) << 16)
            XCTAssertEqual(l, leftMono[i], "left channel mismatch at frame \(i)")
            let expectedR = i < rightMono.count ? rightMono[i] : 0
            XCTAssertEqual(r, expectedR, "right channel mismatch at frame \(i)")
        }
    }
}
