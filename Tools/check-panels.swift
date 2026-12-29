import AppKit

@main
struct CheckPanels {
  @MainActor
  static func main() {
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
    overlay.orderOut(nil)
    menu.orderOut(nil)
    precondition(!menu.isVisible && !overlay.isVisible)
    print("Panel check passed")
  }
}
