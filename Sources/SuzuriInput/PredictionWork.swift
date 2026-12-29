import Foundation
import SuzuriCore
import os

/// Reuse the live prediction and bound the wait for an explicit menu.
@MainActor
package final class PredictionWork {
  private let request: Request
  private let compute: @Sendable () async -> Response
  private let finished = DispatchGroup()
  private let result = OSAllocatedUnfairLock<Response?>(initialState: nil)
  private var previewTask: Task<Void, Never>?
  private var requested = false
  private var deadline: Task<Void, Never>?
  private var worker: Task<Void, Never>?
  package var deliver: ((Response) -> Void)?

  package init(
    _ request: Request, preview: (@Sendable () async -> Response)? = nil,
    compute: @escaping @Sendable () async -> Response
  ) {
    self.request = request
    self.compute = compute
    guard let preview else {
      start()
      return
    }
    previewTask = Task { [weak self] in
      let result = await preview()
      guard !Task.isCancelled, self?.requested == false else { return }
      self?.deliver?(result)
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      self?.start()
    }
  }

  package func matches(_ next: Request) -> Bool {
    request.session == next.session && request.okuri == next.okuri && request.raw == next.raw
      && request.pieces == next.pieces
      && request.context == next.context && request.app == next.app
  }

  private func start() {
    guard worker == nil else { return }
    finished.enter()
    worker = Task.detached(priority: .userInitiated) { [weak self, compute, result, finished] in
      let response = await compute()
      result.withLock { $0 = response }
      finished.leave()
      guard !Task.isCancelled else { return }
      await self?.publish(response)
    }
  }

  private func publish(_ response: Response) {
    guard requested else { return }
    deadline?.cancel()
    let callback = deliver
    deliver = nil
    callback?(response)
  }

  package func requestMenu(timeout: Duration = .milliseconds(500)) {
    guard !requested else { return }
    requested = true
    start()
    deadline = Task { [weak self] in
      if let cached = self?.result.withLock({ $0 }) {
        self?.publish(cached)
        return
      }
      do { try await Task.sleep(for: timeout) } catch { return }
      guard let self else { return }
      self.worker?.cancel()
      self.publish(self.result.withLock { $0 } ?? Response([]))
    }
  }

  // Clients without a verifiable marked range cannot accept asynchronous edits.
  package func synchronousMenu() -> Response? {
    requested = true
    start()
    guard finished.wait(timeout: .now() + .milliseconds(500)) == .success else { return nil }
    return result.withLock { $0 }
  }

  package func cancel() {
    deliver = nil
    deadline?.cancel()
    previewTask?.cancel()
    worker?.cancel()
  }
}
