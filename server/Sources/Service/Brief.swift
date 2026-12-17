import Brief
import Domain
import Findings
import Setup
import Store

/// A list is read one row past what the brief shows, so it can say it was cut.
let briefListLimit = maxBriefListRows + 1

extension Service {
  /// The brief of a finding (its number) or of a project's setup item (`setup-<slug>`), as Markdown.
  public func brief(_ id: String) async throws(QueryRefusal) -> String {
    if id.hasPrefix(setupPrefix) {
      let slug = String(id.dropFirst(setupPrefix.count))
      let setup = try await query { tx -> SetupBrief? in
        guard let project = try tx.project(slug: slug) else { return nil }
        let gaps = try setupGaps(of: project.id, tx)
        let kept = try tx.keptUngroupedReports(project: project.id, limit: lackingSearchLimit)
        return SetupBrief(project: slug, gaps: gaps, lacking: lacking(gaps, among: kept))
      }
      guard let setup else { throw .noFinding(id) }
      return render(setup)
    }
    guard let number = Int64(id) else { throw .noFinding(id) }
    guard let facts = try await query({ tx in try briefFacts(FindingID(rawValue: number), tx) })
    else { throw .noFinding(id) }
    var brief = facts.brief
    for (report, lines) in facts.samples {
      brief.samples.append(
        Sample(
          report: report.id, receivedAt: report.receivedAt, loggedAt: report.loggedAt,
          release: ReleaseName(version: report.version, build: report.build),
          instance: report.instance, resolved: report.resolved,
          lines: lines.map {
            SampleLine(
              atMilliseconds: $0.at.milliseconds, severity: $0.severity.rawValue,
              message: $0.message)
          }))
    }
    return render(brief)
  }
}

/// A brief's facts read on one snapshot, each sample with its instance's last lines before it.
struct BriefFacts: Sendable {
  var brief: Brief
  var samples: [(BriefReport, [StoredLine])]
}

