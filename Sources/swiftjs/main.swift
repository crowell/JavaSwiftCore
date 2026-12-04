import Foundation
import Interpreter

func runScript(_ realm: JavaScriptRealm) throws -> ScriptResult {
    var args = Array(CommandLine.arguments.dropFirst())
    var afterJobs: String?
    if args.first == "--after-jobs" {
        guard args.count >= 2 else { throw CLIError.usage }
        afterJobs = args[1]
        args.removeFirst(2)
    }
    func run(_ source: String) throws -> ScriptResult {
        let result = try realm.evaluate(source)
        guard result.kind == "return", let afterJobs else { return result }
        try realm.drainJobs()
        return try realm.evaluate(afterJobs)
    }
    if args.count == 2 && args[0] == "-e" { return try run(args[1]) }
    guard args.count <= 1 else { throw CLIError.usage }
    let handle: FileHandle
    if let file = args.first, file != "-" {
        handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
    } else {
        handle = .standardInput
    }
    defer {
        if handle !== FileHandle.standardInput { try? handle.close() }
    }
    var bytes = Data()
    while bytes.count <= maximumScriptBytes {
        let chunkSize = min(65_536, maximumScriptBytes + 1 - bytes.count)
        guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
        bytes.append(chunk)
    }
    guard bytes.count <= maximumScriptBytes else { return .sourceTooLarge }
    guard let text = String(data: bytes, encoding: .utf8) else { throw CLIError.invalidUTF8 }
    return try run(text)
}

enum CLIError: String, Error, CustomStringConvertible {
    case usage = "usage: swiftjs [--after-jobs EXPRESSION] [-e SOURCE | FILE | -]"
    case invalidUTF8 = "input must be UTF-8"
    var description: String { rawValue }
}

JavaScriptRealm.runOnCommandLine { realm in
    do {
        if CommandLine.arguments.dropFirst().elementsEqual(["--help"]) {
            print(CLIError.usage.description)
            exit(0)
        }
        let result = try runScript(realm)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(result)
        print(String(decoding: bytes, as: UTF8.self))
        if result.kind == "unsupported" || result.kind == "limit" { exit(2) }
    } catch {
        FileHandle.standardError.write(Data("swiftjs: \(error)\n".utf8))
        exit(1)
    }
}
