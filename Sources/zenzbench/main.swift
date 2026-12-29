import Foundation
import SuzuriZenz

let start = Date()
let decoder = try Decoder(url: URL(fileURLWithPath: CommandLine.arguments[1]))
print("load ms", Date().timeIntervalSince(start) * 1000)
var times = [Double]()
for i in 0..<30 {
  let input = ["キョウトデハタラク", "キョウハアメデス", "ハシ"][i % 3]
  let t = Date()
  let ids = try decoder.tokens("\u{ee00}" + input + "\u{ee01}")
  if i < 3 { print(ids) }
  let output = try decoder.decode(ids) { if i < 3 { print($0, $1) } }
  times.append(Date().timeIntervalSince(t) * 1000)
  if i < 3 { print(output) }
}
print("p50/p95 ms", times.sorted()[14], times.sorted()[28])
