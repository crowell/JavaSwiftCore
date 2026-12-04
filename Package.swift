// swift-tools-version: 6.2
import PackageDescription

let checked: [SwiftSetting] = [.strictMemorySafety(), .treatAllWarnings(as: .error)]

let package = Package(
    name: "JavaSwiftCore",
    platforms: [.macOS(.v11)],
    products: [
        .library(name: "Interpreter", targets: ["Interpreter"]),
        .library(name: "JavaSwiftCoreWebKit", type: .static, targets: ["Interpreter"]),
        .executable(name: "swiftjs", targets: ["swiftjs"]),
        .executable(name: "swiftjs-jsc", targets: ["swiftjs-jsc"]),
    ],
    targets: [
        .target(name: "Interpreter", swiftSettings: checked),
        .executableTarget(name: "swiftjs", dependencies: ["Interpreter"], swiftSettings: checked),
        .executableTarget(name: "swiftjs-jsc", dependencies: ["Interpreter"], swiftSettings: checked),
        .testTarget(name: "InterpreterTests", dependencies: ["Interpreter"], swiftSettings: checked),
    ]
)
