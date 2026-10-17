import Foundation

enum SpotifastPlaybackError: LocalizedError {
    case notInstalled
    case timedOut
    case commandFailed(Int32)
    case malformedResponse(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "未找到 Spotifast.app。"
        case .timedOut:
            return "读取 Spotifast 播放状态超时。"
        case let .commandFailed(status):
            return "Spotifast 没有返回播放状态（退出码 \(status)）。"
        case let .malformedResponse(text):
            return "Spotifast 播放状态格式无效: \(text)"
        }
    }
}

/// Reads what spotifast is playing through its own command-line client,
/// `Spotifast now-playing --raw`. spotifast documents the command as the
/// supported way for other apps to read playback, so its local socket is
/// never opened directly.
struct SpotifastPlaybackClient: Sendable {
    static let executablePathOverrideKey = "LYRICISLAND_SPOTIFAST_PATH"
    private static let timeoutSeconds: TimeInterval = 2
    /// Used when spotifast reports no length for a track.
    private static let unknownDurationMs = 24 * 60 * 60 * 1_000

    /// The track spotifast is playing or has paused, or `nil` when it has none.
    /// Throws when spotifast is not installed, not running, or does not answer.
    func currentPlayback() async throws -> PlaybackSnapshot? {
        guard let executablePath = Self.resolveExecutablePath() else {
            throw SpotifastPlaybackError.notInstalled
        }
        let output = try await Task.detached(priority: .utility) {
            try SpotifastPlaybackClient.runNowPlaying(
                executablePath: executablePath,
                timeout: SpotifastPlaybackClient.timeoutSeconds
            )
        }.value
        return try Self.parse(output)
    }

    /// Parses one `now-playing --raw` line:
    /// state, title, artists, album, position_ms, duration_ms, volume,
    /// shuffle, repeat, art_url, saved, device.
    static func parse(_ output: String) throws -> PlaybackSnapshot? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "stopped" {
            return nil
        }
        let fields = text.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 6,
              fields[0] == "playing" || fields[0] == "paused",
              let positionMs = Int(fields[4]),
              let durationMs = Int(fields[5])
        else {
            throw SpotifastPlaybackError.malformedResponse(text)
        }

        let title = fields[1]
        let artists = fields[2]
        let artworkURL: String? = fields.count > 9 && !fields[9].isEmpty ? fields[9] : nil
        let track = TrackInfo(
            // The snapshot carries no Spotify URI, so identify the track by its
            // title, artists and length. Lyric lookup uses those fields anyway.
            id: "spotifast:\(title)|\(artists)|\(durationMs)",
            title: title,
            artists: artists,
            album: fields[3],
            durationMs: durationMs > 0 ? durationMs : Self.unknownDurationMs,
            artworkURL: artworkURL
        )
        return PlaybackSnapshot(
            track: track,
            progressMs: max(0, positionMs),
            isPlaying: fields[0] == "playing"
        )
    }

    /// The first existing spotifast executable: the environment override, then
    /// the standard install locations.
    static func resolveExecutablePath() -> String? {
        let fileManager = FileManager.default
        var candidates: [String] = []
        if let override = ProcessInfo.processInfo.environment[executablePathOverrideKey], !override.isEmpty {
            candidates.append(override)
        }
        candidates.append("/Applications/Spotifast.app/Contents/MacOS/Spotifast")
        candidates.append(
            fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/Spotifast.app/Contents/MacOS/Spotifast")
                .path
        )
        return candidates.first { fileManager.isExecutableFile(atPath: $0) }
    }

    /// Blocking. Callers run it off the main actor.
    private static func runNowPlaying(executablePath: String, timeout: TimeInterval) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ["now-playing", "--raw"]
        let standardOutput = Pipe()
        process.standardOutput = standardOutput
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Close our copy of the write end so the read ends when the command exits.
        _ = try? standardOutput.fileHandleForWriting.close()

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() >= deadline {
                process.terminate()
                process.waitUntilExit()
                throw SpotifastPlaybackError.timedOut
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let data = standardOutput.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else {
            throw SpotifastPlaybackError.commandFailed(process.terminationStatus)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
