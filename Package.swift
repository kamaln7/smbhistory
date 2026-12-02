// swift-tools-version: 6.0
import PackageDescription

// The libraries, the developer's probe and the tests. The app and its Finder extension are the targets of
// SMBHistory.xcodeproj, which uses this package.
let package = Package(
    name: "SMBHistory",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "SMBHistoryCore", targets: ["SMBHistoryCore"]),
        .library(name: "LetsMove", targets: ["LetsMove"]),
    ],
    targets: [
        // libsmb2 (LGPL-2.1, a git submodule) with a small blocking shim; NTLMSSP only, CommonCrypto for AES.
        .target(
            name: "CSMB2",
            exclude: [
                "CMakeLists.txt", "Makefile.am", "Makefile.AMIGA", "Makefile.AMIGA_AROS", "Makefile.AMIGA_OS3", "Makefile.PS3_PPU", "libsmb2.syms", "sources.cmake", "dreamcast", "ps2",
            ].map { "libsmb2/lib/" + $0 },
            sources: ["shim.c", "libsmb2/lib"],
            cSettings: [
                .define("HAVE_CONFIG_H"),
                .define("_U_", to: "__attribute__((unused))"),
                .headerSearchPath("config"),
                .headerSearchPath("libsmb2/include"),
                .headerSearchPath("libsmb2/include/smb2"),
                .headerSearchPath("libsmb2/lib"),
                .unsafeFlags(["-w"]),
            ]),
        .target(name: "SMBHistoryCore", dependencies: ["CSMB2"]),
        // LetsMove 1.25 (public domain, github.com/potionfactory/LetsMove), unchanged: offers to move the app
        // into an Applications folder on first launch. It is written without ARC.
        .target(name: "LetsMove", cSettings: [.unsafeFlags(["-fno-objc-arc", "-w"])]),
        // A developer's live check of the backend; see scripts/probe.sh.
        .executableTarget(name: "SMBHistoryProbe", dependencies: ["SMBHistoryCore"]),
        .testTarget(name: "SMBHistoryCoreTests", dependencies: ["SMBHistoryCore"]),
    ],
    swiftLanguageModes: [.v5]
)