private func briefFacts(_ id: FindingID, _ tx: ReadTx) throws -> BriefFacts? {
  guard let (finding, project) = try tx.findingOfProject(id) else { return nil }
  let log = try tx.findingLog(id)
  var opening: Opening
  var deploy: BriefDeploy?
  switch finding.evidence {
  case .regression(let regression, let deployID, _):
    // the look of the deploy the evidence names: the one that opened the finding, or the last that reopened it
    guard let found = try tx.briefDeploy(deployID),
      let look = log.reversed().lazy.compactMap({ entry -> Evidence? in
        switch entry.entry {
        case .opened(let evidence, let deploy) where deploy == deployID: evidence
        case .recurred(let evidence, let deploy) where deploy == deployID: evidence
        default: nil
        }
      }).first
    else {
      throw QueryRefusal.storage(
        "finding \(id.rawValue) has no deploy \(deployID.rawValue) or no look of it in its log")
    }
    deploy = found
    opening = .look(
      DeployFacts(
        id: found.id, release: ReleaseName(version: found.version, build: found.build),
        at: found.at,
        range: found.range), look, regression)
  case .untracked(let week):
    opening = .untracked(week)
  }
  var group: GroupFacts?
  var related: [GroupLine] = []
  var ranOn: [Share] = []
  var samples: [(BriefReport, [StoredLine])] = []
  var named: [ReleaseName] =
    deploy.map { [ReleaseName(version: $0.version, build: $0.build)] } ?? []
  if case .group(let groupID, _) = finding.subject, let facts = try tx.briefGroup(groupID) {
    let first = ReleaseName(version: facts.firstVersion, build: facts.firstBuild)
    named.append(first)
    related = try tx.groupsFirstSeen(
      in: facts.firstRelease, besides: groupID, limit: briefListLimit
    )
    .map { GroupLine(id: $0.id, title: $0.title, events: $0.events) }
    ranOn = try tx.shares(of: groupID, limit: briefListLimit).map {
      Share(dimension: $0.dimension, value: $0.value, count: $0.count)
    }
    for report in try tx.sampleReports(of: groupID, newest: maxSamples - 1) {
      named.append(ReleaseName(version: report.version, build: report.build))
      samples.append(
        (
          report,
          try tx.lastLines(
            project: finding.projectID, instance: report.instance,
            from: report.linesUntil.adding(-sampleLinesWindow), to: report.linesUntil,
            limit: sampleLines)
        ))
    }
    let namedBy = samples.flatMap { $0.0.resolved.exceptions }.flatMap(\.frames).compactMap {
      frame -> DebugID? in
      // a frame read without its file in a grouped report is a declared symbol-less binary's, or past the deciding
      // five: errors that lacked that file before may be this group as well
      switch frame.naming {
      case .named(let file), .noSymbolFile(let file): file
      case .asSent, .unnamed, .unreadable: nil
      }
    }
    group = GroupFacts(
      id: groupID, title: facts.title, firstRelease: first,
      byRelease: facts.byRelease.map {
        (ReleaseName(version: $0.version, build: $0.build), $0.events)
      },
      unreadBefore: try tx.unsymbolicatedBefore(facts.firstRelease)
        .compactMap { unread in
          let hid = mayHaveHidden(groupNamedBy: namedBy, lacked: unread.lacked)
          return hid.isEmpty
            ? nil
            : UnreadBefore(
              release: ReleaseName(version: unread.version, build: unread.build),
              errors: unread.errors, lacked: hid)
        })
  }
  let crashesByGroup =
    try deploy.map {
      try tx.crashGroupsOfRelease($0.release, limit: briefListLimit).map {
        GroupLine(id: $0.id, title: $0.title, events: $0.events)
      }
    } ?? []
  let earlier = try tx.earlierFindings(
    project: finding.projectID, subject: finding.subject, before: id, limit: briefListLimit
  ).map { EarlierFinding(id: $0.id, subject: $0.subject, state: $0.state) }
  let service = try tx.serviceName(finding.serviceID)
  let gaps = try setupGaps(of: finding.projectID, tx).filter { gap in
    switch gap {
    case .notRegistered(let gapService, let version, let build),
      .noSymbolFile(let gapService, let version, let build, _, _):
      gapService == service && named.contains(ReleaseName(version: version, build: build))
    }
  }
  var unsettled: [UnsettledFix] = []
  if case .fixed(let commit, let declaredAt, _) = finding.state {
    unsettled = unsettledFix(
      try tx.deploys(holding: commit, service: finding.serviceID), declaredAt: declaredAt)
  }
  return BriefFacts(
    brief: Brief(
      id: id, project: project, subject: finding.subject, state: finding.state,
      openedAt: finding.openedAt, opening: opening, group: group,
      related: related, earlier: earlier, crashesByGroup: crashesByGroup, ranOn: ranOn,
      samples: [], gaps: gaps,
      log: log.map { LoggedEntry(at: $0.at, author: $0.author, entry: $0.entry) },
      unsettledFix: unsettled),
    samples: samples)
}

/// The newest kept unsymbolicated reports a setup brief searches for those that lacked each missing file.
let lackingSearchLimit = 200

/// For each missing symbol file of `gaps`, the newest `maxLackingReports` of `kept` (newest first) one of whose
/// frames lacked it.
func lacking(_ gaps: [Gap], among kept: [(id: ReportID, symbolication: Symbolication)]) -> [Lacking]
{
  var files: [DebugID] = []
  for gap in gaps {
    if case .noSymbolFile(_, _, _, let file, _) = gap, !files.contains(file) {
      files.append(file)
    }
  }
  return files.map { file in
    let reports = kept.filter { report in
      guard case .done(let resolved) = report.symbolication else { return false }
      return resolved.exceptions.contains { thrown in
        thrown.frames.contains { $0.naming == .noSymbolFile(file) }
      }
    }
    return Lacking(file: file, reports: reports.prefix(maxLackingReports).map(\.id))
  }
}

extension BriefReport {
  /// Where a sample's lines end: a logged error's own time, on the clock its install's lines were written by, as it may
  /// arrive long after (sent from offline, or from a clock ahead of the server's); a platform's report's arrival, as a
  /// later launch sends it.
  var linesUntil: Timestamp { loggedAt ?? receivedAt }
}
