/// Whether a terminal, an editor or a browser acts on `scalar` rather than shows it, by its Unicode category: a
/// control but tab and line feed, a format character (a bidirectional override, a zero-width one), a line or a
/// paragraph separator.
public func isActingCharacter(_ scalar: Unicode.Scalar) -> Bool {
  if scalar == "\n" || scalar == "\t" { return false }
  switch scalar.properties.generalCategory {
  case .control, .format, .lineSeparator, .paragraphSeparator: return true
  default: return false
  }
}

/// `text` with a question mark for each character acted on rather than shown: what every surface shows of a text a
/// client or an agent wrote (the brief, Telegram, a tool's answer), so the text is no longer than it was
/// and reorders, hides or erases nothing beside it.
public func withoutActingCharacters(_ text: String) -> String {
  guard text.unicodeScalars.contains(where: isActingCharacter) else { return text }
  return String(
    String.UnicodeScalarView(text.unicodeScalars.map { isActingCharacter($0) ? "?" : $0 }))
}

/// The most characters of a project's or a token's name.
public let maxNameLength = 64

/// Whether `text` can name a project or a token: a lower-case ASCII letter, then lower-case ASCII letters, digits
/// and hyphens, `maxNameLength` at most. A name stands bare in a URL's query, in `setup-<slug>`, in a shell command
/// the brief prints and in the journal, so it holds nothing any of those reads as more than a name.
public func isName(_ text: String) -> Bool {
  let bytes = Array(text.utf8)
  guard let first = bytes.first, (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(first),
    bytes.count <= maxNameLength
  else { return false }
  return bytes.allSatisfy {
    (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0)
      || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || $0 == UInt8(ascii: "-")
  }
}

/// `numbers` as prose: "3", "3 and 4", "3, 4 and 5".
func listed(_ numbers: [String]) -> String {
  guard numbers.count > 1, let last = numbers.last else { return numbers.first ?? "" }
  return numbers.dropLast().joined(separator: ", ") + " and " + last
}

/// A count of a release's installs as prose, which past `maxCountedInstalls` is a least one.
public func installsWords(_ installs: Int) -> String {
  installs >= maxCountedInstalls ? "at least \(installs) installs" : "\(installs) installs"
}

/// Why no deploy settled a fix, in the one wording the attention tool, Telegram and the brief show: the deploys that held its
/// commit, by what kept each from judging it; with none, the question whether the commit ever shipped.
public func unsettledFixWords(_ unsettled: [UnsettledFix], project: String) -> String {
  guard !unsettled.isEmpty else {
    return "No deploy's release registered the commit. Was it merged and released?"
  }
  func deploys(_ judged: [UnsettledFix]) -> String {
    (judged.count == 1 ? "Deploy " : "Deploys ")
      + listed(
        judged.map {
          $0.round == 1 ? "\($0.deploy.rawValue)" : "\($0.deploy.rawValue) (round \($0.round))"
        })
  }
  var sentences: [String] = []
  let unread = unsettled.filter { if case .unsymbolicated = $0.why { true } else { false } }
  if !unread.isEmpty {
    sentences.append(
      "\(deploys(unread)) held the commit, but \(unread.count == 1 ? "its window" : "their windows") "
        + "held unsymbolicated errors, any of which may be the error it fixed: crashcart brief --id "
        + "setup-\(project) names the missing symbol files.")
  }
  let few = unsettled.compactMap { one -> (UnsettledFix, Int)? in
    if case .tooFewSessions(let sessions) = one.why { (one, sessions) } else { nil }
  }
  if !few.isEmpty {
    sentences.append(
      "\(deploys(few.map(\.0))) held the commit, but decided on too few sessions "
        + "(\(listed(few.map { String($0.1) })) of the \(minSessions) that verify a fix).")
  }
  let before = unsettled.filter { $0.why == .decidedBefore }
  if !before.isEmpty {
    sentences.append(
      "\(deploys(before)) \(before.count == 1 ? "was" : "were") registered with the commit after "
        + "\(before.count == 1 ? "its verdict" : "their verdicts"), which judged no fix.")
  }
  return sentences.joined(separator: " ")
    + " A later deploy that holds the commit, or a later round of one of these, if one comes, can settle it."
}
