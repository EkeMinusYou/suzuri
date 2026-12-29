import AppKit

@main
struct CheckPanels {
  @MainActor
  static func main() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let menu = InputPanel()
    let view = CandidateView()
    menu.contentView = view
    let overlay = InputPanel()
    for panel in [menu, overlay] {
      panel.alphaValue = 0
      panel.ignoresMouseEvents = true
      precondition(!panel.hidesOnDeactivate && panel.styleMask.contains(.nonactivatingPanel))
      precondition(panel.collectionBehavior.contains([.moveToActiveSpace, .fullScreenAuxiliary]))
    }
    let size = view.configure(
      candidates: ["今日", "京"], selected: 0, pageSize: 9, message: "", isError: false,
      maxWidth: 500)
    precondition(size.width > 0 && size.height > 0)
    for panel in [menu, overlay] {
      panel.setContentSize(size)
      panel.present()
      precondition(panel.isVisible && !panel.isKeyWindow)
    }
    precondition(view.bounds.size == size)
    func inFront(_ a: NSWindow, _ b: NSWindow) -> Bool {
      let windows = NSWindow.windowNumbers(options: []) ?? []
      guard let i = windows.firstIndex(of: NSNumber(value: a.windowNumber)),
        let j = windows.firstIndex(of: NSNumber(value: b.windowNumber)) else { return false }
      return i < j
    }
    precondition(inFront(overlay, menu))
    menu.present()
    precondition(inFront(menu, overlay))
    precondition(menu.isVisible && !menu.isKeyWindow)
    overlay.hide()
    menu.hide()
    precondition(!menu.isVisible && !overlay.isVisible)
    for message in ["A", "あ"] {
      let badge = view.configure(
        candidates: [], selected: 0, pageSize: 9, message: message, isError: false, maxWidth: 500)
      precondition(badge.width < size.width && badge.height < size.height)
      menu.setContentSize(badge)
      menu.present(for: .milliseconds(40))
      precondition(menu.isVisible && !menu.isKeyWindow)
      try await Task.sleep(for: .milliseconds(120))
      precondition(!menu.isVisible)
    }
    // A previous badge must never dismiss a replacement candidate list.
    menu.present(for: .milliseconds(40))
    menu.present()
    try await Task.sleep(for: .milliseconds(120))
    precondition(menu.isVisible)
    menu.hide()
    print("Panel check passed")
  }
}
