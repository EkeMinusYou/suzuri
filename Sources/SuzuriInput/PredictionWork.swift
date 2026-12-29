import Foundation
import SuzuriCore
import os

/// One prediction per draft. Only an explicit menu request may wait for the worker.
@MainActor
package final class PredictionWork {
  private let request: Request
  private let compute: @Sendable () async -> Response
  private let finished = DispatchGroup()
  private let result = OSAllocatedUnfairLock<Response?>(initialState: nil)
  private var delay: Task<Void, Never>?
  private var worker: Task<Void, Never>?
  package var deliver: ((Response) -> Void)?

  package init(_ request: Request, compute: @escaping @Sendable () async -> Response) {
    self.request = request
    self.compute = compute
    delay = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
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
    delay?.cancel()
    finished.enter()
    worker = Task.detached(priority: .userInitiated) { [weak self, compute, result, finished] in
      let response = await compute()
      result.withLock { $0 = response }
      finished.leave()
      guard !Task.isCancelled else { return }
      await self?.publish(response)
    }
  }

  private func publish(_ response: Response) { deliver?(response) }

  package func forMenu(timeout: DispatchTimeInterval = .milliseconds(40)) -> Response? {
    start()
    guard finished.wait(timeout: .now() + timeout) == .success else { return nil }
    return result.withLock { $0 }
  }

  package func cancel() {
    deliver = nil
    delay?.cancel()
    worker?.cancel()
  }
}
