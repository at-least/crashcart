// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

// Kinds a node keeps in its index, numbered as swift-demangle numbers them: the printer reads any node's index this
// way where a malformed name puts another node in the place, so the numbers are the stored form.

enum FunctionSignatureParameterKind: UInt64 {
  case constantPropagatedFunction = 0
  case constantPropagatedGlobal = 1
  case constantPropagatedInteger = 2
  case constantPropagatedFloat = 3
  case constantPropagatedString = 4
  case closurePropagated = 5
  case boxToValue = 6
  case boxToStack = 7
  case inOutToOut = 8
  case constantPropagatedKeyPath = 9
  case constantPropagatedStruct = 10
  case closurePropagatedSameAsArgument = 11
  case escapingClosurePropagated = 12

  /// Read from the low 32 bits, as swift-demangle's unsigned kind is.
  init?(stored index: UInt64) {
    self.init(rawValue: UInt64(UInt32(truncatingIfNeeded: index)))
  }

  var description: String {
    switch self {
    case .constantPropagatedFunction: "Constant Propagated Function"
    case .constantPropagatedGlobal: "Constant Propagated Global"
    case .constantPropagatedInteger: "Constant Propagated Integer"
    case .constantPropagatedFloat: "Constant Propagated Float"
    case .constantPropagatedString: "Constant Propagated String"
    case .closurePropagated: "Closure Propagated"
    case .boxToValue: "Value Promoted from Box"
    case .boxToStack: "Stack Promoted from Box"
    case .inOutToOut: "InOut Converted to Out"
    case .constantPropagatedKeyPath: "Constant Propagated KeyPath"
    case .constantPropagatedStruct: "Constant Propagated Struct"
    case .closurePropagatedSameAsArgument: "Same As Argument"
    case .escapingClosurePropagated: "Escaping Closure Propagated"
    }
  }
}

struct FunctionSignatureParameterChanges: OptionSet {
  let rawValue: UInt64

  static let dead = FunctionSignatureParameterChanges(rawValue: 1 << 6)
  static let ownedToGuaranteed = FunctionSignatureParameterChanges(rawValue: 1 << 7)
  static let exploded = FunctionSignatureParameterChanges(rawValue: 1 << 8)
  static let guaranteedToOwned = FunctionSignatureParameterChanges(rawValue: 1 << 9)
  static let existentialToGeneric = FunctionSignatureParameterChanges(rawValue: 1 << 10)

  static let printed: [(change: FunctionSignatureParameterChanges, words: String)] = [
    (.existentialToGeneric, "Existential To Protocol Constrained Generic"),
    (.dead, "Dead"),
    (.ownedToGuaranteed, "Owned To Guaranteed"),
    (.guaranteedToOwned, "Guaranteed To Owned"),
    (.exploded, "Exploded"),
  ]

  var mangledLetter: Unicode.Scalar {
    switch self {
    case .dead: "D"
    case .ownedToGuaranteed: "G"
    case .guaranteedToOwned: "O"
    case .exploded: "X"
    default:
      preconditionFailure("only a single change after the first has a letter, not \(rawValue)")
    }
  }

}

extension FunctionSignatureParameterChanges {
  init(stored index: UInt64) {
    self.init(rawValue: index & Self.printed.reduce(0) { $0 | $1.change.rawValue })
  }
}

enum Differentiability: UInt8 {
  case nonDifferentiable = 0
  case forward = 0x66  // f
  case reverse = 0x72  // r
  case normal = 0x64  // d
  case linear = 0x6C  // l

  init?(mangled character: Unicode.Scalar?) {
    guard let character, let byte = UInt8(exactly: character.value), byte != 0 else {
      return nil
    }
    self.init(rawValue: byte)
  }

  /// Read from the low byte, as swift-demangle's char-sized kind is.
  init?(stored index: UInt64?) {
    self.init(rawValue: UInt8(truncatingIfNeeded: index ?? 0))
  }
}

enum AutoDiffFunctionKind: UInt8 {
  case jvp = 0x66  // f
  case vjp = 0x72  // r
  case differential = 0x64  // d
  case pullback = 0x70  // p

  init?(mangled character: Unicode.Scalar?) {
    guard let character, let byte = UInt8(exactly: character.value) else {
      return nil
    }
    self.init(rawValue: byte)
  }

  /// Read from the low byte, as swift-demangle's char-sized kind is.
  init?(stored index: UInt64?) {
    self.init(rawValue: UInt8(truncatingIfNeeded: index ?? 0))
  }

  var description: String {
    switch self {
    case .jvp: "forward-mode derivative"
    case .vjp: "reverse-mode derivative"
    case .differential: "differential"
    case .pullback: "pullback"
    }
  }
}

enum Directness: UInt64 {
  case direct = 0
  case indirect = 1
}

/// Printed as its case name, so each case is named as swift-demangle prints it.
enum ValueWitnessKind: String, CaseIterable {
  case allocateBuffer = "al"
  case assignWithCopy = "ca"
  case assignWithTake = "ta"
  case deallocateBuffer = "de"
  case destroy = "xx"
  case destroyBuffer = "XX"
  case destroyArray = "Xx"
  case initializeBufferWithCopyOfBuffer = "CP"
  case initializeBufferWithCopy = "Cp"
  case initializeWithCopy = "cp"
  case initializeBufferWithTake = "Tk"
  case initializeWithTake = "tk"
  case projectBuffer = "pr"
  case initializeBufferWithTakeOfBuffer = "TK"
  case initializeArrayWithCopy = "Cc"
  case initializeArrayWithTakeFrontToBack = "Tt"
  case initializeArrayWithTakeBackToFront = "tT"
  case storeExtraInhabitant = "xs"
  case getExtraInhabitantIndex = "xg"
  case getEnumTag = "ug"
  case destructiveProjectEnumData = "up"
  case destructiveInjectEnumTag = "ui"
  case getEnumTagSinglePayload = "et"
  case storeEnumTagSinglePayload = "st"

  var storedIndex: UInt64 {
    guard let index = Self.allCases.firstIndex(of: self) else {
      preconditionFailure("\(self) is one of allCases")
    }
    return UInt64(index)
  }

  init?(stored index: UInt64) {
    guard index < Self.allCases.count else {
      return nil
    }
    self = Self.allCases[Int(index)]
  }
}
