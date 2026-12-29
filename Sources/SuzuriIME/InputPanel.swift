import AppKit

/// IMK owns the lifetime of a presentation, even while the host app is active.
@MainActor
final class InputPanel: NSPanel {
  private var dismissal: Task<Void, Never>?

  init() {
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: true)
    level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
    hidesOnDeactivate = false
    hasShadow = true
    isOpaque = false
    backgroundColor = .clear
    setAccessibilityElement(false)
  }

  func hide() {
    dismissal?.cancel()
    dismissal = nil
    if isVisible { orderOut(nil) }
  }

  func present(for duration: Duration? = nil) {
    dismissal?.cancel()
    dismissal = nil
    // isVisible can remain true when a panel is on another Space or obscured.
    orderFrontRegardless()
    guard let duration else { return }
    dismissal = Task { [weak self] in
      do { try await Task.sleep(for: duration) } catch { return }
      self?.hide()
    }
  }
}
