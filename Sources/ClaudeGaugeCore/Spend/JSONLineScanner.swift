import Foundation

// Varre um JSONL em bytes crus (memchr/memcmp) e só entrega as linhas que contêm
// `marker`. `Data.split` itera byte a byte pelo Collection genérico e dominava o
// custo em transcripts de dezenas de MB.
public enum JSONLineScanner {
  public static func forEachLine(
    in data: Data, containing marker: [UInt8], _ body: (Data) -> Void
  ) {
    forEachRawLine(in: data) { line in
      if contains(line, marker) { body(Data(line)) }
    }
  }

  public static func forEachLine(in data: Data, _ body: (Data) -> Void) {
    forEachRawLine(in: data) { line in
      if !line.isEmpty { body(Data(line)) }
    }
  }

  private static func forEachRawLine(in data: Data, _ body: (UnsafeRawBufferPointer) -> Void) {
    data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
      guard let base = buffer.baseAddress else { return }
      var lineStart = 0
      while lineStart < buffer.count {
        let lineEnd = endOfLine(base: base, from: lineStart, count: buffer.count)
        body(UnsafeRawBufferPointer(rebasing: buffer[lineStart..<lineEnd]))
        lineStart = lineEnd + 1
      }
    }
  }

  private static func endOfLine(base: UnsafeRawPointer, from start: Int, count: Int) -> Int {
    guard let newline = memchr(base + start, 0x0A, count - start) else { return count }
    return base.distance(to: UnsafeRawPointer(newline))
  }

  private static func contains(_ line: UnsafeRawBufferPointer, _ marker: [UInt8]) -> Bool {
    guard let base = line.baseAddress, let first = marker.first, line.count >= marker.count else {
      return false
    }
    let lastStart = line.count - marker.count
    var position = 0
    while position <= lastStart {
      guard let hit = memchr(base + position, Int32(first), lastStart - position + 1) else {
        return false
      }
      let offset = base.distance(to: UnsafeRawPointer(hit))
      if memcmp(base + offset, marker, marker.count) == 0 { return true }
      position = offset + 1
    }
    return false
  }
}

// Sem um pool por iteração, os objetos autoreleased do JSONSerialization só são
// liberados no fim do loop inteiro — eram GBs ao varrer 30 dias de transcripts.
// No Linux não existe autorelease pool.
func withAutoreleasePool<Result>(_ body: () -> Result) -> Result {
  #if canImport(ObjectiveC)
    return autoreleasepool(invoking: body)
  #else
    return body()
  #endif
}
