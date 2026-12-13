// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

public struct DemangleOptions: Sendable {
  var synthesizeSugarOnTypes = false
  var displayExtensionContexts = true
  var displayUnmangledSuffix = true
  var displayModuleNames = true
  var displayGenericSpecializations = true
  var displayProtocolConformances = true
  var displayWhereClauses = true
  var displayEntityTypes = true
  var displayLocalNameContexts = true
  var shortenPartialApply = false
  var shortenThunk = false
  var shortenValueWitness = false
  var showPrivateDiscriminators = true
  var showFunctionArgumentTypes = true
  var displayStdlibModule = true
  var displayObjCModule = true
  var showAsyncResumePartial = true
  var showClosureSignature = true

  init() {}

  /// swift-demangle's `--simplified` form.
  public static var simplifiedUI: DemangleOptions {
    var options = DemangleOptions()
    options.synthesizeSugarOnTypes = true
    options.displayExtensionContexts = false
    options.displayUnmangledSuffix = false
    options.displayModuleNames = false
    options.displayGenericSpecializations = false
    options.displayProtocolConformances = false
    options.displayWhereClauses = false
    options.displayEntityTypes = false
    options.shortenPartialApply = true
    options.shortenThunk = true
    options.shortenValueWitness = true
    options.showPrivateDiscriminators = false
    options.showFunctionArgumentTypes = false
    options.showAsyncResumePartial = false
    return options
  }
}

func genericParameterName(depth: UInt64, index: UInt64) -> String {
  var name: [UInt8] = []
  var index = index
  repeat {
    name.append(UInt8(ascii: "A") + UInt8(index % 26))
    index /= 26
  } while index != 0
  var result = String(decoding: name, as: UTF8.self)
  if depth != 0 {
    result += String(depth)
  }
  return result
}
