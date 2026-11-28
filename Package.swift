// swift-tools-version: 5.9
import PackageDescription
// The iPhone app still uses the system CryptoKit framework. Linux gets Apple's
// matching open-source API so the actual local retention/hash tests also run there.
#if os(Linux)
let cryptoPackages: [Package.Dependency] = [.package(url: "https://github.com/apple/swift-crypto.git", exact: "5.2.0")]
let cryptoTargets: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto")]
#else
let cryptoPackages: [Package.Dependency] = []
let cryptoTargets: [Target.Dependency] = []
#endif
let package=Package(name:"NineBotTraceCore",platforms:[.macOS(.v13),.iOS(.v17)],
    products:[.library(name:"TraceCore",targets:["TraceCore"])],
    dependencies:cryptoPackages,
    targets:[.target(name:"ArchiveReader",path:"ArchiveReader",publicHeadersPath:"include",linkerSettings:[.linkedLibrary("z")]),
             .target(name:"TraceCore",dependencies:["ArchiveReader"] + cryptoTargets,path:"Core"),
             .testTarget(name:"TraceCoreTests",dependencies:["TraceCore"] + cryptoTargets,path:"Tests")])
