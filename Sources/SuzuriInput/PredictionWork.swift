import Foundation
import SuzuriCore
import os

/// Reuse live inference, including while the main thread waits for a synchronous client.
@MainActor
package final class PredictionWork {
  private let request: Request
  private let compute: @Sendable () async -> Response
  private let finished = DispatchGroup()
  private let result = OSAllocatedUnfairLock<Response?>(initialState: nil)
  private let quick = OSAllocatedUnfairLock<Response?>(initialState: nil)
  private var inference: Task<Void, Never>?
  private var previewTask: Task<Void, Never>?
  private var requested = false
  private var cancelled = false
  private var deadline: Task<Void, Never>?
  private var worker: Task<Void, Never>?
  private var started: TimeInterval?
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
    let task = Task.detached(priority: .userInitiated) { [quick] in
      let response = await preview()
      guard !Task.isCancelled else { return }
      quick.withLock { $0 = response }
    }
    inference = task
    previewTask = Task { [weak self, quick] in
      await task.value
      guard !Task.isCancelled, self?.requested == false else { return }
      if let response = quick.withLock({ $0 }) { self?.deliver?(response) }
      do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
      self?.start()
    }
  }

  package func matches(_ next: Request) -> Bool {
    !cancelled && request.sharesPrediction(with: next)
  }

  private func start() {
    guard !cancelled, worker == nil else { return }
    finished.enter()
    worker = Task.detached(priority: .userInitiated) {
      [weak self, compute, result, finished, inference] in
      await inference?.value
      guard !Task.isCancelled else {
        finished.leave()
        return
      }
      let response = await compute()
      result.withLock { $0 = response }
      finished.leave()
      guard !Task.isCancelled else { return }
      await self?.publish(response)
    }
  }

  private func publish(_ response: Response) {
    guard !cancelled, requested, let callback = deliver else { return }
    deadline?.cancel()
    if !response.provisional { deliver = nil }
    var response = response
    if let started {
      response.waitMS = (ProcessInfo.processInfo.systemUptime - started) * 1000
      Self.record(response, since: started)
      self.started = nil
    }
    callback(response)
  }

  private func fallback(allowUpdates: Bool) -> Response {
    let preview = quick.withLock { $0 }
    var response = preview ?? Response([])
    if preview == nil { response.zenz = .timeout }
    response.previewOnly = false
    response.provisional = allowUpdates && inference != nil
    if !response.provisional {
      worker?.cancel()
      inference?.cancel()
    }
    return response
  }

  package func requestMenu(timeout: Duration = .milliseconds(50)) {
    guard !cancelled, !requested else { return }
    requested = true
    started = ProcessInfo.processInfo.systemUptime
    start()
    deadline = Task { [weak self] in
      if let cached = self?.result.withLock({ $0 }) {
        self?.publish(cached)
        return
      }
      do { try await Task.sleep(for: timeout, tolerance: .zero) } catch { return }
      guard let self else { return }
      self.publish(self.result.withLock { $0 } ?? self.fallback(allowUpdates: true))
    }
  }

  // Clients without a verifiable marked range cannot accept asynchronous edits.
  package func synchronousMenu() -> Response {
    guard !cancelled else { return Response([]) }
    requested = true
    let start = ProcessInfo.processInfo.systemUptime
    self.deliver = nil
    self.start()
    _ = finished.wait(timeout: .now() + .milliseconds(50))
    var response = result.withLock { $0 } ?? fallback(allowUpdates: false)
    response.waitMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
    Self.record(response, since: start)
    return response
  }

  package func cancel() {
    cancelled = true
    deliver = nil
    deadline?.cancel()
    previewTask?.cancel()
    inference?.cancel()
    worker?.cancel()
  }

  // Process-local diagnostics. Never retain a request, reading, app or rendered output.
  private struct Sample {
    let wait: Double
    let compute: Double
    let model: Bool
    let priority: Bool
    let cached: Bool
    let ranked: Bool
    let provisional: Bool
  }
  private static var samples = [Sample]()
  private static func record(_ response: Response, since start: TimeInterval) {
    if samples.count == 100 { samples.removeFirst() }
    samples.append(
      Sample(
        wait: (ProcessInfo.processInfo.systemUptime - start) * 1000,
        compute: response.elapsedMS, model: response.usedModel, priority: response.priorityMatch,
        cached: response.cacheHits > 0, ranked: response.scoredCandidates > 0,
        provisional: response.provisional))
  }

  package static var diagnostics: [String] {
    guard !samples.isEmpty else { return ["候補表示の計測はまだありません"] }
    func times(_ values: [Double]) -> String {
      let sorted = values.sorted()
      guard !sorted.isEmpty else { return "—" }
      return String(
        format: "%.1f / %.1f ms", sorted[(sorted.count - 1) / 2],
        sorted[(sorted.count * 95 - 1) / 100])
    }
    let model = samples.filter(\.model).count
    return [
      "直近の候補表示 \(samples.count) 回（起動後）",
      "初回の Zenz 使用 \(model) · 未使用 \(samples.count-model)",
      "再評価 \(samples.filter(\.ranked).count) · キャッシュ利用 \(samples.filter(\.cached).count)",
      "個人辞書・学習一致 \(samples.filter(\.priority).count) · 暫定表示 \(samples.filter(\.provisional).count)",
      "候補待ち 中央値 / P95   " + times(samples.map(\.wait)),
      "変換処理 中央値 / P95   " + times(samples.map(\.compute).filter { $0 > 0 }),
    ]
  }
}
