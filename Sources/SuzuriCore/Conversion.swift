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
  package var corrections = [String: Float]()
  package var historyCandidates = [String]()
  public var preferences = [String: [String]]()
  public var words: [String: [String]] = [
    "きょう": ["今日", "京"], "あめ": ["雨", "飴"], "きょうは": ["今日は"], "あした": ["明日"], "はれ": ["晴れ"],
    "いしゃ": ["医者"], "はいしゃ": ["歯医者", "敗者"], "いく": ["行く"], "はし": ["橋", "箸", "端"],
    "かみ": ["紙", "髪", "神"], "へん": ["変", "辺", "編"],
    "つくる": ["作る", "創る"], "つかう": ["使う"], "みる": ["見る"], "かく": ["書く", "描く"], "おせわに": ["お世話に"],
    "にほんご": ["日本語"], "へんかん": ["変換"], "げんご": ["言語"], "せいせい": ["生成"], "さいと": ["サイト"],
  ]
  public init() {}
  private func paths(_ parts: [Piece]) -> [[Piece]] {
    // A short match alone should not outweigh a contiguous kana reading.
    let switchCost = 8
    var paths = Array(repeating: [([Piece], Int)](), count: parts.count + 1)
    paths[0] = [([], 0)]
    var prefixOnly: (path: [Piece], score: Int)?
    for i in parts.indices {
      // Keep the best spelling for each segmentation before spending slots on
      // homophones. Subsequent transitions depend on the preceding boundary.
      let ordered = paths[i].sorted { $0.1 > $1.1 }
      var seen = Set<[Range<Int>]>()
      var best = [([Piece], Int)]()
      var rest = [([Piece], Int)]()
      for item in ordered.prefix(48) {
        let spans = item.0.filter { $0.text != $0.reading }.map(\.range)
        if seen.insert(spans).inserted {
          best.append(item)
        } else if rest.count < 6 {
          rest.append(item)
        }
        if best.count == 6 { break }
      }
      best += rest.prefix(6 - best.count)
      paths[i] = []
      var key = ""
      for j in i..<min(i + 24, parts.count) {
        key += parts[j].reading
        let options = key.count == 1 ? [] : words[key] ?? []
        if j > i && options.isEmpty { continue }
        let src = Array(parts[i...j])
        for (path, score) in best {
          // Charge for switching between copied kana and dictionary spans.
          let converted = path.last.map { $0.text != $0.reading }
          if i == j {
            paths[j + 1].append((path + src, score - (converted == true ? switchCost : 0)))
          }
          // Adjacent substitutions pay the same two transitions as a kana
          // gap unless a preserved suffix already marks the boundary.
          let boundary: Int
          if let last = path.last, converted == true {
            boundary = last.text.last == last.reading.last ? switchCost / 2 : 2 * switchCost
          } else {
            // After a stem and a kana gap, require stronger evidence for another
            // substitution than for the first word following a kana prefix.
            boundary =
              path.isEmpty
              ? 0 : path.contains { $0.text != $0.reading } ? 2 * switchCost : switchCost
          }
          for (rank, value) in options.prefix(5).enumerated() where value != key {
            // An unchanged ending is not evidence for the dictionary stem.
            let suffix = zip(key.reversed(), value.reversed()).prefix(while: ==).count
            let gain = (key.count - suffix) * 6 - 5 - rank - boundary
            let candidate = path + src.merged(value)
            paths[j + 1].append((candidate, score + gain))
            // Keep a stem with an untouched kana ending outside the bounded beam.
            if i == 0, j + 1 < parts.count, gain > (prefixOnly?.score ?? Int.min) {
              prefixOnly = (candidate, gain)
            }
          }
        }
      }
    }
    if let prefixOnly, let end = prefixOnly.path.last?.range.upperBound,
      let split = parts.firstIndex(where: { $0.range.lowerBound == end })
    {
      paths[parts.count].append((prefixOnly.path + parts[split...], prefixOnly.score - switchCost))
    }
    // Give different boundaries a chance before filling the beam with homophones.
    var boundaries = Set<[Range<Int>]>()
    var distinct = [[Piece]]()
    var others = [[Piece]]()
    for (path, _) in paths[parts.count].sorted(by: {
      if $0.1 != $1.1 { return $0.1 > $1.1 }
      // Prefer fewer substitutions regardless of AZIK stroke grouping.
      return $0.0.filter { $0.text != $0.reading }.count
        < $1.0.filter { $0.text != $0.reading }.count
    }) {
      let spans = path.filter { $0.text != $0.reading }.map(\.range)
      if boundaries.insert(spans).inserted { distinct.append(path) } else { others.append(path) }
      if distinct.count == 6 { break }
    }
    return Array((distinct + others).prefix(6))
  }

  private func align(_ output: String, to parts: [Piece]) -> [Piece]? {
    let chars = Array(output)
    let hasLatin = chars.contains { $0.isASCII && $0.isLetter }
    var paths = [0: [0: [Piece]()]]
    for i in parts.indices {
      guard let starts = paths.removeValue(forKey: i) else { continue }
      var key = ""
      for j in i..<min(parts.count, i + 16) {
        key += parts[j].reading
        var values = [key] + (words[key] ?? [])
        if hasLatin {
          values.append(key.applyingTransform(.hiraganaToKatakana, reverse: false) ?? key)
        }
        for (offset, path) in starts {
          // Align a model-generated Latin run to the source kana. Preserve
          // surrounding Japanese and leave explicit Abbrev spans untouched.
          if hasLatin, offset < chars.count, chars[offset].isASCII, chars[offset].isLetter {
            let run = chars[offset...].prefix { $0.isASCII && !$0.isWhitespace }
            let end = offset + run.count
            if paths[j + 1]?[end] == nil {
              paths[j + 1, default: [:]][end] = path + Array(parts[i...j]).merged(values.last!)
            }
          }
          for value in values where chars[offset...].starts(with: value) {
            let end = offset + value.count
            if let other = paths[j + 1]?[end], other.count <= path.count + 1 { continue }
            paths[j + 1, default: [:]][end] = path + Array(parts[i...j]).merged(value)
          }
        }
      }
    }
    if let exact = paths[parts.count]?[chars.count] { return exact }
    // Recover editable kana edges around an unknown model-generated stem.
    // Never split a multi-kana rule or infer an internal kanji boundary.
    guard !hasLatin, parts.count > 1, !output.isEmpty else { return nil }
    var middle = parts[...]
    var text = output[...]
    // A prediction can repeat the final kana. Prefer the intact reading at
    // the start so deleting the extra character keeps the last input rule.
    let extendsReading = output.hasPrefix(parts.reading)
    while !extendsReading, middle.count > 1, let tail = middle.last,
      text.count > tail.reading.count,
      text.hasSuffix(tail.reading)
    {
      text = text.dropLast(tail.reading.count)
      middle = middle.dropLast()
    }
    while middle.count > 1, let head = middle.first, text.count > head.reading.count,
      text.hasPrefix(head.reading)
    {
      text = text.dropFirst(head.reading.count)
      middle = middle.dropFirst()
    }
    guard middle.count != parts.count else { return nil }
    return Array(parts[..<middle.startIndex]) + Array(middle).merged(String(text))
      + Array(parts[middle.endIndex...])
  }

  /// Reopen kana/kanji boundaries on a complete model hypothesis while keeping
  /// the rest of its sentence. Only move an edge at a real stroke boundary.
  package func neighbors(_ output: String, parts: [Piece]) -> [String] {
    guard parts.count <= 20, let aligned = align(output, to: parts), aligned.count > 1 else {
      return []
    }
    var result = [String]()
    for i in aligned.indices.dropFirst() {
      let previous = aligned[i - 1]
      let current = aligned[i]
      if previous.reading == previous.text && current.reading != current.text {
        let raw = parts.filter { previous.range.contains($0.range.lowerBound) }
        for n in 1...min(2, max(1, raw.count)) {
          let extensionText = Array(raw.suffix(n)).reading
          let key = extensionText + current.reading
          guard key.count <= 16 else { continue }
          for option in (words[key] ?? []).prefix(2) where option != key {
            let head = Array(aligned[..<i]).surface.dropLast(extensionText.count)
            result.append(String(head) + option + Array(aligned[(i + 1)...]).surface)
          }
        }
      }
      if i == aligned.count - 1 && previous.reading != previous.text
        && current.reading == current.text
        && current.reading.count <= 3
      {
        for option in (words[current.reading] ?? []).prefix(2) where option != current.text {
          var variant = aligned
          variant[i].text = option
          result.append(variant.surface)
        }
      }
    }
    return result
  }

  public func predict(
    _ job: Request, learned: [Variant] = [],
    supplemental: (String, String) -> [String] = { _, _ in [] },
    score: ([String], String, String) -> [String: Float] = { _, _, _ in [:] },
    model: (String, String) -> String? = { _, _ in nil }
  ) -> Response {
    let parts = job.pieces
    if let okuri = job.okuri {
      let exact = (words[okuri.key] ?? []).map { $0 + okuri.suffix }
      let fallback = (words[job.reading] ?? []).filter { $0.hasSuffix(okuri.suffix) }
      let dictionary = exact + fallback
      var values = learned.compactMap { $0.restore(parts)?.surface }.filter {
        $0.hasSuffix(okuri.suffix) && (dictionary.isEmpty || dictionary.contains($0))
      }
      values += (preferences[okuri.key] ?? []).map { $0 + okuri.suffix }
      var proposals = [String]()
      if let prediction = model(job.reading, job.context), prediction.hasSuffix(okuri.suffix),
        prediction.count > okuri.suffix.count, !prediction.contains(where: { $0.isASCII }),
        dictionary.isEmpty || dictionary.contains(prediction)
      {
        proposals.append(prediction)
      }
      proposals += dictionary
      var unique = Set<String>()
      proposals = proposals.filter { unique.insert($0).inserted }
      let scores = score(proposals, job.reading, job.context)
      values += proposals.sorted {
        scores[$0, default: -.infinity] > scores[$1, default: -.infinity]
      }
      values.append(job.reading)
      var seen = Set<String>()
      return Response(values.filter { seen.insert($0).inserted }.map { parts.merged($0) })
    }
    var modelLeader = ""
    var dictionaryLeader = ""
    var personalizedWinner = false
    var preferred = [Piece]()
    var alternatives = [[Piece]]()
    var pending = [Piece]()
    func flush() {
      guard !pending.isEmpty else { return }
      let reading = pending.reading
      let options = paths(pending)
      let context = String((job.context + preferred.surface).suffix(40))
      let output = model(reading, context)
      var best: [Piece]
      var latinAlternative: String?
      var localized: [Piece]?
      if let output, output.contains(where: { $0.isASCII && $0.isLetter }),
        !output.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
        output.count <= reading.count * 3 + 2
      {
        latinAlternative = output
        localized = pending.count <= 32 ? align(output, to: pending) : nil
        best = localized ?? options.first ?? pending
      } else if let output, !output.isEmpty, output.count <= reading.count * 3 + 2,
        !output.contains(where: { $0.isNewline || $0.isASCII })
      {
        best =
          options.first { $0.surface == output } ?? align(output, to: pending)
          ?? pending.merged(output)
      } else {
        best = options.first ?? pending
      }
      let original = best
      var personalized = original
      for i in best.indices {
        if let replacement = preferences[best[i].reading]?.first, !replacement.isEmpty {
          personalized[i].text = replacement
        }
      }
      var proposals = [original]
      if reading == job.reading {
        for word in historyCandidates where word != original.surface {
          proposals.append(align(word, to: pending) ?? pending.merged(word))
        }
      }
      if let latinAlternative { proposals.append(pending.merged(latinAlternative)) }
      // A preferred spelling for a fragment does not validate the surrounding segmentation.
      if personalized.surface != original.surface { proposals.append(personalized) }
      for word in supplemental(reading, context) where word != original.surface {
        proposals.append(align(word, to: pending) ?? pending.merged(word))
      }
      // Reserve room in the scoring budget for full dictionary spellings and
      // alternate boundaries before enumerating homophones of each piece.
      if output != nil {
        for word in (words[reading] ?? []).prefix(3) where word != original.surface {
          proposals.append(pending.merged(word))
        }
        proposals += options.prefix(2)
        // Mix each model-aligned stem with a kana tail and the reverse.
        // A replacement must preserve complete rule boundaries.
        if original.count > 1 {
          for cut in original.indices.dropFirst().prefix(6) {
            let edge = original[cut].range.lowerBound
            guard let split = pending.firstIndex(where: { $0.range.lowerBound == edge }) else {
              continue
            }
            let left = Array(original[..<cut])
            let right = Array(original[cut...])
            let rawLeft = Array(pending[..<split])
            let rawRight = Array(pending[split...])
            if left.surface != rawLeft.surface && right.surface != rawRight.surface {
              proposals.append(left + rawRight)
              proposals.append(rawLeft + right)
            }
            if right.surface == rawRight.surface && left.surface != rawLeft.surface {
              for word in (words[rawRight.reading] ?? []).prefix(2) where word != rawRight.reading {
                proposals.append(left + rawRight.merged(word))
              }
            }
          }
        }
      }
      for i in original.indices where original[i].text != original[i].reading {
        for word in (words[original[i].reading] ?? []).prefix(3) where word != original[i].text {
          var other = original
          other[i].text = word
          proposals.append(other)
        }
      }
      proposals += options
      proposals.append(pending)
      var seen = Set<String>()
      proposals = proposals.filter { seen.insert($0.surface).inserted }
      var scores = score(proposals.map(\.surface), reading, context)
      for word in scores.keys.sorted()
      where !word.isEmpty && !word.contains(where: { $0.isASCII })
        && seen.insert(word).inserted
      {
        proposals.append(align(word, to: pending) ?? pending.merged(word))
      }
      // The two renderings of one prediction share its rank in Japanese mode.
      if let localized, let latinAlternative {
        let value = max(
          scores[localized.surface, default: -.infinity],
          scores[latinAlternative, default: -.infinity])
        scores[localized.surface] = value
        scores[latinAlternative] = value
      }
      proposals.sort {
        scores[$0.surface, default: -.infinity] > scores[$1.surface, default: -.infinity]
      }
      // The winning rescored hypothesis may differ from the greedy and beam
      // leaders. Retain its boundary variants without giving them a score.
      if !scores.isEmpty {
        let extras = neighbors(proposals[0].surface, parts: pending).filter {
          seen.insert($0).inserted
        }
        .prefix(4).map { align($0, to: pending) ?? pending.merged($0) }
        let index = proposals.firstIndex { scores[$0.surface] == nil } ?? proposals.count
        proposals.insert(contentsOf: extras, at: max(1, index))
      }
      let unadjusted = proposals[0].surface
      modelLeader += unadjusted
      dictionaryLeader += options.first?.surface ?? reading
      if reading == job.reading && !corrections.isEmpty {
        // Never promote a spelling without a comparable model likelihood.
        for (word, adjustment) in corrections {
          if let value = scores[word], value.isFinite && value > -.greatestFiniteMagnitude {
            scores[word] = value + adjustment
          }
        }
        proposals.sort {
          scores[$0.surface, default: -.infinity] > scores[$1.surface, default: -.infinity]
        }
        personalizedWinner = proposals[0].surface != unadjusted
      }
      if reading == job.reading, let exact = preferences[reading]?.first, !exact.isEmpty {
        best = proposals.first { $0.surface == exact } ?? pending.merged(exact)
      } else {
        best = proposals[0]
      }
      alternatives = alternatives.map { $0 + best }
      for option in proposals where option.surface != best.surface && alternatives.count < 18 {
        alternatives.append(preferred + option)
      }
      preferred += best
      pending = []
    }
    for p in parts {
      if Task.isCancelled { return Response([]) }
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
        modelLeader += p.text
        dictionaryLeader += p.text
        for i in alternatives.indices { alternatives[i].append(p) }
      }
    }
    flush()
    if Task.isCancelled { return Response([]) }
    var ranked = [[Piece]]()
    var exceptions = Set<Int>()
    for v in learned {
      guard let candidate = v.restore(parts) else { continue }
      if ranked.isEmpty {
        exceptions = Set(
          v.joined.compactMap {
            candidate.indices.contains($0) ? candidate[$0].range.lowerBound : nil
          })
      }
      ranked.append(candidate)
    }
    var response = Response(ranked + [preferred] + alternatives + [parts])
    response.modelLeader = modelLeader
    response.dictionaryLeader = dictionaryLeader
    response.priorityMatch = personalizedWinner
    response.exceptions = exceptions
    response.dictionary = words
    return response
  }
}
