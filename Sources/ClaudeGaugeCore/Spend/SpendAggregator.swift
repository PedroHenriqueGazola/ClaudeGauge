import Foundation

// Lê os transcripts do Claude Code (~/.claude/projects/**/*.jsonl) e soma os
// tokens por modelo e por projeto (cwd) numa janela de dias, estimando o custo
// equivalente API. Pré-filtra por mtime pra só abrir arquivos recentes e ainda
// confere o timestamp de cada linha pra respeitar o limite da janela.
//
// Mantém um índice por arquivo (registros de uso + offset lido): os transcripts
// só crescem por append, então um refresh lê apenas os bytes novos. Reescanear
// tudo a cada vez custava ~40s de CPU e GBs de RAM com 30 dias de histórico.
// O índice é salvo em disco (SpendIndexStore) pra que o boot também não
// reescaneie. Ser um actor serializa os refreshes, evitando varreduras em
// paralelo.
public actor SpendAggregator {
  private let projectsDirectory: URL
  private let indexFile: URL?
  private let retentionDays: Int
  private var indexByPath: [String: IndexedFile] = [:]
  private var hasLoadedIndex = false

  public init(
    projectsDirectory: URL, indexFile: URL? = SpendIndexStore.defaultFile, retentionDays: Int = 31
  ) {
    self.projectsDirectory = projectsDirectory
    self.indexFile = indexFile
    self.retentionDays = retentionDays
  }

  public func report(windowDays: Int, now: Date) -> SpendReport {
    loadIndexIfNeeded()
    let cutoff = now.addingTimeInterval(-Double(windowDays) * 86_400)
    let update = updateIndex(modifiedAfter: cutoff, now: now, windowDays: windowDays)
    if update.hasChanges, let indexFile { SpendIndexStore.save(indexByPath, to: indexFile) }

    var byModel: [String: Accumulator] = [:]
    var byProject: [String: Accumulator] = [:]
    var pricingByModel: [String: ModelPricing?] = [:]
    for path in update.recentPaths {
      for usage in indexByPath[path]?.usages ?? [] where usage.isInside(cutoff: cutoff) {
        let pricing = pricingByModel[usage.model]
          ?? ModelCatalog.pricing(forModel: usage.model)
        pricingByModel[usage.model] = pricing
        guard let pricing else { continue }
        let cost = Self.cost(of: usage, pricing: pricing)
        add(usage, cost: cost, to: &byModel[usage.model, default: Accumulator()])
        add(usage, cost: cost, to: &byProject[usage.project, default: Accumulator()])
      }
    }

    return SpendReport(
      models: Self.entries(from: byModel, name: ModelCatalog.displayName(forModel:)),
      projects: Self.entries(from: byProject, name: { $0 }),
      windowDays: windowDays,
      generatedAt: now)
  }

  private struct Accumulator {
    var inputTokens = 0
    var outputTokens = 0
    var cacheCreationTokens = 0
    var cacheReadTokens = 0
    var cost = 0.0
  }

  private func loadIndexIfNeeded() {
    guard !hasLoadedIndex else { return }
    hasLoadedIndex = true
    guard let indexFile else { return }
    indexByPath = SpendIndexStore.load(from: indexFile)
  }

  private func updateIndex(modifiedAfter cutoff: Date, now: Date, windowDays: Int)
    -> (recentPaths: [String], hasChanges: Bool)
  {
    let files = Self.transcriptFiles(in: projectsDirectory)
    let didPrune = pruneIndex(keeping: Set(files.map(\.path)), now: now, windowDays: windowDays)

    let recentFiles = files.compactMap { file -> (path: String, size: UInt64, modified: Date)? in
      let attributes = Self.attributes(file)
      guard attributes.modificationDate > cutoff else { return nil }
      return (file.path, attributes.size, attributes.modificationDate)
    }
    let indexedPaths = recentFiles.filter { file in
      withAutoreleasePool {
        indexNewBytes(path: file.path, size: file.size, modified: file.modified)
      }
    }
    return (recentFiles.map(\.path), didPrune || !indexedPaths.isEmpty)
  }

  private func pruneIndex(keeping existingPaths: Set<String>, now: Date, windowDays: Int) -> Bool {
    let keptDays = max(retentionDays, windowDays)
    let oldest = now.addingTimeInterval(-Double(keptDays) * 86_400)
    let kept = indexByPath.filter { path, indexed in
      existingPaths.contains(path) && indexed.lastModified > oldest
    }
    defer { indexByPath = kept }
    return kept.count != indexByPath.count
  }

  // Retorna se o índice do arquivo mudou (bytes novos lidos ou arquivo reescrito).
  private func indexNewBytes(path: String, size: UInt64, modified: Date) -> Bool {
    var indexed = indexByPath[path] ?? IndexedFile()
    let wasRewritten = size < indexed.readOffset
    if wasRewritten { indexed = IndexedFile() }
    indexed.lastModified = modified
    defer { indexByPath[path] = indexed }
    guard size > indexed.readOffset,
      let chunk = Self.completeLines(atPath: path, from: indexed.readOffset)
    else { return wasRewritten }

    JSONLineScanner.forEachLine(in: chunk, containing: Self.assistantMarker) { line in
      guard let usage = Self.usageRecord(line: line) else { return }
      indexed.usages.append(usage)
    }
    indexed.readOffset += UInt64(chunk.count)
    return true
  }

  // Só consome até a última quebra de linha: a linha final pode estar sendo
  // escrita pelo Claude Code e fica pro próximo refresh. Mapeia o arquivo em vez
  // de ler: transcripts passam de 50MB, e um buffer desses por arquivo inflava o
  // RSS (o malloc não devolve as páginas ao sistema).
  private static func completeLines(atPath path: String, from offset: UInt64) -> Data? {
    guard
      let mapped = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped),
      offset < UInt64(mapped.count),
      let lastNewline = mapped.lastIndex(of: 0x0A),
      lastNewline >= Int(offset)
    else { return nil }
    return mapped[Int(offset)...lastNewline]
  }

  // Só linhas de resposta do assistente têm `usage`; checar os bytes antes evita
  // parsear JSON de tool_results e prompts, que são a maior parte do arquivo.
  private static let assistantMarker = Array(#""type":"assistant""#.utf8)

  private static func usageRecord(line: Data) -> UsageRecord? {
    guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      row["type"] as? String == "assistant",
      let message = row["message"] as? [String: Any],
      let model = message["model"] as? String,
      let usage = message["usage"] as? [String: Any]
    else { return nil }

    let cacheWrite = cacheWriteTokens(usage)
    return UsageRecord(
      model: model,
      project: project(from: row),
      timestamp: timestamp(row),
      inputTokens: usage["input_tokens"] as? Int ?? 0,
      outputTokens: usage["output_tokens"] as? Int ?? 0,
      cacheWrite5mTokens: cacheWrite.fiveMinute,
      cacheWrite1hTokens: cacheWrite.oneHour,
      cacheReadTokens: usage["cache_read_input_tokens"] as? Int ?? 0)
  }

  private static func cost(of usage: UsageRecord, pricing: ModelPricing) -> Double {
    pricing.cost(
      inputTokens: usage.inputTokens, outputTokens: usage.outputTokens,
      cacheWrite5mTokens: usage.cacheWrite5mTokens, cacheWrite1hTokens: usage.cacheWrite1hTokens,
      cacheReadTokens: usage.cacheReadTokens)
  }

  private func add(_ usage: UsageRecord, cost: Double, to accumulator: inout Accumulator) {
    accumulator.inputTokens += usage.inputTokens
    accumulator.outputTokens += usage.outputTokens
    accumulator.cacheCreationTokens += usage.cacheWrite5mTokens + usage.cacheWrite1hTokens
    accumulator.cacheReadTokens += usage.cacheReadTokens
    accumulator.cost += cost
  }

  private static func entries(from accumulators: [String: Accumulator], name: (String) -> String)
    -> [SpendEntry]
  {
    accumulators
      .map { key, value in
        SpendEntry(
          id: key,
          name: name(key),
          inputTokens: value.inputTokens,
          outputTokens: value.outputTokens,
          cacheCreationTokens: value.cacheCreationTokens,
          cacheReadTokens: value.cacheReadTokens,
          estimatedCost: value.cost)
      }
      .sorted { $0.estimatedCost > $1.estimatedCost }
  }

  private static func project(from row: [String: Any]) -> String {
    guard let cwd = row["cwd"] as? String, !cwd.isEmpty else { return "—" }
    return URL(fileURLWithPath: cwd).lastPathComponent
  }

  // O cache write vem detalhado por TTL (`cache_creation: {ephemeral_5m…,
  // ephemeral_1h…}`), que têm preços diferentes (5m=1.25x, 1h=2x). Sem o
  // breakdown, trata o total (`cache_creation_input_tokens`) como 5m.
  private static func cacheWriteTokens(_ usage: [String: Any]) -> (fiveMinute: Int, oneHour: Int) {
    if let detail = usage["cache_creation"] as? [String: Any] {
      let fiveMinute = detail["ephemeral_5m_input_tokens"] as? Int ?? 0
      let oneHour = detail["ephemeral_1h_input_tokens"] as? Int ?? 0
      if fiveMinute > 0 || oneHour > 0 { return (fiveMinute, oneHour) }
    }
    return (usage["cache_creation_input_tokens"] as? Int ?? 0, 0)
  }

  private static func timestamp(_ row: [String: Any]) -> Date? {
    guard let string = row["timestamp"] as? String else { return nil }
    return isoFractional.date(from: string) ?? isoPlain.date(from: string)
  }

  private static func transcriptFiles(in directory: URL) -> [URL] {
    let enumerator = FileManager.default.enumerator(
      at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    let all = enumerator?.allObjects as? [URL] ?? []
    return all.filter { $0.pathExtension == "jsonl" }
  }

  private static func attributes(_ file: URL) -> (modificationDate: Date, size: UInt64) {
    let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
    return (
      (attributes?[.modificationDate] as? Date) ?? .distantPast,
      (attributes?[.size] as? UInt64) ?? 0
    )
  }

  private static let isoFractional: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  private static let isoPlain = ISO8601DateFormatter()
}
