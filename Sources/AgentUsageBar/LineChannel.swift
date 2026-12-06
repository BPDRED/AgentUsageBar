// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from vorssaint-utils (https://github.com/vorssaint/vorssaint-utils),
// Copyright (C) 2026 Vorssaint. Modifications (C) 2026 the Agent Usage Bar author.

import Darwin
import Foundation

/// A short conversation with a CLI over stdin/stdout, one JSON object per
/// line. Every read shares one deadline, so a stalled tool costs at most
/// `timeout`. Blocking: call from a background queue.
final class LineChannel {
    private static let maxBuffer = 4 << 20

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let deadline: DispatchTime
    private let arrived = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var buffer = Data()
    private var finished = false
    private var closed = false
    private var registeredPid: pid_t = 0

    init?(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval) {
        deadline = .now() + timeout
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        // Keep the tool away from whatever folder we were launched in.
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A tool that exits early makes a write fail instead of killing us.
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { return nil }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            self?.receive(chunk)
        }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        registeredPid = process.processIdentifier
        ActiveChildProcesses.register(registeredPid)
        let pid = registeredPid
        process.terminationHandler = { _ in ActiveChildProcesses.unregister(pid) }
    }

    deinit { close() }

    func send(_ message: [String: Any]) -> Bool {
        guard DispatchTime.now() < deadline, JSONSerialization.isValidJSONObject(message),
              var line = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
        else { return false }
        line.append(0x0A)
        do {
            try input.fileHandleForWriting.write(contentsOf: line)
            return true
        } catch {
            return false
        }
    }

    /// The next JSON object, or nil once the tool ended or time ran out.
    func next() -> [String: Any]? {
        while true {
            guard DispatchTime.now() < deadline else { return nil }
            let (line, ended): (Data?, Bool) = lock.withLock {
                guard let newline = buffer.firstIndex(of: 0x0A) else { return (nil, finished) }
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                return (line, false)
            }
            if let line {
                if let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { return object }
                continue
            }
            if ended { return nil }
            if arrived.wait(timeout: deadline) == .timedOut { return nil }
        }
    }

    /// Closing stdin asks the tool to stop; one that lingers is terminated promptly.
    func close() {
        let shouldClose: Bool = lock.withLock {
            if closed { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        let child = process
        let pid = registeredPid
        guard child.isRunning else {
            ActiveChildProcesses.unregister(pid)
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
            guard child.isRunning else {
                ActiveChildProcesses.unregister(pid)
                return
            }
            child.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.75) {
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                ActiveChildProcesses.unregister(pid)
            }
        }
    }

    private func receive(_ chunk: Data) {
        lock.withLock {
            if chunk.isEmpty || buffer.count + chunk.count > Self.maxBuffer { finished = true } else { buffer.append(chunk) }
        }
        arrived.signal()
    }
}

/// Runs blocking work off the main thread.
func runBlocking<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
    }
}
