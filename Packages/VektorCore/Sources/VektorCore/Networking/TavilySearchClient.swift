import Foundation

/// A web search citation returned by Tavily and attached to an assistant answer.
public struct SearchSource: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var title: String
  public var url: String
  public var snippet: String

  public init(id: UUID = UUID(), title: String, url: String, snippet: String = "") {
    self.id = id
    self.title = title
    self.url = url
    self.snippet = snippet
  }

  public var domain: String {
    guard let host = URL(string: url)?.host else { return url }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }
}

/// Lightweight client for Tavily Search API (`POST https://api.tavily.com/search`).
/// Works identically on iOS and watchOS.
public struct TavilySearchClient: Sendable {
  public enum SearchError: Error, LocalizedError {
    case missingAPIKey
    case emptyQuery
    case httpStatus(code: Int, message: String?)
    case invalidResponse

    public var errorDescription: String? {
      switch self {
      case .missingAPIKey:
        return "Не указан API-ключ Tavily в Настройках → Поиск."
      case .emptyQuery:
        return "Пустой поисковый запрос."
      case .httpStatus(let code, let message):
        if let message, !message.isEmpty {
          return "Tavily ответил \(code): \(message)"
        }
        return "Ошибка поиска Tavily (\(code))."
      case .invalidResponse:
        return "Не удалось разобрать ответ Tavily."
      }
    }
  }

  public struct SearchResult: Sendable {
    public var sources: [SearchSource]

    public init(sources: [SearchSource]) {
      self.sources = sources
    }

    /// Formats search snippets as a concise context block to prepend to the user prompt.
    public func formattedContext(maxSnippetLength: Int = 360) -> String {
      guard !sources.isEmpty else { return "" }
      var lines: [String] = [
        "[Актуальные результаты веб-поиска (используй факты и при необходимости ссылайся на источники):]"
      ]
      for (index, source) in sources.enumerated() {
        let cleanSnippet = source.snippet
          .replacingOccurrences(of: "\n", with: " ")
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let truncated = String(cleanSnippet.prefix(maxSnippetLength))
        lines.append("\(index + 1). \(source.title) (\(source.domain)): \(truncated)")
      }
      return lines.joined(separator: "\n")
    }
  }

  private let session: URLSession

  public init(timeout: TimeInterval = 20) {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = timeout
    config.httpShouldSetCookies = false
    self.session = URLSession(configuration: config)
  }

  public func search(query: String, apiKey: String, maxResults: Int = 5) async throws -> SearchResult {
    let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedKey.isEmpty else { throw SearchError.missingAPIKey }
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedQuery.isEmpty else { throw SearchError.emptyQuery }

    let endpoint = URL(string: "https://api.tavily.com/search")!
    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Vektor/1.0", forHTTPHeaderField: "User-Agent")

    let body: [String: Any] = [
      "api_key": trimmedKey,
      "query": trimmedQuery,
      "search_depth": "basic",
      "max_results": max(1, min(10, maxResults)),
      "include_answer": false,
      "include_raw_content": false,
    ]
    request.httpBody = try JSONSerialization.data(withJSONObject: body)

    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw SearchError.invalidResponse
    }
    guard (200..<300).contains(http.statusCode) else {
      let msg = String(data: data, encoding: .utf8).map { String($0.prefix(200)) }
      throw SearchError.httpStatus(code: http.statusCode, message: msg)
    }

    return try Self.parseResponse(data)
  }

  public static func parseResponse(_ data: Data) throws -> SearchResult {
    let decoded = try JSONDecoder().decode(TavilyResponseEnvelope.self, from: data)
    let sources = (decoded.results ?? []).compactMap { item -> SearchSource? in
      guard let url = item.url, !url.isEmpty else { return nil }
      let title = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let snippet = (item.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      return SearchSource(
        title: title.isEmpty ? url : title,
        url: url,
        snippet: snippet
      )
    }
    return SearchResult(sources: sources)
  }
}

private struct TavilyResponseEnvelope: Decodable {
  struct Item: Decodable {
    let title: String?
    let url: String?
    let content: String?
  }

  let results: [Item]?
}
