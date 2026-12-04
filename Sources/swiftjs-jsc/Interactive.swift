import Foundation
import Interpreter

func writeInteractiveOutput(_ text: String) {
    FileHandle.standardOutput.write(Data(text.utf8))
}

private enum InteractiveInput {
    case line(String), end, tooLong
}

private func readInteractiveLine(maximumBytes: Int) -> InteractiveInput {
    var bytes: [UInt8] = []
    var tooLong = false
    while true {
        let byte = getchar()
        if byte < 0, bytes.isEmpty, !tooLong { return .end }
        if byte < 0 || byte == 10 || byte == 13 {
            return tooLong || maximumBytes < 0 ? .tooLong : .line(String(decoding: bytes, as: UTF8.self))
        }
        if bytes.count < maximumBytes { bytes.append(UInt8(byte)) }
        else { tooLong = true }
    }
}

func runInteractive(_ realm: JavaScriptRealm) throws {
    let showPrompts = isatty(STDIN_FILENO) != 0
    let origin = URL(fileURLWithPath: "./interpreter").standardized.absoluteString
    var source = ""
    func outputLine(_ text: String) { writeInteractiveOutput(text + "\n") }
    while true {
        if showPrompts { writeInteractiveOutput(source.isEmpty ? ">>> " : "... ") }
        let remaining = maximumShellScriptBytes - source.utf8.count - 1
        switch readInteractiveLine(maximumBytes: remaining) {
        case .line(let line):
            source += line + "\n"
            if try realm.runInteractiveScript(source, origin: origin, allowContinuation: !line.isEmpty, output: outputLine) {
                source = ""
            }
        case .end:
            _ = try realm.runInteractiveScript(source, origin: origin, allowContinuation: false, atEOF: true, output: outputLine)
            writeInteractiveOutput("\n")
            return
        case .tooLong:
            outputLine("Exception: SwiftHarness: limit: source exceeds \(maximumShellScriptBytes / 1024) KiB")
            source = ""
        }
    }
}
