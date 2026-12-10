import AVFoundation
import Foundation
import DP32Core

/// Read-only audio preview player for auditioning a song's stereo master WAV.
final class AudioPreview: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var currentPath: String?
    @Published private(set) var currentTitle: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var errorMessage: String?

    private var player: AVAudioPlayer?
    private var timer: Timer?

    func isLoaded(path: String) -> Bool {
        currentPath == path
    }

    func toggle(path: String, title: String) {
        if currentPath == path, let player = player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
                stopTimer()
            } else {
                if player.currentTime >= player.duration - 0.05 {
                    player.currentTime = 0
                }
                if player.play() {
                    isPlaying = true
                    startTimer()
                }
            }
            return
        }
        play(path: path, title: title)
    }

    func play(path: String, title: String) {
        stop()
        // Never follow symlinks on a card or song folder.
        guard entryKind(path) == .file else {
            errorMessage = "Preview file is not a regular file."
            return
        }
        do {
            let newPlayer = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
            newPlayer.delegate = self
            newPlayer.prepareToPlay()
            player = newPlayer
            currentPath = path
            currentTitle = title
            duration = newPlayer.duration
            currentTime = 0
            errorMessage = nil
            if newPlayer.play() {
                isPlaying = true
                startTimer()
            }
        } catch {
            errorMessage = "Could not play preview: \(error.localizedDescription)"
        }
    }

    func seek(to time: TimeInterval) {
        guard let player = player else { return }
        let clamped = max(0, min(time, player.duration))
        player.currentTime = clamped
        currentTime = clamped
    }

    func stop() {
        stopTimer()
        player?.stop()
        player = nil
        isPlaying = false
        currentPath = nil
        currentTitle = nil
        currentTime = 0
        duration = 0
        errorMessage = nil
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.stopTimer()
            self.isPlaying = false
            self.currentTime = 0
        }
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, let player = self.player else { return }
            self.currentTime = player.currentTime
            self.isPlaying = player.isPlaying
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    deinit {
        stopTimer()
        player?.stop()
    }
}
