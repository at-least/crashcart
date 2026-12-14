#if os(macOS)
  import OneGate

  /// The Swift SDK's part, on the mini (MetricKit): the root package an app takes the SDK by, then the SDK's tests. Its
  /// layout is `serverPart`'s to check.
  let swiftSDKPart = Part("swift-sdk") { (steps) throws(PartStopped) in
    try steps.check("root-build") { try run(["swift", "build"]) }
    try steps.check("build") {
      try run(["swift", "build", "--package-path", "sdk/swift", "--build-tests"])
    }
    try steps.step("unit", reads: ["sdk/swift"]) {
      // its one test target, built by SwiftPM's default build, which swiftTests counts
      let counts = try swiftTests(package: "sdk/swift")
      let (end, output) = try attempt(["swift", "test", "--skip-build"], in: "sdk/swift")
      try refuseSwiftTestsOtherThan(counts, end: end, output: output)
    }
  }
#endif
