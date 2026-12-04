import Foundation

// Test-only shell front end. Link the same interpreter sources as the release CLI.
// Preserve script boundaries and refuse unsupported modes instead of emulating them.
func fail(_ reason: String) -> Never {
    print("Exception: SwiftHarness: \(reason)")
    exit(3)
}

struct Input {
    let contents: String
    let strict: Bool
    let inline: Bool
    let module: Bool
}

func run() throws {
    var args = CommandLine.arguments.dropFirst().makeIterator()
    var inputs: [Input] = []
    var expected: String?
    var mode: String?
    var module = false
    let common = Set(["--useJIT=false", "--useFTLJIT=false", "--validateOptions=true",
                      "--useDollarVM=true", "--validateExceptionChecks=true",
                      "--useFunctionDotArguments=true", "--maxPerThreadStackUsage=1572864"])
    while let arg = args.next() {
        if arg == "--" { break }
        if common.contains(arg) { continue }
        if arg.hasPrefix("--exception=") { expected = String(arg.dropFirst(12)); continue }
        if arg == "-m" { module = true; continue }
        if arg == "-e" || arg == "-f" {
            guard let contents = args.next() else { fail("missing input") }
            inputs.append(Input(contents: contents, strict: false, inline: arg == "-e", module: module))
        } else if arg.hasPrefix("--strict-file=") || arg.hasPrefix("--module-file=") {
            let contents = String(arg.dropFirst(arg.prefix(while: { $0 != "=" }).count + 1))
            inputs.append(Input(contents: contents, strict: arg.hasPrefix("--strict"), inline: false,
                                module: module || arg.hasPrefix("--module")))
        } else if arg.hasPrefix("-") {
            mode = mode ?? arg
        } else {
            inputs.append(Input(contents: arg, strict: false, inline: false, module: module))
        }
    }
    if inputs.isEmpty { fail("no script") }
    for (index, input) in inputs.enumerated() {
        if input.module { fail("module execution unavailable") }
        if index > 0 { fail("shared multi-script realm unavailable") }
        let source: String
        if input.inline {
            source = input.contents
        } else {
            let url = URL(fileURLWithPath: input.contents)
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: maximumScriptBytes + 1) ?? Data()
            guard data.count <= maximumScriptBytes else { fail("source limit") }
            guard let text = String(data: data, encoding: .utf8) else { fail("non-UTF8 source") }
            source = text
        }
        let result = try evaluate((input.strict ? "\"use strict\";\n" : "") + source)
        let part = index == inputs.count - 1 ? "test" : "prelude"
        switch result.kind {
        case "unsupported", "limit":
            fail("\(part) \(result.kind): \(result.detail ?? "")")
        case "error", "throw":
            if let name = result.name, name == expected, part == "test", mode == nil { return }
            if let name = result.name { print("Exception: \(name): \(part) threw") }
            else { print("Exception: ThrownValue: \(part) threw") }
            exit(3)
        case "return": break
        default: fail("unexpected engine result")
        }
    }
    if let expected { fail("missing expected \(expected)") }
    if let mode { fail("unsupported shell option \(mode)") }
}

do { try run() } catch { fail("shell I/O or interpreter failure: \(error)") }
