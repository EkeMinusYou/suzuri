import Accelerate
import CryptoKit
import Foundation

typealias Vector = [Float]

struct Matrix {
  let width: Int
  let rows: Int
  let type: Int
  let values: Vector

  func row(_ index: Int) -> Vector {
    Array(values[index * width..<(index + 1) * width])
  }

  func callAsFunction(_ x: Vector, expert: Int = 0) -> Vector {
    precondition(x.count == width)
    var input = x
    // Match ggml CPU's activation precision for each matrix type.
    if type == 8 {
      for i in stride(from: 0, to: width, by: 32) {
        var peak: Float = 0
        for j in i..<i + 32 { peak = max(peak, abs(x[j])) }
        if peak == 0 { continue }
        let d = peak / 127
        let scale = Float(Float16(d))
        for j in i..<i + 32 { input[j] = (x[j] / d).rounded(.toNearestOrEven) * scale }
      }
    } else if type == 1 {
      input = x.map { Float(Float16($0)) }
    }
    var y = Vector(repeating: 0, count: rows)
    values.withUnsafeBufferPointer {
      cblas_sgemv(
        CblasRowMajor, CblasNoTrans, Int32(rows), Int32(width), 1,
        $0.baseAddress! + expert * rows * width, Int32(width), input, 1, 0, &y, 1)
    }
    return y
  }
}

public enum ModelError: Error { case unsupportedGGUF, unsupportedText, overflow, incomplete }

struct Model {
  let data: Data
  var tensors = [String: Matrix]()
  var tables = [(Int, Int, Int)]()
  var bytes = [[UInt8]]()
  var ids = [[UInt8]: Int]()
  var merges = [String: Int]()
  var encoded = [UInt8: String]()
  var vocabulary = [String: Int]()

  init(_ url: URL) throws {
    guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 58_415_808 else {
      throw ModelError.unsupportedGGUF
    }
    let file = try Data(contentsOf: url)
    // Pin the entire layout, metadata and payload before reading any offsets.
    guard
      SHA256.hash(data: file).map({ String(format: "%02x", $0) }).joined()
        == "47267b1158ef284d6b1229afd96c66ac6e1c520c41f73219792c49c9381df64b"
    else { throw ModelError.unsupportedGGUF }
    data = file
    var extra = 256
    var decode = [Character: UInt8]()
    for b in UInt8.min...UInt8.max {
      var code = Int(b)
      if b < 33 || (127...160).contains(b) || b == 173 {
        code = extra
        extra += 1
      }
      let ch = Character(UnicodeScalar(code)!)
      decode[ch] = b
      encoded[b] = String(ch)
    }
    try file.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
      var pos = 8
      func number(_ count: Int = 4) -> Int {
        defer { pos += count }
        return count == 4
          ? Int(p.loadUnaligned(fromByteOffset: pos, as: UInt32.self))
          : Int(p.loadUnaligned(fromByteOffset: pos, as: UInt64.self))
      }
      func string() -> String {
        let n = number(8)
        defer { pos += n }
        return String(decoding: p[pos..<pos + n], as: UTF8.self)
      }
      let count = number(8)
      for _ in 0..<number(8) {
        let key = string()
        switch number() {
        case 8: _ = string()
        case 4, 6: pos += 4
        case 7: pos += 1
        case 9:
          let type = number()
          let n = number(8)
          if type == 8 {
            for i in 0..<n {
              let t = string()
              if key.hasSuffix(".tokens") {
                let raw = t.map { decode[$0]! }
                bytes.append(raw)
                if i >= 4 {
                  ids[raw] = i
                  vocabulary[t] = i
                }
              } else {
                merges[t] = i
              }
            }
          } else {
            pos += 4 * n
          }
        default: throw ModelError.unsupportedGGUF
        }
      }
      var entries = [(String, [Int], Int, Int)]()
      for _ in 0..<count {
        let name = string()
        let dims = (0..<number()).map { _ in number(8) }
        entries.append((name, dims, number(), number(8)))
      }
      let base = (pos + 31) / 32 * 32
      for (name, dims, type, offset) in entries {
        let start = base + offset
        let n = dims.reduce(1, *)
        let size = type == 8 ? n / 32 * 34 : n * (type == 1 ? 2 : 4)
        guard [0, 1, 8].contains(type), start + size <= p.count, (1...3).contains(dims.count) else {
          throw ModelError.unsupportedGGUF
        }
        if name.contains("engram_table") {
          tables.append((start, dims[0], dims[1]))
          continue
        }
        if name.contains("attn_qkv") || name.contains("gate_up") { continue }
        var v = Vector(repeating: 0, count: n)
        if type == 8 {
          for i in 0..<n / 32 {
            let j = start + i * 34
            let d = Float(p.load(fromByteOffset: j, as: Float16.self))
            for k in 0..<32 { v[i * 32 + k] = Float(Int8(bitPattern: p[j + 2 + k])) * d }
          }
        } else {
          for i in 0..<n {
            v[i] =
              type == 1
              ? Float(p.load(fromByteOffset: start + i * 2, as: Float16.self))
              : p.load(fromByteOffset: start + i * 4, as: Float.self)
          }
        }
        tensors[name.replacingOccurrences(of: ".weight", with: "")] = Matrix(
          width: dims[0], rows: dims.count > 1 ? dims[1] : 1, type: type, values: v)
      }
    }
  }

  func tokenize(_ text: String) throws -> [Int] {
    try text.unicodeScalars.flatMap { scalar -> [Int] in
      let raw = Array(scalar.utf8)
      if let id = ids[raw] { return [id] }
      var pieces = raw.map { encoded[$0]! }
      while pieces.count > 1 {
        var best = Int.max
        var index = 0
        for i in 1..<pieces.count {
          if let rank = merges[pieces[i - 1] + " " + pieces[i]], rank < best {
            best = rank
            index = i
          }
        }
        if best == Int.max { break }
        let tail = pieces.remove(at: index)
        pieces[index - 1] += tail
      }
      return try pieces.map {
        guard let id = vocabulary[$0] else { throw ModelError.unsupportedText }
        return id
      }
    }
  }
}
