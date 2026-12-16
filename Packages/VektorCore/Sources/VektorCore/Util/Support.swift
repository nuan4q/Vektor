import Foundation
import OSLog

/// Thin logging façade. Messages are public so they show up in Console without a
/// special profile; nothing private (tokens, message text) is ever logged.
public enum VLog {
  private static let logger = Logger(subsystem: "com.vektor.app", category: "vektor")

  public static func debug(_ message: String) {
    logger.debug("\(message, privacy: .public)")
  }

  public static func info(_ message: String) {
    logger.info("\(message, privacy: .public)")
  }

  public static func warning(_ message: String) {
    logger.warning("\(message, privacy: .public)")
  }

  public static func error(_ message: String) {
    logger.error("\(message, privacy: .public)")
  }
}

/// Which links an answer may open without asking.
///
/// Model output is untrusted: a link may carry a custom scheme that launches another app
/// with parameters, so anything beyond web, mail, and phone gets an explicit
/// confirmation with the full URL shown.
public enum LinkSafety {
  public static let directlyOpenableSchemes: Set<String> = ["http", "https", "mailto", "tel"]

  public static func requiresConfirmation(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return true }
    return !directlyOpenableSchemes.contains(scheme)
  }

  public static func displayHost(_ url: URL) -> String {
    if let host = url.host, !host.isEmpty {
      return host
    }
    return url.absoluteString
  }

  /// Cleans punctuation that LLMs append to URLs and rejects schemes that are not
  /// absolute.
  public static func sanitized(_ raw: String) -> URL? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    while let last = text.last, ".,;:!?)]}\"'”’".contains(last) {
      text.removeLast()
    }
    guard let url = URL(string: text), let scheme = url.scheme, !scheme.isEmpty else {
      return nil
    }
    return url
  }
}
