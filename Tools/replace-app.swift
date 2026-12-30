import AppKit
import Carbon
import Darwin

let identifier = "com.ekeminusyou.inputmethod.Suzuri"
let files = FileManager.default

func fail(_ reason: String) -> Never {
  FileHandle.standardError.write(Data((reason + "\n").utf8))
  exit(1)
}

func inactive() -> Bool {
  guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
    let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
  else { return false }
  let name = Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
  return !name.isEmpty && !name.contains(identifier)
}

guard CommandLine.arguments.count == 3 else { fail("Expected a staged and installed app") }
let staged = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let installed = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
let local = files.homeDirectoryForCurrentUser.appendingPathComponent(
  "Library/Input Methods/Suzuri.app")
for url in [staged, installed] {
  guard url.lastPathComponent == "Suzuri.app",
    (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
    Bundle(url: url)?.bundleIdentifier == identifier,
    Bundle(url: url)?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") == nil
  else { fail("Refusing to replace a symlink, release build or unrelated app: \(url.path)") }
}
let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
  $0.bundleURL?.standardizedFileURL.path == installed.path
}
guard renamex_np(staged.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
  perror("Cannot exchange apps")
  exit(1)
}
print("Installed \(installed.path). Backup: \(staged.path)")
guard installed.path == local.path, !running.isEmpty else { exit(0) }
// Never change the input source or terminate a selected input method.
if !inactive() {
  print("Switch away from Suzuri within 60 seconds to restart it safely.")
  let until = ProcessInfo.processInfo.systemUptime + 60
  while !inactive() && ProcessInfo.processInfo.systemUptime < until {
    Thread.sleep(forTimeInterval: 0.5)
  }
}
for app in running where !app.isTerminated {
  guard inactive(), app.terminate() else {
    print("Current session left running. The new build will load on the next launch.")
    exit(0)
  }
}
for _ in 0..<50 where running.contains(where: { !$0.isTerminated }) {
  RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
}
guard running.allSatisfy(\.isTerminated) else {
  print("Waiting for the previous session to exit. No forced restart.")
  exit(0)
}
let open = Process()
open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
open.arguments = ["-g", installed.path]
try open.run()
open.waitUntilExit()
exit(open.terminationStatus)
