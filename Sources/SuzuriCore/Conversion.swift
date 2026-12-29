import Foundation

public struct Variant: Codable, Sendable, Equatable {
  public let readings: [String]
  public let words: [String]
  public let joined: [Int]
  public init(parts: [Piece], exceptions: Set<Int>) {
    readings = parts.map(\.reading)
    words = parts.map(\.text)
    joined = parts.indices.filter { exceptions.contains(parts[$0].range.lowerBound) }
  }
  public init(reading: String, text: String) {
    readings = [reading]
    words = [text]
    joined = []
  }
  func restore(_ parts: [Piece]) -> [Piece]? {
    guard words.count == readings.count, !words.isEmpty else { return nil }
    var result = [Piece]()
    var start = 0
    for (reading, word) in zip(readings, words) {
      var end = start
      var value = ""
      while end < parts.count && value.count < reading.count {
        value += parts[end].reading
        end += 1
      }
      guard value == reading, end > start, !word.isEmpty else { return nil }
      let slice = Array(parts[start..<end])
      if slice.contains(where: { $0.fixed }) {
        guard word == slice.surface else { return nil }
        result += slice
      } else {
        result += slice.merged(word)
      }
      start = end
    }
    return start == parts.count ? result : nil
  }
}

public struct Converter: Sendable {
  public var words: [String: [String]] = [
    "きょう": ["今日", "京"], "あめ": ["雨", "飴"], "きょうは": ["今日は"], "あした": ["明日"], "はれ": ["晴れ"],
    "いしゃ": ["医者"], "はいしゃ": ["歯医者", "敗者"], "いく": ["行く"], "はし": ["橋", "箸", "端"],
    "かみ": ["紙", "髪", "神"],
    "つくる": ["作る", "創る"], "つかう": ["使う"], "みる": ["見る"], "かく": ["書く", "描く"], "おせわに": ["お世話に"],
    "にほんご": ["日本語"], "へんかん": ["変換"], "げんご": ["言語"], "せいせい": ["生成"], "さいと": ["サイト"],
  ]
  public var english: Set<String> = [
    "github", "swift", "push", "pull", "commit", "git", "issue", "branch", "merge", "test", "web",
    "site", "inputmethodkit", "macos", "ime", "ui", "ai", "api", "code", "review", "open", "source",
    "local", "hello", "world", "apple", "google", "python", "rust", "chatgpt", "docker", "terminal",
    "linux", "windows", "build", "server", "client", "file", "check", "update", "download",
    "install", "release", "command", "line", "url", "json", "html", "css", "javascript",
    "typescript", "react", "readme", "editor", "text", "xcode", "vim", "skk", "suzuri",
  ]
  public var casing: [String: String] = Dictionary(
    uniqueKeysWithValues: [
      "GitHub", "Swift", "InputMethodKit", "macOS", "IME", "UI", "AI", "API", "Web", "Apple",
      "Google", "Python", "Rust", "ChatGPT", "Docker", "Linux", "Windows", "URL", "JSON", "HTML",
      "CSS", "JavaScript", "TypeScript", "React", "README", "Xcode", "Vim", "SKK", "Suzuri",
    ].map { ($0.lowercased(), $0) })
  public init() {}
  private func mixed(_ job: Request) -> [Piece] {
    let keys = job.raw.map { Stroke(char: $0, literal: false) }
    let command =
      job.app.lowercased().contains("terminal") || job.app.lowercased().contains("iterm")
      || job.context.hasSuffix("$ ")
    var result = [Piece]()
    func scan(_ range: Range<Int>) {
      var start = range.lowerBound
      var i = start
      while i < range.upperBound {
        var match = ""
        var token = ""
        for c in job.raw[i..<range.upperBound].prefix(32) {
          guard c.isASCII && c.isLetter else { break }
          token.append(c)
          if english.contains(token.lowercased())
            || (command && ["cd", "cp", "ls", "mv", "cat", "rm"].contains(token))
          {
            match = token
          }
        }
        if match.isEmpty {
          i += 1
          continue
        }
        result += job.rules.parse(keys, start..<i)
        let end = i + match.count
        result.append(Piece(range: i..<end, reading: match, text: casing[match] ?? match))
        i = end
        start = i
      }
      result += job.rules.parse(keys, start..<range.upperBound)
    }
    var start = 0
    for p in job.pieces where p.fixed {
      scan(start..<p.range.lowerBound)
      result.append(p)
      start = p.range.upperBound
    }
    scan(start..<keys.count)
    return result
  }

  private func paths(_ parts: [Piece]) -> [[Piece]] {
    var paths = Array(repeating: [([Piece], Int)](), count: parts.count + 1)
    paths[0] = [([], 0)]
    for i in parts.indices {
      let best = paths[i].sorted { $0.1 > $1.1 }.prefix(6)
      paths[i] = []
      var key = ""
      for j in i..<min(i + 24, parts.count) {
        key += parts[j].reading
        let options = words[key] ?? []
        if j > i && options.isEmpty { continue }
        let src = Array(parts[i...j])
        for (path, score) in best {
          if i == j { paths[j + 1].append((path + src, score)) }
          for (rank, value) in options.prefix(5).enumerated() {
            paths[j + 1].append((path + src.merged(value), score + key.count * 8 - 1 - rank))
          }
        }
      }
    }
    return paths[parts.count].sorted { $0.1 > $1.1 }.prefix(6).map { $0.0 }
  }

  public func predict(
    _ job: Request, learned: [Variant] = [], model: (String, String) -> String? = { _, _ in nil }
  ) -> Response {
    let parts = mixed(job)
    var preferred = [Piece]()
    var alternatives = [[Piece]]()
    var pending = [Piece]()
    func flush() {
      guard !pending.isEmpty else { return }
      let reading = pending.reading
      let options = paths(pending)
      let output = model(reading, String((job.context + preferred.surface).suffix(40)))
      let best: [Piece]
      if let output, !output.isEmpty, output.count <= reading.count * 3 + 2,
        !output.contains(where: { $0.isNewline || $0.isASCII })
      {
        best = options.first { $0.surface == output } ?? pending.merged(output)
      } else {
        best = options.first ?? pending
      }
      alternatives = alternatives.map { $0 + best }
      for option in options where option.surface != best.surface && alternatives.count < 10 {
        alternatives.append(preferred + option)
      }
      preferred += best
      pending = []
    }
    for p in parts {
      if pending.count >= 96 { flush() }
      if !p.fixed
        && p.reading.unicodeScalars.allSatisfy({
          (0x3041...0x3096).contains($0.value) || $0.value == 0x30fc
        })
      {
        pending.append(p)
      } else {
        flush()
        preferred.append(p)
        for i in alternatives.indices { alternatives[i].append(p) }
      }
    }
    flush()
    var ranked = [[Piece]]()
    var exceptions = Set<Int>()
    for v in learned {
      guard let candidate = v.restore(parts) ?? v.restore(job.pieces) else { continue }
      if ranked.isEmpty {
        exceptions = Set(
          v.joined.compactMap {
            candidate.indices.contains($0) ? candidate[$0].range.lowerBound : nil
          })
      }
      ranked.append(candidate)
    }
    var response = Response(ranked + [preferred] + alternatives + [parts, job.pieces])
    response.exceptions = exceptions
    response.dictionary = words
    return response
  }
  public func reading(_ job: Request) -> String { mixed(job).reading }
}
