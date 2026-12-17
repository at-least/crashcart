/// The most bytes a batch holds: the SDKs delete their oldest batches past it before sending, and ingest refuses a
/// body past it.
public let batchLimitBytes = 5 << 20
