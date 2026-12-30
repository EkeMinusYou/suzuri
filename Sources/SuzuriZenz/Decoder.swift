import Accelerate
import Foundation

private func norm(_ x: Vector) -> Vector {
  let s = 1 / sqrt(vDSP.sumOfSquares(x) / Float(x.count) + 1e-6)
  return vDSP.multiply(s, x)
}
private func softmax(_ x: Vector) -> Vector {
  let m = x.max()!
  let y = x.map { expf($0 - m) }
  return vDSP.multiply(1 / vDSP.sum(y), y)
}
private func sigmoid(_ x: Float) -> Float { 1 / (1 + expf(-x)) }

private struct KV {
  var keys = [Vector](), values = [Vector]()
  // Every layer and attention head uses the same angles for a position.
  private static let rotations: [[(Float, Float)]] = (0..<256).map { position in
    (0..<16).map { i in
      let angle = Float(position) * powf(10000, -Float(i * 2) / 32)
      return (cosf(angle), sinf(angle))
    }
  }

  private static func rotate(_ input: Vector, at position: Int) -> Vector {
    var x = input
    for (i, (c, s)) in rotations[position].enumerated() {
      for j in stride(from: i * 2, to: x.count, by: 32) {
        let a = x[j]
        let b = x[j + 1]
        x[j] = a * c - b * s
        x[j + 1] = a * s + b * c
      }
    }
    return x
  }

  mutating func append(_ k: Vector, _ v: Vector) {
    keys.append(Self.rotate(k, at: keys.count).map { Float(Float16($0)) })
    values.append(v.map { Float(Float16($0)) })
  }

  func attention(_ queryVector: Vector) -> Vector {
    let query = Self.rotate(queryVector, at: keys.count - 1)
    var result = Vector(repeating: 0, count: 256)
    for h in 0..<8 {
      let qi = h * 32
      let ki = h / 4 * 32
      let weights = softmax(
        keys.map { key in
          var dot: Float = 0
          for i in 0..<32 { dot += query[qi + i] * key[ki + i] }
          return dot / sqrtf(32)
        })
      for t in weights.indices {
        for j in 0..<32 { result[qi + j] += weights[t] * values[t][ki + j] }
      }
    }
    return result
  }
}

public final class Decoder {
  private let model: Model
  private var cache = Array(repeating: KV(), count: 8)
  private var prefix = [Int]()
  private var branchScores = [Vector]()
  private var promptLength = 0
  public init(url: URL) throws { model = try Model(url) }
  public func tokens(_ text: String) throws -> [Int] { try model.tokenize(text) }

