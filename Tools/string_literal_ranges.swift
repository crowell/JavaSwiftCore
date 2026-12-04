import Foundation
import SwiftParser
import SwiftSyntax

// The source audit uses the toolchain parser so interpolation expressions remain code.
for (index, path) in CommandLine.arguments.dropFirst().enumerated() {
    let source = try String(contentsOfFile: path, encoding: .utf8)
    let tree = Parser.parse(source: source)
    for token in tree.tokens(viewMode: .sourceAccurate) {
        if case .stringSegment = token.tokenKind {
            print(index, token.positionAfterSkippingLeadingTrivia.utf8Offset,
                  token.endPositionBeforeTrailingTrivia.utf8Offset)
        }
    }
}
