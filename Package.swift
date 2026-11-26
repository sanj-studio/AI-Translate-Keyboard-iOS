// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "TranslatorCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "TranslatorCore", targets: ["TranslatorCore"])],
    targets: [
        .target(name: "CPinyinDecoder", path: "ThirdParty/PinyinDecoder", exclude: ["Resources", "NOTICE", "UPSTREAM.json", "PORTING.md", "tools"], sources: ["src"], publicHeadersPath: "include", cxxSettings: [.headerSearchPath("upstream-include")]),
        .target(name: "TranslatorCore", dependencies: ["CPinyinDecoder"], path: "Shared"),
        .testTarget(name: "TranslatorCoreTests", dependencies: ["TranslatorCore"], path: "Tests")
    ],
    cxxLanguageStandard: .cxx17
)
