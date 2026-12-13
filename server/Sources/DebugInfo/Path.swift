// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

// Quirks are kept: cleanPath("/foo/../../b") is "../b".

private let slash = UInt8(ascii: "/")
private let backslash = UInt8(ascii: "\\")

private func isPathSeparator(_ c: UInt8) -> Bool { c == slash || c == backslash }

private func isWindowsUNC(_ p: [UInt8]) -> Bool {
  p.starts(with: [backslash, backslash]) || p.starts(with: [slash, slash])
}

private func isWindowsDriveLetter(_ p: [UInt8]) -> Bool {
  guard p.count >= 2, p[1] == UInt8(ascii: ":"), isASCIIAlpha(p[0]) else {
    return false
  }
  return p.count == 2 || isPathSeparator(p[2])
}

private func isASCIIAlpha(_ c: UInt8) -> Bool {
  (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(c)
    || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(c)
}

private func isAbsoluteWindowsPath(_ p: [UInt8]) -> Bool {
  isWindowsUNC(p) || isWindowsDriveLetter(p)
}

private func isWindowsPath(_ p: [UInt8]) -> Bool {
  isAbsoluteWindowsPath(p) || p.contains(backslash)
}

func cleanPath(_ path: String) -> String {
  let p = Array(path.utf8)
  var current: [UInt8] = []
  let separator = isWindowsPath(p) ? backslash : slash
  var needsSeparator = false
  var isPastRoot = false
  // bounded: one pass over a path whose bytes its caller drew
  for segment in splitTerminator(p) {
    if segment.elementsEqual(".".utf8) {
      continue
    }
    if segment.elementsEqual("..".utf8) {
      if !isPastRoot && pop(&current) {
        if current.isEmpty {
          needsSeparator = false
        }
      } else {
        if !isPastRoot {
          needsSeparator = false
          isPastRoot = true
        }
        if needsSeparator {
          current.append(separator)
        }
        current += "..".utf8
        needsSeparator = true
      }
      continue
    }
    if needsSeparator {
      current.append(separator)
    } else {
      needsSeparator = true
    }
    current += segment
  }
  return string(current[...])
}

private func pop(_ path: inout [UInt8]) -> Bool {
  if let i = path.lastIndex(where: isPathSeparator) {
    path.removeSubrange(i...)
    return true
  }
  if !path.isEmpty {
    path = []
    return true
  }
  return false
}

private func splitTerminator(_ p: [UInt8]) -> [ArraySlice<UInt8>] {
  var segments: [ArraySlice<UInt8>] = []
  var start = 0
  // bounded: one pass over a path whose bytes its caller drew
  for (i, c) in p.enumerated() where isPathSeparator(c) {
    segments.append(p[start..<i])
    start = i + 1
  }
  if start < p.count {
    segments.append(p[start...])
  }
  return segments
}

private func string(_ bytes: ArraySlice<UInt8>) -> String {
  String(decoding: bytes, as: UTF8.self)
}
