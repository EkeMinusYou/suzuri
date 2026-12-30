import Foundation

package enum UpdateFrequency: String, CaseIterable, Sendable {
  case off, daily, weekly, monthly
  package var interval: [String: Int] {
    var result = ["Hour": 12, "Minute": 0]
    if self == .weekly { result["Weekday"] = 1 }
    if self == .monthly { result["Day"] = 1 }
    return result
  }
}

package struct UpdateSchedule: Sendable {
  let folder: URL
  let executable: URL

  package init(
    folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/LaunchAgents"), executable: URL
  ) {
    self.folder = folder
    self.executable = executable
  }
  func agent(_ id: String) -> URL {
    folder.appendingPathComponent("com.ekeminusyou.suzuri.dictionary-update." + id + ".plist")
  }
  package func frequency(_ id: String) throws -> UpdateFrequency {
    let file = agent(id)
    guard FileManager.default.fileExists(atPath: file.path) else { return .off }
    guard
      let data = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: file), format: nil) as? [String: Any],
      let interval = data["StartCalendarInterval"] as? [String: Int],
      let frequency = UpdateFrequency.allCases.first(where: {
        $0 != .off && $0.interval == interval
      })
    else { throw Failure("Invalid update schedule") }
    return frequency
  }

  package func set(_ frequency: UpdateFrequency, for id: String) throws {
    try set(frequency, for: id) { try run("/bin/launchctl", $0) }
  }

  func set(_ frequency: UpdateFrequency, for id: String, launch: ([String]) throws -> Void) throws {
    guard StandardDictionary(rawValue: id) != nil || UUID(uuidString: id) != nil else {
      throw Failure("Invalid dictionary ID")
    }
    let domain = "gui/\(getuid())"
    let file = agent(id)
    let fm = FileManager.default
    let old = fm.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    if old == nil && frequency == .off { return }
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let job: [String: Any] = [
      "Label": file.deletingPathExtension().lastPathComponent,
      "ProgramArguments": [executable.path, "--update-dictionary", id],
      "StartCalendarInterval": frequency.interval, "ProcessType": "Background", "Nice": 15,
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
    let bootstrap = ["bootstrap", domain, file.path]
    if old != nil { try launch(["bootout", domain, file.path]) }
    do {
      if frequency == .off {
        try fm.removeItem(at: file)
        return
      }
      try data.write(to: file, options: .atomic)
      try launch(bootstrap)
    } catch {
      if let old {
        try old.write(to: file, options: .atomic)
        try launch(bootstrap)
      } else {
        try? fm.removeItem(at: file)
      }
      throw error
    }
  }
}
