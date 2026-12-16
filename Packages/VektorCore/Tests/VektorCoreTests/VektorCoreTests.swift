import CryptoKit
import Foundation
import XCTest
@testable import VektorCore

final class VektorCoreTests: XCTestCase {

  // MARK: - SSEStreamParser

  func testSSEJSONFallbackPreservesDeltaAndMarksFinal() throws {
    let json = #"{"choices":[{"message":{"content":"Привет, мир!"}}],"usage":{"prompt_tokens":5,"completion_tokens":3,"total_tokens":8}}"#
    let data = Data(json.utf8)
    let chunk = try SSEStreamParser.parseWholeJSON(data)
    XCTAssertNotNil(chunk)
    XCTAssertEqual(chunk?.delta, "Привет, мир!")
    XCTAssertEqual(chunk?.isFinal, true)
    XCTAssertEqual(chunk?.usage?.totalTokens, 8)
  }

  func testSSEErrorPayloadThrowsGatewayError() {
    let line = #"data: {"error":{"message":"Rate limit exceeded","code":"rate_limit"}}"#
    XCTAssertThrowsError(try SSEStreamParser.parse(line: line)) { error in
      guard case ChatStreamError.gatewayError(let message) = error else {
        XCTFail("Expected gatewayError, got \(error)")
        return
      }
      XCTAssertEqual(message, "Rate limit exceeded")
    }
  }

  func testSSEStripsUTF8BOM() throws {
    let line = "\u{FEFF}data: \u{FEFF}{\"choices\":[{\"delta\":{\"content\":\"OK\"}}]}"
    let chunk = try SSEStreamParser.parse(line: line)
    XCTAssertEqual(chunk?.delta, "OK")
    XCTAssertEqual(chunk?.isFinal, false)
  }

  func testSSEJoinsMultilineDataEvents() throws {
    let raw = """
    data: {"choices":[{"delta":
    data: {"content":"Привет"}}]}

    data: [DONE]

    """
    let chunks = try SSEStreamParser.parseEvents(from: raw)
    XCTAssertEqual(chunks.count, 2)
    XCTAssertEqual(chunks[0].delta, "Привет")
    XCTAssertEqual(chunks[0].isFinal, false)
    XCTAssertEqual(chunks[1].isFinal, true)
  }

  // MARK: - TokenBudget

  func testTokenBudgetCapsReserveToHalfOfLimit() {
    // Previously with 4000 limit and 4096 maxTokens, budget collapsed to 128 tokens.
    let messages = (0..<10).map { i in
      ChatMessage(role: .user, text: "Message number \(i) with some text for testing token budget allocation.")
    }
    let fitted = ChatContextBuilder.fit(messages, limit: 4_000, reserveForAnswer: 4_096)
    // With effectiveReserve = min(4096, 2000) = 2000, budget is 2000 tokens -> all 10 short messages fit!
    XCTAssertEqual(fitted.messages.count, 10)
    XCTAssertFalse(fitted.wasTrimmed)
  }

  // MARK: - ChatMessage version conflict resolution

  func testMergeMessageHigherVersionWinsEvenIfShorter() {
    let now = Date()
    let existing = ChatMessage(
      role: .assistant,
      text: "Очень длинный старый ответ с большим количеством текста",
      createdAt: now,
      updatedAt: now,
      version: 1,
      status: .complete
    )
    let incoming = ChatMessage(
      id: existing.id,
      role: .assistant,
      text: "Короткий новый ответ",
      createdAt: now,
      updatedAt: now.addingTimeInterval(-10),
      version: 2,
      status: .complete
    )
    XCTAssertTrue(ChatMessage.shouldReplace(existing: existing, with: incoming))
    XCTAssertFalse(ChatMessage.shouldReplace(existing: incoming, with: existing))
  }

  func testMergeMessageEqualVersionNewerTimestampWins() {
    let t1 = Date()
    let t2 = t1.addingTimeInterval(5)
    let existing = ChatMessage(role: .assistant, text: "Old", createdAt: t1, updatedAt: t1, version: 1)
    let incoming = ChatMessage(id: existing.id, role: .assistant, text: "New", createdAt: t1, updatedAt: t2, version: 1)
    XCTAssertTrue(ChatMessage.shouldReplace(existing: existing, with: incoming))
    XCTAssertFalse(ChatMessage.shouldReplace(existing: incoming, with: existing))
  }

  // MARK: - SyncEnvelope schemaVersion & revokeToken

