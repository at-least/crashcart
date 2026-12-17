import Blobs
public import Domain
import Foundation
import Store

/// A refused admin command, worded once by the CLI.
public enum AdminRefusal: Error, Equatable, Sendable {
  case projectExists(slug: String)
  case noProject(slug: String)
  case noKey(String)
  case tokenExists(name: String)
  case noToken(name: String)
  /// What was given to name a new project or token is no name (Domain's `isName`).
  case notAName(String)
  /// What was given to name a binary is no file name (Domain's `isBinaryName`).
  case notABinaryName(String)
  case binaryDeclared(project: String, name: String)
  case binaryNotDeclared(project: String, name: String)
  /// No record or registration named a service of the name in the project yet.
  case noService(project: String, name: String)
  /// `service set` was given nothing to set.
  case nothingToSet(project: String, service: String)
  /// The database or a file failed: the server's fault, its error said.
  case storage(String)
}

/// Runs `body`, a failure other than a refusal the storage's.
private func admin<T>(_ body: () async throws -> T) async throws(AdminRefusal) -> T {
  do {
    return try await body()
  } catch let refusal as AdminRefusal {
    throw refusal
  } catch {
    throw .storage(String(describing: error))
  }
}

/// A service's settings with its project's slug: what serve journals the changes of.
public struct ProjectServiceSettings: Equatable, Sendable {
  public var project: String
  public var service: String
  public var settings: ServiceSettings
}

/// What `service set` changes: the rate and the threshold where not nil, and each budget given.
public struct SettingsChange: Equatable, Sendable {
  public var rate: SamplingRate?
  public var threshold: Severity?
  public var budgets: [OperationBudget]

  public init(rate: SamplingRate?, threshold: Severity?, budgets: [OperationBudget]) {
    self.rate = rate
    self.threshold = threshold
    self.budgets = budgets
  }

  var isEmpty: Bool { rate == nil && threshold == nil && budgets.isEmpty }
}

/// A declared symbol-less binary with its project's slug.
public struct DeclaredBinary: Equatable, Sendable {
  public var project: String
  public var name: String
  public var reason: String
}

extension Service {
  /// Creates the project with its first ingest key.
  public func createProject(slug: String, now: Timestamp) async throws(AdminRefusal) -> (
    Project, key: String
  ) {
    try await admin {
      guard isName(slug) else { throw AdminRefusal.notAName(slug) }
      let key = makeSecret()
      let created = try await store.write { tx -> Project? in
        guard let id = try tx.insertProject(slug: slug) else { return nil }
        try tx.insertIngestKey(key, project: id, kind: .app, at: now)
        return Project(id: id, slug: slug)
      }
      guard let created else { throw AdminRefusal.projectExists(slug: slug) }
      return (created, key)
    }
  }

  /// Deletes the project's rows, keys and files.
  public func deleteProject(slug: String) async throws(AdminRefusal) {
    try await admin {
      let project = try await existing(slug)
      try await store.write { tx in try tx.deleteProject(project.id) }
      for kind in DatedBody.allCases.map(\.rawValue) + ["symbols"] {
        let folder = blobs.root.appending(path: "\(kind)/\(project.id.rawValue)")
        if FileManager.default.fileExists(atPath: folder.path) {
          try FileManager.default.removeItem(at: folder)
        }
      }
    }
  }

  /// Declares the project's binary symbol-less: errors read from now on take its frames as a platform's.
  public func declareSymbolless(
    binary name: String, slug: String, reason: String, now: Timestamp
  ) async throws(AdminRefusal) {
    try await admin {
      guard isBinaryName(name) else { throw AdminRefusal.notABinaryName(name) }
      let project = try await existing(slug)
      let isNew = try await store.write { tx in
        try tx.declareSymbolless(name, project: project.id, reason: reason, at: now)
      }
      guard isNew else { throw AdminRefusal.binaryDeclared(project: slug, name: name) }
    }
  }

  public func undeclareSymbolless(binary name: String, slug: String) async throws(AdminRefusal) {
    try await admin {
      let project = try await existing(slug)
      let wasDeclared = try await store.write { tx in
        try tx.undeclareSymbolless(name, project: project.id)
      }
      guard wasDeclared else { throw AdminRefusal.binaryNotDeclared(project: slug, name: name) }
    }
  }

  /// The project's declared symbol-less binaries, by name.
  public func symbollessBinaries(slug: String) async throws(AdminRefusal) -> [SymbollessBinary] {
    try await admin {
      let project = try await existing(slug)
      return try await store.read { tx in try tx.symbollessBinaries(project: project.id) }
    }
  }

