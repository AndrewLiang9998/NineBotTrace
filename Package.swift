// swift-tools-version: 5.9
import PackageDescription
let package=Package(name:"NineBotTraceCore",platforms:[.macOS(.v13),.iOS(.v17)],
    products:[.library(name:"TraceCore",targets:["TraceCore"])],
    targets:[.target(name:"ArchiveReader",path:"ArchiveReader",publicHeadersPath:"include",linkerSettings:[.linkedLibrary("z")]),
             .target(name:"TraceCore",dependencies:["ArchiveReader"],path:"Core"),
             .testTarget(name:"TraceCoreTests",dependencies:["TraceCore"],path:"Tests")])
