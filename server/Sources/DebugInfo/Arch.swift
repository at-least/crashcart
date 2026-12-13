// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

/// What a frame's address says of the instruction before it: how instructions are aligned, and how far back the call
/// lies from the address it returns to.
enum Arch: Equatable {
  /// x86 and x86-64, and any machine this reader does not know: instructions of any length.
  case variableLength
  /// 4-byte instructions: arm64, arm64_32, ppc.
  case fourByte
  /// arm and thumb: 2-byte alignment.
  case twoByte
  case eightByte
  /// mips and mips64: 4-byte instructions, a call returning past its delay slot.
  case mips

  private var alignment: UInt64? {
    switch self {
    case .variableLength: nil
    case .fourByte, .mips: 4
    case .twoByte: 2
    case .eightByte: 8
    }
  }

  func aligned(_ address: UInt64) -> UInt64 {
    guard let alignment else {
      return address
    }
    return address - address % alignment
  }

  /// The address of the call that returns to `address`; nil where it would lie below 0.
  func callAddress(returningTo address: UInt64) -> UInt64? {
    let instructions: UInt64 = self == .mips ? 2 : 1
    let (call, overflow) = aligned(address).subtractingReportingOverflow(
      (alignment ?? 1) * instructions)
    return overflow ? nil : call
  }

  init(machOCPU cpu: UInt32) {
    switch cpu {
    case MachOCPU.arm64, MachOCPU.arm64ILP32, MachOCPU.powerPC: self = .fourByte
    case MachOCPU.arm: self = .twoByte
    case MachOCPU.powerPC64: self = .eightByte
    default: self = .variableLength
    }
  }

  init(elfMachine machine: UInt16) {
    switch machine {
    case ELFMachine.aarch64, ELFMachine.ppc: self = .fourByte
    case ELFMachine.arm: self = .twoByte
    case ELFMachine.ppc64: self = .eightByte
    case ELFMachine.mips, ELFMachine.mipsRS3LE: self = .mips
    default: self = .variableLength
    }
  }
}
