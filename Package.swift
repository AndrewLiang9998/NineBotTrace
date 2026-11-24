// swift-tools-version: 5.9
import PackageDescription
let package=Package(name:"NineBotTraceCore",platforms:[.macOS(.v13),.iOS(.v17)],
    products:[.library(name:"TraceCore",targets:["TraceCore"])],
    targets:[.target(name:"TraceCore",path:"Core"),
             .testTarget(name:"TraceCoreTests",dependencies:["TraceCore"],path:"Tests")])