  private func retrieve() -> Vector {
    func at(_ lag: Int) -> UInt32 {
      lag < prefix.count ? UInt32(prefix[prefix.count - 1 - lag]) : 6000
    }
    func marker(_ lag: Int) -> Bool { at(lag) == 203 && at(lag + 1) == 120 && at(lag + 2) == 172 }
    var skip = marker(0)
    var hash = (at(skip ? 3 : 0) + 1) &* 0x9e37_79b1
    let salts: [UInt32] = [0x85eb_ca77, 0xc2b2_ae3d, 0x27d4_eb2f]
    return model.data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
      var result = Vector()
      for (i, (start, width, rows)) in model.tables.enumerated() {
        skip = skip || marker(i + 1)
        hash ^= (at(i + (skip ? 4 : 1)) + 1) &* salts[i]
        let mixed = (hash ^ (hash >> 16)) &* 0x7feb_352d
        let slot = Int(mixed ^ (mixed >> 15)) & (rows - 1)
        for j in 0..<width {
          result.append(
            Float(p.load(fromByteOffset: start + 2 * (slot * width + j), as: Float16.self)))
        }
      }
      return result
    }
  }

  private func forward(_ id: Int, output: Bool) -> Vector {
    prefix.append(id)
    let embedding = model.tensors["token_embd"]!
    var streams = Array(repeating: embedding.row(id), count: 4).flatMap { $0 }
    for layer in 0..<8 {
      func weight(_ key: String) -> Matrix { model.tensors["blk.\(layer)." + key]! }
      for stage in ["attn", "ffn"] {
        let router = "hc_" + stage + "_router"
        let gates = vDSP.add(weight(router)(norm(streams)), weight(router + ".bias").values)
        let read = softmax(Array(gates.prefix(4)))
        var x = Vector(repeating: 0, count: 256)
        for i in 0..<4 {
          for j in 0..<256 { x[j] += read[i] * streams[i * 256 + j] }
        }
        if layer == 1 && stage == "attn" {
          let r = retrieve()
          let score =
            vDSP.dot(norm(weight("engram_query")(x)), norm(weight("engram_key")(r))) / sqrtf(32)
          x = vDSP.add(x, vDSP.multiply(2 * sigmoid(score), weight("engram_value")(r)))
        }
        x = vDSP.multiply(norm(x), weight(stage + "_norm").values)
        let delta: Vector
        if stage == "attn" {
          cache[layer].append(weight("attn_k")(x), weight("attn_v")(x))
          // For prompt tokens only the final layer's keys and values survive.
          if !output && layer == cache.count - 1 { return [] }
          let a = cache[layer].attention(weight("attn_q")(x))
          delta = weight("attn_output")(a)
        } else {
          let moe = [3, 5, 7].contains(layer)
          let suffix = moe ? "_exps" : ""
          let expert = moe ? Int(vDSP.indexOfMaximum(weight("ffn_gate_inp")(x)).0) : 0
          let gate = weight("ffn_gate" + suffix)(x, expert: expert)
          let up = weight("ffn_up" + suffix)(x, expert: expert)
          delta = weight("ffn_down" + suffix)(
            vDSP.multiply(up, gate.map { $0 * sigmoid($0) }), expert: expert)
        }
        for i in 0..<4 {
          let scale = 2 * sigmoid(gates[4 + i])
          for j in 0..<256 { streams[256 * i + j] += scale * delta[j] }
        }
      }
    }
    var mean = Vector(repeating: 0, count: 256)
    for i in streams.indices { mean[i % 256] += streams[i] * 0.25 }
    return embedding(vDSP.multiply(norm(mean), model.tensors["output_norm"]!.values))
  }

  public func decode(_ prompt: [Int], trace: ((Int, Float) -> Void)? = nil) throws -> String {
    guard !prompt.isEmpty, prompt.count < 256, prompt.allSatisfy({ (0..<6000).contains($0) }) else {
      throw ModelError.overflow
    }
    branchScores.removeAll(keepingCapacity: true)
    promptLength = prompt.count
    let shared = zip(prefix, prompt.dropLast()).prefix(while: ==).count
    rewind(to: shared)
    for token in prompt.dropFirst(shared).dropLast() {
      try Task.checkCancellation()
      _ = forward(token, output: false)
    }
    var id = prompt.last!
    var raw = [UInt8]()
    while prefix.count < 255 {
      try Task.checkCancellation()
      let scores = forward(id, output: true)
      if branchScores.count < 17 { branchScores.append(scores) }
      id = Int(vDSP.indexOfMaximum(scores).0)
      trace?(id, scores[id])
      if id == 3 {
        guard let text = String(bytes: raw, encoding: .utf8), !text.isEmpty else {
          throw ModelError.incomplete
        }
        return text
      }
      guard id >= 4 else { throw ModelError.incomplete }
      raw += model.bytes[id]
    }
    throw ModelError.incomplete
  }

  public func convert(_ reading: String, context: String = "") throws -> String {
    let kana = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
    let body = try tokens("\u{ee00}" + kana + "\u{ee01}")
    if body.count > 120 {
      guard reading.count > 1 else { throw ModelError.overflow }
      let half = reading.count / 2
      let cut =
        reading.prefix(half).lastIndex(where: { "、。！？ ".contains($0) }).map {
          reading.distance(from: reading.startIndex, to: $0) + 1
        } ?? half
      let first = try convert(String(reading.prefix(cut)), context: context)
      return try first + convert(String(reading.dropFirst(cut)), context: first)
    }
    return try decode(prompt(body, context: context))
  }

  private func rewind(to shared: Int) {
    for i in cache.indices {
      cache[i].keys.removeLast(prefix.count - shared)
      cache[i].values.removeLast(prefix.count - shared)
    }
    prefix.removeLast(prefix.count - shared)
  }

  private func prompt(_ body: [Int], context: String) throws -> [Int] {
    var left = String(context.suffix(40))
    while !left.isEmpty {
      let pre = try tokens("\u{ee02}" + left)
      if pre.count + body.count + max(32, body.count) <= 255 { return pre + body }
      left.removeFirst()
    }
    return body
  }

  private func logNormalizer(_ logits: Vector) -> Float {
    let m = vDSP.maximum(logits)
    return m + logf(vDSP.sum(vForce.exp(vDSP.add(-m, logits))))
  }

  package struct SearchBudget {
    package let width: Int
    package let candidates: Int
    package let tokens: Int
    package init(gap: Float) {
      switch gap {
      case ..<0.35: (width, candidates, tokens) = (5, 20, 56)
      case 4...: (width, candidates, tokens) = (2, 10, 24)
      default: (width, candidates, tokens) = (3, 12, 32)
      }
    }
  }

  /// A small gap anywhere along the greedy path indicates competing spellings.
  package func searchBudget(reading: String, context: String) throws -> SearchBudget {
    let kana = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
    let input = try prompt(tokens("\u{ee00}" + kana + "\u{ee01}"), context: context)
    guard promptLength == input.count, prefix.starts(with: input), !branchScores.isEmpty
    else { return .init(gap: 1) }
    var gap = Float.infinity
    for var logits in branchScores {
      let (id, first) = vDSP.indexOfMaximum(logits)
      logits[Int(id)] = -.infinity
      gap = min(gap, first - vDSP.maximum(logits))
    }
    return .init(gap: gap)
  }

  /// Expand the same prompt as the greedy pass. A branch owns its KV suffix,
  /// while Swift arrays share the immutable prefix until the next append.
  package func beam(reading: String, context: String, plan: SearchBudget = .init(gap: 1)) throws
    -> [String: Float]
  {
    guard !reading.isEmpty, reading.count <= 16 else { return [:] }
    let kana = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
    let input = try prompt(tokens("\u{ee00}" + kana + "\u{ee01}"), context: context)
    guard input.count <= 230 else { return [:] }
    if promptLength != input.count || !prefix.starts(with: input) || branchScores.isEmpty {
      _ = try decode(input)
    }
    let saved = (cache, prefix, branchScores)
    defer { (cache, prefix, branchScores) = saved }
    struct Branch {
      let state: [KV]
      let ids: [Int]
      let logits: Vector
      let score: Float
    }
    let width = plan.width
    rewind(to: input.count)
    var active = [Branch(state: cache, ids: [], logits: branchScores[0], score: 0)]
    var finished = [String: Float]()
    for depth in 0...16 {
      try Task.checkCancellation()
      var next = [(parent: Int, token: Int, score: Float)]()
      for (i, branch) in active.enumerated() {
        var logits = branch.logits
        let base = branch.score - logNormalizer(logits)
        if depth > 0,
          let text = String(bytes: branch.ids.flatMap { model.bytes[$0] }, encoding: .utf8),
          !text.isEmpty, text.count <= reading.count * 3 + 2,
          !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        {
          finished[text] = max(finished[text, default: -.infinity], base + logits[3])
        }
        guard depth < 16 else { continue }
        for id in 0...3 { logits[id] = -.infinity }
        for _ in 0..<width {
          let (index, value) = vDSP.indexOfMaximum(logits)
          next.append((i, Int(index), base + value))
          logits[Int(index)] = -.infinity
        }
      }
      let complete = finished.values.sorted(by: >)
      let floor = complete.count >= width ? complete[width - 1] : -Float.infinity
      var children = [Branch]()
      for step in next.sorted(by: { $0.score > $1.score }).prefix(width) where step.score > floor {
        try Task.checkCancellation()
        let parent = active[step.parent]
        let ids = parent.ids + [step.token]
        if ids.count < saved.2.count && saved.1.dropFirst(input.count).starts(with: ids) {
          (cache, prefix) = (saved.0, saved.1)
          rewind(to: input.count + ids.count)
          children.append(
            Branch(state: cache, ids: ids, logits: saved.2[ids.count], score: step.score))
        } else {
          cache = parent.state
          prefix = input + parent.ids
          let logits = forward(step.token, output: true)
          children.append(Branch(state: cache, ids: ids, logits: logits, score: step.score))
        }
      }
      if children.isEmpty { break }
      active = children
    }
    let top = finished.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
      .prefix(width)
    return Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value) })
  }

  /// Generate independent proposals without disturbing the contextual KV state.
  package func standaloneCandidates(_ reading: String) throws -> [String] {
    let saved = (cache, prefix, promptLength, branchScores)
    defer { (cache, prefix, promptLength, branchScores) = saved }
    let generated = try beam(reading: reading, context: "")
    return generated.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
      .map(\.key)
  }

  /// Score complete spellings including EOS. Share the reading and left context
  /// across branches, and bound extra forward passes for interactive typing.
  package func scores(
    _ words: [String], reading: String, context: String, plan: SearchBudget = .init(gap: 1)
  ) throws -> [String: Float] {
    guard words.count > 1, reading.count <= 16 else { return [:] }
    let kana = reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? reading
    let body = try tokens("\u{ee00}" + kana + "\u{ee01}")
    let input = try prompt(body, context: context)
    guard input.count <= 230, input.count == promptLength, prefix.starts(with: input),
      !branchScores.isEmpty
    else { return [:] }
    var budget = plan.tokens
    var candidates = [(String, [Int])]()
    for word in words.prefix(plan.candidates) {
      guard word.count <= 20 else { continue }
      let ids = try tokens(word)
      guard !ids.isEmpty, ids.count <= 16 else { continue }
      candidates.append((word, ids))
    }
    guard candidates.count > 1, candidates.first?.0 == words.first else { return [:] }
    // Always score the current leader, then visit the nearest branch.
    // Only new forward passes consume the budget.
    var result = [String: Float]()
    while !candidates.isEmpty {
      try Task.checkCancellation()
      let shared = candidates.map {
        zip(prefix.dropFirst(input.count), $0.1).prefix(while: ==).count
      }
      let index = result.isEmpty ? 0 : shared.firstIndex(of: shared.max()!)!
      let length = shared[index]
      let (word, ids) = candidates.remove(at: index)
      let cost = ids.count - length
      guard cost <= budget else { continue }
      budget -= cost
      rewind(to: input.count + length)
      branchScores.removeLast(branchScores.count - length - 1)
      for token in ids.dropFirst(length) {
        try Task.checkCancellation()
        branchScores.append(forward(token, output: true))
      }
      var score: Float = 0
      for (logits, id) in zip(branchScores, ids + [3]) {
        score += logits[id] - logNormalizer(logits)
      }
      result[word] = score
    }
    return result
  }
}
