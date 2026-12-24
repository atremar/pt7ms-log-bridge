import Foundation

/// Health of a receive channel's transport.
enum ChannelState: Equatable {
    /// Transport is armed and delivering records.
    case up
    /// Source not present yet (normal for file sources between QSOs);
    /// the channel keeps retrying on its own.
    case waiting
    /// Real transport failure (bad path, permissions, …).
    case failed(String)
}

/// A source of QSO records flowing INTO the hub.
///
/// Channels own their transport and their format parsing (see
/// `QSOFormatParser`) and deliver batches of normalised records. Dedupe,
/// ingest and state aggregation stay in the hub (`ImportEngine`) — a channel
/// never touches the store or RUMlogNG directly.
@MainActor protocol RXChannel: AnyObject {
    var id: String { get }
    /// Called for every read pass, including empty ones, so the hub can keep
    /// its counts/history snapshot in sync.
    var onRecords: (([AdifRecord]) -> Void)? { get set }
    var onState: ((ChannelState) -> Void)? { get set }
    func start()
    func stop()
}
