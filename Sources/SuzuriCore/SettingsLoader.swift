import Darwin
import Foundation

/// A snapshot spans all three files. A parse error must never mix old rules with new bindings.
public struct SettingsLoader {
  private let folder: URL
  private var valid: Snapshot?
  private var lastRead: [Stamp]?
  private var resolved: (app: String, settings: Settings)?
  public private(set) var diagnostic: String?

  public init(folder: URL) {
    self.folder = folder
  }

  private struct Stamp: Equatable {
    let file: URL
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanos: Int

    static func read(_ url: URL) throws -> Self? {
      var info = stat()
      guard stat(url.path, &info) == 0 else {
        if errno == ENOENT { return nil }
        throw ConfigurationError(url.lastPathComponent, 1, "Cannot inspect file")
      }
      guard info.st_mode & S_IFMT == S_IFREG else {
        throw ConfigurationError(url.lastPathComponent, 1, "Expected a regular file")
      }
      return Self(
        file: url, inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
        nanos: info.st_mtimespec.tv_nsec)
    }
  }

  private struct Snapshot {
    let rules: Rules
    let config: String
    let bindings: String
    func resolve(_ app: String) throws -> Settings {
      try Settings(rules: rules, app: app, config: config, bindings: bindings)
    }
  }

  mutating func load(app: String) throws -> Settings {
    func stamp(_ name: String) throws -> Stamp? {
      try Stamp.read(folder.appendingPathComponent(name))
    }
    guard let kana = try stamp("kana-rule.conf"), kana.size > 0 else {
      throw ConfigurationError("kana-rule.conf", 1, "Missing or empty file in ~/.config/suzuri")
    }
    let config = try stamp("config.toml")
    let bindings = try stamp("keybindings.toml")
    let stamps = [kana, config, bindings].compactMap { $0 }
    if lastRead == stamps, let resolved, resolved.app == app { return resolved.settings }
    func read(_ stamp: Stamp?) throws -> String {
      guard let stamp else { return "" }
      do { return try String(contentsOf: stamp.file, encoding: .utf8) } catch {
        throw ConfigurationError(stamp.file.lastPathComponent, 1, "Cannot read UTF-8")
      }
    }
    let candidate = try Snapshot(
      rules: Rules(read(kana)), config: read(config), bindings: read(bindings))
    let settings = try candidate.resolve(app)
    lastRead = stamps
    valid = candidate
    resolved = (app, settings)
    return settings
  }

  public mutating func refresh(app: String) -> Settings {
    do {
      let settings = try load(app: app)
      diagnostic = nil
      return settings
    } catch {
      diagnostic = String(describing: error)
      if let valid, let settings = try? valid.resolve(app) { return settings }
      // Do not enable learning when the user's privacy settings could not be read.
      let file = folder.appendingPathComponent("kana-rule.conf")
      let fallback = try? Rules(String(contentsOf: file, encoding: .utf8))
      var settings = Settings(rules: fallback ?? (try! Rules("")))
      settings.learning = false
      return settings
    }
  }
}
