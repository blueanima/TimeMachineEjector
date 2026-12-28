//
//  Command.swift
//  TimeMachineEjector
//

import Foundation
import os

struct CommandResult {
    let exitStatus: Int32
    let output: Data
    let errorOutput: String

    var isSuccess: Bool { exitStatus == 0 }
}

/// テストで実機のディスクに触らないよう、コマンドの実行を差し替えられるようにする。
protocol CommandRunning: Sendable {
    func run(executable: String, arguments: [String], stdin: Data?) async -> CommandResult?
}

extension CommandRunning {
    func tmutil(_ arguments: String...) async -> CommandResult? {
        await run(executable: "/usr/bin/tmutil", arguments: arguments, stdin: nil)
    }

    func diskutil(_ arguments: String..., stdin: Data? = nil) async -> CommandResult? {
        await run(executable: "/usr/sbin/diskutil", arguments: arguments, stdin: stdin)
    }
}

struct CommandRunner: CommandRunning {
    /// Process の終了待ちでメインスレッドを止めないよう、専用のキューで実行して結果だけを返す。
    /// `stdin` は出力を読む前に書き切るので、パイプの容量（64 KB）に収まるパスワードのような短いデータだけを渡す。
    func run(executable: String, arguments: [String], stdin: Data?) async -> CommandResult? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                let outputPipe = Pipe()
                let errorPipe = Pipe()
                process.standardOutput = outputPipe
                process.standardError = errorPipe
                let inputPipe = stdin.map { _ in Pipe() }
                if let inputPipe {
                    process.standardInput = inputPipe
                }
                do {
                    try process.run()
                } catch {
                    Logger.app.error("Failed to run \(executable, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    continuation.resume(returning: nil)
                    return
                }
                if let stdin, let inputPipe {
                    write(stdin, to: inputPipe.fileHandleForWriting, executable: executable)
                }
                let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
                let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let result = CommandResult(
                    exitStatus: process.terminationStatus,
                    output: outputData,
                    errorOutput: String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                )
                continuation.resume(returning: result)
            }
        }
    }

    private func write(_ data: Data, to handle: FileHandle, executable: String) {
        // コマンドが読む前に終了していると、書き込みの SIGPIPE でこのアプリごと落ちるので、エラーとして受け取る
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            Logger.app.error("Failed to write stdin for \(executable, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension Logger {
    static let app = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.wata.TimeMachineEjector", category: "app")
}
