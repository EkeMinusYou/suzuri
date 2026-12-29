import Foundation

let cases = try String(contentsOfFile: "Tools/quality.tsv", encoding: .utf8).split(separator: "\n")
  .map {
    $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
  }
let prompts = cases.map { row in
  let kana = row[1].unicodeScalars.map { scalar in
    String((0x3041...0x3096).contains(scalar.value) ? UnicodeScalar(scalar.value + 96)! : scalar)
  }.joined()
  return (row[0].isEmpty ? "" : "\u{ee02}" + row[0]) + "\u{ee00}" + kana + "\u{ee01}\n"
}.joined()
for model in CommandLine.arguments.dropFirst() {
  let process = Process()
  let input = Pipe()
  let output = Pipe()
  process.executableURL = URL(fileURLWithPath: ".build/compare")
  process.arguments = [model]
  process.standardInput = input
  process.standardOutput = output
  try process.run()
  try input.fileHandleForWriting.write(contentsOf: Data(prompts.utf8))
  try input.fileHandleForWriting.close()
  let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    .split(separator: "\n")
  process.waitUntilExit()
  guard process.terminationStatus == 0, lines.count == cases.count else { exit(1) }
  var times = [Double]()
  var correct = 0
  for (row, line) in zip(cases, lines) {
    let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
    guard fields.count == 2, let ms = Double(fields[0]) else { exit(1) }
    times.append(ms)
    if row[2] == fields[1] { correct += 1 }
    print(row.joined(separator: "\t"), fields[1], separator: "\t")
  }
  let warm = times.dropFirst().sorted()
  let median = (warm[warm.count / 2] + warm[(warm.count - 1) / 2]) / 2
  print(model, correct, "/", times.count, "warm ms p50/p95", median, warm[warm.count * 95 / 100])
}
