import Foundation

/// Coalesces stream deltas so SwiftUI redraws at roughly 12 fps instead of once per token.
///
/// Re-typesetting a formula on every token is the single most expensive thing a chat
/// bubble can do. The view model appends every delta here and republishes only when the
/// interval has elapsed; `flush()` publishes the remainder when the stream ends or the
/// user stops it.
public final class StreamDeltaThrottler {
  private let interval: TimeInterval
  private let lock = NSLock()
  private var accumulated = ""
  private var lastPublishTime: TimeInterval = 0

  public init(interval: TimeInterval = 0.08) {
    self.interval = interval
  }

  /// Appends a delta and returns the full text to publish, or `nil` when the caller
  /// should keep waiting.
  public func append(_ delta: String) -> String? {
    lock.lock()
    defer { lock.unlock() }
    accumulated += delta
    let now = ProcessInfo.processInfo.systemUptime
    if lastPublishTime == 0 || now - lastPublishTime >= interval {
      lastPublishTime = now
      return accumulated
    }
    return nil
  }

  /// Returns the remaining text unconditionally; call it when the stream terminates.
  public func flush() -> String {
    lock.lock()
    defer { lock.unlock() }
    lastPublishTime = ProcessInfo.processInfo.systemUptime
    return accumulated
  }

  public func reset() {
    lock.lock()
    defer { lock.unlock() }
    accumulated = ""
    lastPublishTime = 0
  }

  public var text: String {
    lock.lock()
    defer { lock.unlock() }
    return accumulated
  }
}
