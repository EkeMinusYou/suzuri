import Foundation
import SuzuriDictionary

umask(0o077)
let args = Array(CommandLine.arguments.dropFirst())
do {
  if args.first == "index", args.count == 3 || args.count == 4 {
    try buildIndex(
      URL(fileURLWithPath: args[1]), output: URL(fileURLWithPath: args[2]),
      extras: args.count == 4 ? URL(fileURLWithPath: args[3]) : nil)
  } else {
    try command(args.count == 1 ? args[0] : "")
  }
} catch {
  FileHandle.standardError.write(Data("Dictionary operation failed: \(error)\n".utf8))
  exit(1)
}
