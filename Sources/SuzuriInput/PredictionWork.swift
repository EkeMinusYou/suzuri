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
  private var deadline: Task<Void, Never>?
  private var worker: Task<Void, Never>?
  package var deliver: ((Response) -> Void)?

  package init(_ request: Request, compute: @escaping @Sendable () async -> Response) {
    self.request = request
    self.compute = compute
    start()
  }

  package func matches(_ next: Request) -> Bool {
    request.session == next.session && request.okuri == next.okuri && request.raw == next.raw
      && request.pieces == next.pieces
      && request.context == next.context && request.app == next.app
  }

  private func start() {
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
    deadline?.cancel()
    let callback = deliver
    deliver = nil
    callback?(response)
  }

  package func requestMenu(timeout: Duration = .milliseconds(500)) {
    guard deadline == nil else { return }
    deadline = Task { [weak self] in
      do { try await Task.sleep(for: timeout) } catch { return }
      guard let self else { return }
      self.worker?.cancel()
      self.publish(self.result.withLock { $0 } ?? Response([]))
    }
  }

  // Clients without a verifiable marked range cannot accept asynchronous edits.
  package func synchronousMenu() -> Response? {
    guard finished.wait(timeout: .now() + .milliseconds(500)) == .success else { return nil }
    return result.withLock { $0 }
  }

  package func cancel() {
    deliver = nil
    deadline?.cancel()
    worker?.cancel()
  }
}
