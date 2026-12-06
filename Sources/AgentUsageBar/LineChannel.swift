// SPDX-License-Identifier: MIT

import Darwin
import Foundation

final class LineChannel {
    private static let maxOutputBytes = 4 << 20

    private let process: Process
    private let input: Pipe
    private let output: Pipe
    private var pid: Int32 = 0
    private let deadline: DispatchTime

    private let stateLock = NSLock()
    private let closeLock = NSLock()
    private let signal = DispatchSemaphore(value: 0)

    private var buffer = Data()
    private var totalRead = 0
    private var finished = false
    private var closed = false

    init?(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval) {
        let process = Process()
        let input = Pipe()
        let output = Pipe()

        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            return nil
        }

        self.deadline = timeout.isFinite ? (.now() + max(0, timeout)) : .distantFuture
        self.process = process
        self.input = input
        self.output = output

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else {
                handle.readabilityHandler = nil
                return
            }
            self.consume(chunk, from: handle)
        }

        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            try? input.fileHandleForWriting.close()
            self.pid = 0
            self.closed = true
            return nil
        }

        let pid = process.processIdentifier
        self.pid = pid
        ActiveChildProcesses.register(pid)
        process.terminationHandler = { _ in
            ActiveChildProcesses.unregister(pid)
        }
    }

    deinit {
        close()
    }

    private func consume(_ chunk: Data, from handle: FileHandle) {
        stateLock.lock()
        if finished {
            stateLock.unlock()
            handle.readabilityHandler = nil
            return
        }
        if chunk.isEmpty {
            finished = true
            stateLock.unlock()
            handle.readabilityHandler = nil
            signal.signal()
            return
        }
        totalRead += chunk.count
        if totalRead > LineChannel.maxOutputBytes {
            finished = true
            buffer.removeAll(keepingCapacity: false)
            stateLock.unlock()
            handle.readabilityHandler = nil
            signal.signal()
            return
        }
        buffer.append(chunk)
        stateLock.unlock()
        signal.signal()
    }

    func send(_ message: [String: Any]) -> Bool {
        guard DispatchTime.now() < deadline else { return false }

        closeLock.lock()
        let isClosed = closed
        closeLock.unlock()
        guard !isClosed else { return false }

        guard JSONSerialization.isValidJSONObject(message),
              var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])
        else {
            return false
        }
        data.append(0x0A)

        do {
            try input.fileHandleForWriting.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    func next() -> [String: Any]? {
        while true {
            guard DispatchTime.now() < deadline else { return nil }
            stateLock.lock()
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                stateLock.unlock()

                if line.isEmpty { continue }
                if let object = (try? JSONSerialization.jsonObject(with: line, options: [])) as? [String: Any] {
                    return object
                }
                continue
            }
            let done = finished
            stateLock.unlock()

            if done { return nil }
            if signal.wait(timeout: deadline) == .timedOut {
                return nil
            }
        }
    }

    func close() {
        closeLock.lock()
        if closed {
            closeLock.unlock()
            return
        }
        closed = true
        closeLock.unlock()

        output.fileHandleForReading.readabilityHandler = nil

        stateLock.lock()
        finished = true
        stateLock.unlock()
        signal.signal()

        try? input.fileHandleForWriting.close()

        let child = self.process
        let childPid = self.pid
        guard child.isRunning else {
            ActiveChildProcesses.unregister(childPid)
            return
        }

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
            guard child.isRunning else {
                ActiveChildProcesses.unregister(childPid)
                return
            }
            child.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.75) {
                if child.isRunning {
                    _ = kill(childPid, SIGKILL)
                }
                ActiveChildProcesses.unregister(childPid)
            }
        }
    }
}

func runBlocking<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            continuation.resume(returning: work())
        }
    }
}