  /// Every project's declared symbol-less binaries, by project and name: what serve journals the changes of.
  public func symbollessBinaries() async throws -> [DeclaredBinary] {
    try await store.read { tx in
      try tx.projects().flatMap { project in
        try tx.symbollessBinaries(project: project.id).map {
          DeclaredBinary(project: project.slug, name: $0.name, reason: $0.reason)
        }
      }
    }
  }

  public func createKey(slug: String, kind: IngestKeyKind, now: Timestamp)
    async throws(AdminRefusal) -> String
  {
    try await admin {
      let project = try await existing(slug)
      let key = makeSecret()
      try await store.write { tx in
        try tx.insertIngestKey(key, project: project.id, kind: kind, at: now)
      }
      return key
    }
  }

  /// The project's services, by name.
  public func services(slug: String) async throws(AdminRefusal) -> [StoredService] {
    try await admin {
      let project = try await existing(slug)
      return try await store.read { tx in try tx.services(project: project.id) }
    }
  }

  /// Sets what `change` names of the service's settings, a rate changed at `now`; answers the settings it then has.
  public func setService(
    _ name: String, of slug: String, changing change: SettingsChange, now: Timestamp
  ) async throws(AdminRefusal) -> ServiceSettings {
    try await admin {
      guard !change.isEmpty else {
        throw AdminRefusal.nothingToSet(project: slug, service: name)
      }
      let project = try await existing(slug)
      let set = try await store.write { tx -> ServiceSettings? in
        guard let service = try tx.read.service(project: project.id, name: name) else {
          return nil
        }
        var settings = service.settings
        if let rate = change.rate {
          settings = settings.settingRate(rate, at: now)
        }
        if let threshold = change.threshold {
          settings.threshold = threshold
        }
        for budget in change.budgets {
          settings = settings.settingBudget(budget)
        }
        try tx.setSettings(settings, of: service.id)
        return settings
      }
      guard let set else { throw AdminRefusal.noService(project: slug, name: name) }
      return set
    }
  }

  /// Every project's services' settings, by project and name: what serve journals the changes of.
  public func serviceSettings() async throws -> [ProjectServiceSettings] {
    try await store.read { tx in
      try tx.projects().flatMap { project in
        try tx.services(project: project.id).map {
          ProjectServiceSettings(project: project.slug, service: $0.name, settings: $0.settings)
        }
      }
    }
  }

  /// The project's keys, oldest first.
  public func keys(slug: String) async throws(AdminRefusal) -> [IngestKey] {
    try await admin {
      let project = try await existing(slug)
      return try await store.read { tx in try tx.ingestKeys(of: project.id) }
    }
  }

  public func revokeKey(_ key: String) async throws(AdminRefusal) {
    try await admin {
      guard try await store.write({ tx in try tx.deleteIngestKey(key) }) else {
        throw AdminRefusal.noKey(key)
      }
    }
  }

  /// Creates a token and answers it: the only time it is seen, as only its hash is stored.
  public func createToken(name: TokenName, scope: TokenScope, now: Timestamp)
    async throws(AdminRefusal) -> String
  {
    try await admin {
      guard isName(name.rawValue) else { throw AdminRefusal.notAName(name.rawValue) }
      let secret = makeSecret()
      let hash = tokenHash(secret)
      guard
        try await store.write({ tx in
          try tx.insertAPIToken(name: name, hash: hash, scope: scope, at: now)
        })
      else { throw AdminRefusal.tokenExists(name: name.rawValue) }
      return secret
    }
  }

  public func tokens() async throws(AdminRefusal) -> [APIToken] {
    try await admin {
      try await store.read { tx in try tx.apiTokens() }
    }
  }

  public func revokeToken(name: TokenName) async throws(AdminRefusal) {
    try await admin {
      guard try await store.write({ tx in try tx.deleteAPIToken(name: name) }) else {
        throw AdminRefusal.noToken(name: name.rawValue)
      }
    }
  }

  /// Each tool's calls by token over the last `days` days, today included.
  public func toolCalls(days: Int, now: Timestamp) async throws(AdminRefusal) -> [ToolCallCount] {
    try await admin {
      let first = now.day - Int64(days) + 1
      return try await store.read { tx in try tx.toolCalls(fromDay: first) }
    }
  }

  private func existing(_ slug: String) async throws -> Project {
    guard let project = try await store.read({ tx in try tx.project(slug: slug) }) else {
      throw AdminRefusal.noProject(slug: slug)
    }
    return project
  }
}
