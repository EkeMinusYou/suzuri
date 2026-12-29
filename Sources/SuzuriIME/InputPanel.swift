import AppKit

/// IMK owns the lifetime of a presentation, even while the host app is active.
@MainActor
final class InputPanel: NSPanel {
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

  func present() {
    // isVisible can remain true when a panel is on another Space or obscured.
    orderFrontRegardless()
  }
}
