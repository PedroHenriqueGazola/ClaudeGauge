import Foundation

// Tokens brutos de uma resposta do assistente. O custo não é guardado: é
// calculado no relatório, então mudar a tabela do ModelCatalog (ou passar a
// precificar um modelo novo) vale também para o que já está no cache em disco.
struct UsageRecord: Codable {
  let model: String
  let project: String
  let timestamp: Date?
  let inputTokens: Int
  let outputTokens: Int
  let cacheWrite5mTokens: Int
  let cacheWrite1hTokens: Int
  let cacheReadTokens: Int

  func isInside(cutoff: Date) -> Bool {
    guard let timestamp else { return true }
    return timestamp >= cutoff
  }
}

struct IndexedFile: Codable {
  var readOffset: UInt64 = 0
  var lastModified: Date = .distantPast
  var usages: [UsageRecord] = []
}

// Persiste o índice entre execuções pra que o boot não reescaneie GBs de
// transcripts. É só cache: se faltar, estiver corrompido ou com formato antigo,
// o índice é reconstruído do zero.
public enum SpendIndexStore {
  private static let formatVersion = 1

  private struct Payload: Codable {
    let formatVersion: Int
    let files: [String: IndexedFile]
  }

  public static var defaultFile: URL? {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("claudegauge", isDirectory: true)
      .appendingPathComponent("spend-index.json")
  }

  static func load(from file: URL) -> [String: IndexedFile] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
    do {
      let payload = try JSONDecoder().decode(Payload.self, from: Data(contentsOf: file))
      guard payload.formatVersion == formatVersion else { return [:] }
      return payload.files
    } catch {
      logError("ignorando cache de gastos ilegível (\(file.path)): \(error)")
      return [:]
    }
  }

  static func save(_ files: [String: IndexedFile], to file: URL) {
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      let payload = Payload(formatVersion: formatVersion, files: files)
      try JSONEncoder().encode(payload).write(to: file, options: .atomic)
    } catch {
      logError("falha ao salvar cache de gastos (\(file.path)): \(error)")
    }
  }

  private static func logError(_ message: String) {
    FileHandle.standardError.write(Data("[ClaudeGauge] \(message)\n".utf8))
  }
}
