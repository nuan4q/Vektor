import Foundation

/// When a stream is worth retrying automatically, shared by the iPhone and the watch.
public enum StreamRetryPolicy {
  /// Connection drops and gateway-side 5xx answers are worth one automatic retry before
  /// any text arrived. Timeouts are not: a long wait should stay a single wait.
  public static func isTransient(_ error: Error) -> Bool {
    if isOffline(error) { return true }
    if let urlError = error as? URLError, urlError.code == .badServerResponse {
      return true
    }

    if let streamError = error as? ChatStreamError,
       case .httpStatus(let code, _) = streamError {
      return code == 500 || code == 502 || code == 503 || code == 504
        || code == 525 || code == 529
    }
    if let streamError = error as? ChatStreamError,
       case .invalidResponse = streamError {
      return true
    }
    return false
  }

  /// The device cannot reach the network at all, so the question should be queued and
  /// sent when connectivity returns instead of being marked failed.
  public static func isOffline(_ error: Error) -> Bool {
    guard let urlError = error as? URLError else { return false }
    switch urlError.code {
    case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
         .cannotFindHost, .dnsLookupFailed, .dataNotAllowed,
         .internationalRoamingOff, .callIsActive:
      return true
    default:
      return false
    }
  }
}
