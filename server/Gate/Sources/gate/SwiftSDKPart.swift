#if os(macOS)
  import GateRun

  /// The Swift SDK's part, on the mini (MetricKit): the root package an app takes the SDK by, then the SDK's tests. Its
  /// layout is `serverPart`'s to check.
  let swiftSDKPart = Part("swift-sdk", holds: "the root package and the SDK's tests") { steps in
    try run(["swift", "build"])
    try run(["swift", "build", "--package-path", "sdk/swift", "--build-tests"])
    try steps.step("unit", reads: ["sdk/swift"]) {
      try run(["swift", "test", "--package-path", "sdk/swift", "--skip-build"])
    }
  }
#endif
