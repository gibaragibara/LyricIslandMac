import Foundation
import Darwin

actor DotnetLyricsServiceClient {
    private static let helperTimeoutSeconds: TimeInterval = 25

    private let executablePath: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(executablePath: String) {
        self.executablePath = executablePath
    }

    func fetchLyrics(
        for track: TrackInfo,
        sources: [LyricsSource],
        searchVariants: [TrackSearchVariant] = [],
        spotifyAccessToken: String?,
        spotifySpDc: String?
    ) async throws -> LyricsPayload {
        let path = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            throw LyricsServiceError.helperPathMissing
        }
        let isManagedAssembly = path.lowercased().hasSuffix(".dll")
        let isAvailable = isManagedAssembly
            ? FileManager.default.fileExists(atPath: path)
            : FileManager.default.isExecutableFile(atPath: path)
        guard isAvailable else {
            throw LyricsServiceError.helperNotExecutable(path)
        }

        let request = LyricsServiceRequest(
            track: track,
            sources: sources,
            spotifyAccessToken: spotifyAccessToken,
            spotifySpDc: spotifySpDc,
            searchVariants: searchVariants.isEmpty ? nil : searchVariants
        )
        let requestData = try encoder.encode(request)

        let process = Process()
        if isManagedAssembly {
            guard let dotnet = Self.resolveDotnetExecutable() else {
                throw LyricsServiceError.failedToLaunch("未找到 dotnet 可执行文件，请安装 .NET SDK 或改用已发布的 helper 可执行文件。")
            }
            process.executableURL = URL(fileURLWithPath: dotnet)
            process.arguments = [path]
        } else {
            process.executableURL = URL(fileURLWithPath: path)
        }
        process.environment = Self.mergedDotnetEnvironment()

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdoutBuffer = ProcessOutputBuffer()
        let stderrBuffer = ProcessOutputBuffer()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            stdoutBuffer.append(chunk)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            stderrBuffer.append(chunk)
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw LyricsServiceError.failedToLaunch(error.localizedDescription)
        }
        defer {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            if process.isRunning {
                Self.terminateProcess(process)
            }
        }

        if var payload = String(data: requestData, encoding: .utf8) {
            payload.append("\n")
            stdinPipe.fileHandleForWriting.write(Data(payload.utf8))
        } else {
            throw LyricsServiceError.invalidResponse("请求体编码为 UTF-8 失败。")
        }
        stdinPipe.fileHandleForWriting.closeFile()

        try await waitForExit(process, timeout: Self.helperTimeoutSeconds)

        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        stdoutBuffer.append(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
        stderrBuffer.append(stderrPipe.fileHandleForReading.readDataToEndOfFile())
        let outData = stdoutBuffer.snapshot()
        let errData = stderrBuffer.snapshot()
        let stderrText = String(data: errData, encoding: .utf8) ?? ""

        guard process.terminationStatus == 0 else {
            throw LyricsServiceError.badExit(status: process.terminationStatus, stderr: stderrText)
        }

        guard let response = try? decoder.decode(LyricsServiceResponse.self, from: outData) else {
            let raw = String(data: outData, encoding: .utf8) ?? "<empty>"
            throw LyricsServiceError.invalidResponse(raw)
        }

        if let message = response.error, !message.isEmpty {
            throw LyricsServiceError.remoteError(message)
        }
        guard let payload = response.payload else {
            throw LyricsServiceError.invalidResponse("歌词服务返回中缺少 payload。")
        }
        return payload
    }

    nonisolated static var resolveDotnetExecutableForTesting: String? { resolveDotnetExecutable() }

    nonisolated static func resolveDotnetExecutable() -> String? {
        let fileManager = FileManager.default
        var candidates: [String] = []

        if let root = ProcessInfo.processInfo.environment["DOTNET_ROOT"], !root.isEmpty {
            candidates.append((root as NSString).appendingPathComponent("dotnet"))
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for directory in pathEnv.split(separator: ":") {
                candidates.append("\(directory)/dotnet")
            }
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/dotnet",
            "/usr/local/bin/dotnet",
            "/usr/local/share/dotnet/dotnet",
            "/opt/homebrew/opt/dotnet/libexec/dotnet",
        ])

        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted {
            if fileManager.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    nonisolated static func mergedDotnetEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if env["DOTNET_ROOT"] == nil {
            let roots = [
                "/opt/homebrew/opt/dotnet/libexec",
                "/usr/local/share/dotnet",
                "/opt/homebrew/Cellar/dotnet",
            ]
            if let root = roots.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                env["DOTNET_ROOT"] = root
            }
        }
        if env["DOTNET_ROOT_ARM64"] == nil, let root = env["DOTNET_ROOT"] {
            env["DOTNET_ROOT_ARM64"] = root
        }
        return env
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) async throws {
        enum WaitResult {
            case exited
            case timedOut
        }

        let state = ProcessWaitState()
        let result = await withTaskCancellationHandler(operation: {
            await withTaskGroup(of: WaitResult.self) { group -> WaitResult in
                group.addTask {
                    process.waitUntilExit()
                    return state.didTimeOut ? .timedOut : .exited
                }

                group.addTask {
                    let duration = UInt64(max(timeout, 1) * 1_000_000_000)
                    do {
                        try await Task.sleep(nanoseconds: duration)
                    } catch {
                        Self.terminateProcess(process)
                        return .exited
                    }
                    state.markTimedOut()
                    Self.terminateProcess(process)
                    return .timedOut
                }

                let firstResult = await group.next() ?? .exited
                group.cancelAll()
                return state.didTimeOut ? .timedOut : firstResult
            }
        }, onCancel: {
            if process.isRunning {
                process.terminate()
            }
        })

        if case .timedOut = result {
            throw LyricsServiceError.timedOut(timeout)
        }
        try Task.checkCancellation()
    }

    private nonisolated static func terminateProcess(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()

        let deadline = Date().addingTimeInterval(1)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }
}

private final class ProcessWaitState: @unchecked Sendable {
    private let lock = NSLock()
    private var timedOut = false

    var didTimeOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOut
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        lock.unlock()
    }
}

private final class ProcessOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
