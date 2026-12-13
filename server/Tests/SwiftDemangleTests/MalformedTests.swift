import Testing

@testable import SwiftDemangle

private enum Want {
  case malformed, printsTooLong
  case anyAnswer
}

// Inputs from getsentry/symbolic's symbolic-demangle/src/lib.rs at b4571fb, and a hang a fuzzer found ("$STf0p").
@Test func malformedNames() async {
  let cases: [(name: String, want: Want)] = [
    // mangled before Swift 4, which does not demangle
    ("_TtSi", .malformed),
    ("_TFC3foo3bar3bazfT_T_", .malformed),
    ("$sRvs", .malformed),
    ("$sSS1-fMb_", .malformed),
    ("$syxD4oE0F", .malformed),
    ("$syTB3TJdSpSrQri", .malformed),
    ("$sly_Is", .malformed),
    ("$ssSVRVsLcSQQrSQF", .malformed),
    ("$ss$MXYTJdSpSrQri", .malformed),
    ("$sSS8SS9SP__PSS8SrQriSP__RPTJdSpSrQri", .malformed),
    ("$sSSSu1%RcTJdSpSrQri", .malformed),
    ("$s1E2sACST7EmlrQriRtTJdSpSrQri", .malformed),
    ("$STf0p", .malformed),
    ("$STf2spp", .anyAnswer),
    ("_$sTJSdSpSSSrSPS144z", .anyAnswer),
    (
      "$sSiSgSDyAAAAGSDyABABGSDyACACGSDyADADGSDyAEAEGSDyAFAFGSDyAGAGGSDyAHAHGSDyAIAIGSDyAJAJGSDyAKAKGSDyALALGSDyAMAMGSDyANANGSDyAOAOGSDyAPAPGSDyAQAQGSDyARARGSDyASASGSDyATATGSDyAUAUGSDyAVAVGSDyAWAWGSDyAXAXGSDyAYAYGSDyAZAZGSDyAZAZGSDyA0_A0_GSDyA1_A1_GSDyA2_A2_G",
      .printsTooLong
    ),
    (
      "$s4main" + String(repeating: "1AV", count: 1000) + "y" + String(repeating: "_", count: 999)
        + "G", .anyAnswer
    ),
  ]
  for c in cases {
    for options in [DemangleOptions(), .simplifiedUI] {
      let name = String(c.name.prefix(80))
      guard let answer = await demangleWithin(c.name, options) else {
        Issue.record("\(name): no answer within a second")
        continue
      }
      switch (c.want, answer) {
      case (.anyAnswer, _), (.malformed, .failure(.malformed)),
        (.printsTooLong, .failure(.printsTooLong)):
        break
      default:
        Issue.record("\(name): \(answer), want \(c.want)")
      }
    }
  }
}

@Test func everySeedIsAnsweredWithinASecond() async throws {
  for m in try readManglings("manglings.txt") {
    for options in [DemangleOptions(), .simplifiedUI] {
      #expect(
        await demangleWithin(m.input, options) != nil,
        "\(m.input.prefix(80)): no answer within a second")
    }
  }
}
