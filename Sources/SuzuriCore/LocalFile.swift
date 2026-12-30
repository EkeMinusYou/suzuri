import Darwin
import Foundation

// Keep local history and preferences private even when an older file was 0644.
package func restrictLocalFile(_ url: URL) throws {
  guard fchmodat(AT_FDCWD, url.path, 0o600, AT_SYMLINK_NOFOLLOW) == 0 else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
