# DP32Export — notes for coding agents

Read-only stem export for Tascam DP-32SD songs: a SwiftUI app and a CLI over one
library, `DP32Core`. Format, fade arithmetic and open questions: `docs/FORMAT.md`.

## Rules

- **Never write to a card.** Source files are opened `O_RDONLY | O_NOFOLLOW`
  (`ReadOnlyFile`); outputs are created `O_EXCL` (`NewFile`) in a new folder.
  `Exporter.checkDestination` refuses a destination on a card, inside the song,
  or containing it. Keep all of that.
- **Refuse rather than guess.** `EditList.parse` and `Song.plan` throw `Refusal`
  with a plain-English reason on anything unexpected. Do not loosen a refusal
  without bytes from a real song that justify it, and add a test when you do.
- **Stream.** The renderer works in 64k-frame passes; never hold a whole stem.
- `Sources/DP32Core` has no SwiftUI or AppKit imports.
- Stem names: `{song}_TRK01.WAV`; `_V1`, `_V2` … only when a track has audio on
  more than one virtual track.

## Commands

```sh
swift test                                  # 34 tests, must stay green
sh scripts/build-and-open.sh                # local app, ad-hoc signed, opens it
sh scripts/package.sh --universal           # DMG + zip in build/
sh scripts/compare-hardware.sh <folder>     # vs the unit's own Audio Depot export
python3 tools/reference.py survey <MUSIC>   # Python cross-check of every song
```

`compare-hardware.sh` needs a song folder with the unit's `{song}_TRKnn.WAV`
export beside it. The reference song `20251102_0002` (9 tracks, 24/48) gives
7 one-LSB differences in 48,190,400 samples; track 1 byte-identical. Any change
to `Fade.swift` or `Renderer.swift` must not make that worse.

## Release

Pushing a `v*` tag, or running the Release workflow by hand with a version,
builds a universal DMG on GitHub Actions and publishes it. The workflows use
`macos-15-intel` because GitHub's arm64 macOS runners were not picking up jobs.
The app is ad-hoc signed, not notarized.

## Open questions (see docs/FORMAT.md)

Which virtual track the unit has assigned (`song.sys` is unmapped); exact
rounding of the last 7 samples; gaps, punch-ins, clones, undo and 16-bit songs
have never been compared with a hardware export.