  func testSyncEnvelopeRoundTripWithSchemaVersion() throws {
    let gwID = UUID()
    let envelope = SyncEnvelope.revokeToken(gatewayID: gwID)
    let data = try JSONEncoder().encode(envelope)
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    XCTAssertEqual(object?["schemaVersion"] as? Int, SyncEnvelope.currentSchemaVersion)

    let decoded = try JSONDecoder().decode(SyncEnvelope.self, from: data)
    XCTAssertEqual(decoded, envelope)
  }

  // MARK: - SPKI Hash for known EC P-256 key

  func testSPKIHashForECP256PrependsASN1Header() {
    // Deterministic 65-byte uncompressed P-256 point (0x04 || 32-byte X || 32-byte Y).
    let rawKey = Data([0x04] + Array(repeating: UInt8(0xAB), count: 64))
    let actual = SPKIHash.sha256Base64(rawKeyData: rawKey, algorithm: .ecSecp256r1)

    // Expected: SHA-256 of standard 26-byte P-256 SPKI header + 65-byte raw key (91 bytes total).
    let expectedHeader: [UInt8] = [
      0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02,
      0x01, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03,
      0x42, 0x00,
    ]
    var spki = Data(expectedHeader)
    spki.append(rawKey)
    XCTAssertEqual(spki.count, 91)
    let expected = Data(SHA256.hash(data: spki)).base64EncodedString()

    XCTAssertEqual(actual, expected)
    // Must differ from raw-key-only hash.
    let rawOnly = Data(SHA256.hash(data: rawKey)).base64EncodedString()
    XCTAssertNotEqual(actual, rawOnly)
  }

  // MARK: - MathMarkdownParser paired dollar numbers vs currency

  func testInlineDollarNumbersParseAsMathWhileCurrencyStaysText() {
    let mathText = "Например, если его размеры $3$, $4$ и $5$ см."
    let segments = MathMarkdownParser.segments(from: mathText)
    let mathSegments = segments.compactMap { seg -> String? in
      if case .inlineMath(let latex) = seg { return latex }
      return nil
    }
    XCTAssertEqual(mathSegments, ["3", "4", "5"])

    let currencyText = "It costs $5 and $10 for two items."
    let currencySegments = MathMarkdownParser.segments(from: currencyText)
    XCTAssertEqual(currencySegments, [.text(currencyText)])
  }

  // MARK: - Tavily, Presets & File Attachments

  func testTavilyResponseParsingAndContextFormatting() throws {
    let json = #"{"results":[{"title":"Swift","url":"https://www.swift.org/docs","content":"Swift is fast and safe."}]}"#
    let result = try TavilySearchClient.parseResponse(Data(json.utf8))
    XCTAssertEqual(result.sources.count, 1)
    XCTAssertEqual(result.sources[0].domain, "swift.org")
    XCTAssertTrue(result.formattedContext().contains("Swift is fast and safe."))
  }

  func testFileAttachmentIncludedInWireText() {
    let file = ChatFileAttachment(filename: "notes.pdf", extractedText: "E = mc^2", byteCount: 100)
    let msg = ChatMessage(role: .user, text: "Объясни", fileAttachments: [file])
    let wire = msg.wireText()
    XCTAssertTrue(wire.contains("Объясни"))
    XCTAssertTrue(wire.contains("[Файл: notes.pdf]"))
    XCTAssertTrue(wire.contains("E = mc^2"))
  }

  func testLaTeXNormalizerStripsBiglBigr() {
    let raw = #"2\vec a\cdot\vec b=2\bigl((-7)\cdot5+(-3)\cdot9\bigr)"#
    let normalized = LaTeXNormalizer.normalize(raw)
    XCTAssertFalse(normalized.contains("\\bigl"))
    XCTAssertFalse(normalized.contains("\\bigr"))
    XCTAssertEqual(normalized, #"2\vec a\cdot\vec b=2((-7)\cdot5+(-3)\cdot9)"#)
  }

  func testStreamedToolCallAccumulatorParsesWebSearchQuery() throws {
    let raw = """
    data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"web_search","arguments":"{\\"que"}}]}}]}

    data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ry\\":\\"курс доллара\\"}"}}]}}]}

    data: [DONE]

    """
    let chunks = try SSEStreamParser.parseEvents(from: raw)
    var acc = ToolCallAccumulator()
    for c in chunks { acc.append(c.toolCallDeltas) }
    let calls = acc.completed()
    XCTAssertEqual(calls.count, 1)
    XCTAssertEqual(calls[0].id, "call_1")
    XCTAssertEqual(calls[0].name, "web_search")
    XCTAssertEqual(calls[0].parsedQuery, "курс доллара")
  }
}
