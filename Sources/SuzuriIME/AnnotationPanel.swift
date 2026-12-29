import AppKit
import SuzuriHistory

@MainActor
final class AnnotationPanel {
  private let window = NSPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: true)
  private let scroll = NSScrollView()
  private let label = NSTextField(wrappingLabelWithString: "")

  init() {
    window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
    window.hasShadow = true
    window.backgroundColor = .clear
    window.isOpaque = false
    let background = NSVisualEffectView()
    background.material = .popover
    background.state = .active
    background.wantsLayer = true
    background.layer?.cornerRadius = 10
    background.layer?.masksToBounds = true
    window.contentView = background
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    label.isSelectable = false
    label.maximumNumberOfLines = 0
    scroll.documentView = label
    background.addSubview(scroll)
  }

  func hide() {
    if window.isVisible { window.orderOut(nil) }
    label.stringValue = ""
  }

  static func content(_ entry: DictionaryEntry) -> NSAttributedString {
    let result = NSMutableAttributedString()
    func append(_ text: String, _ font: NSFont, _ color: NSColor) {
      result.append(
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
    }
    append(entry.word, .systemFont(ofSize: 16, weight: .semibold), .labelColor)
    if entry.reading != entry.word {
      append("  " + entry.reading, .systemFont(ofSize: 13), .secondaryLabelColor)
    }
    for (name, text) in [
      ("個人辞書", entry.personal), ("SKK-JISYO.L", entry.skk),
      ("システム辞書", entry.definition),
    ] {
      guard let text, !text.isEmpty else { continue }
      append("\n\n" + name + "\n", .systemFont(ofSize: 11, weight: .medium), .secondaryLabelColor)
      append(text, .systemFont(ofSize: 13), .labelColor)
    }
    return result
  }

  func show(_ entry: DictionaryEntry, beside anchor: NSRect, in screen: NSRect) {
    guard entry.hasContent else {
      hide()
      return
    }
    let right = screen.maxX - anchor.maxX - 6
    let left = anchor.minX - screen.minX - 6
    let side = max(right, left) >= 220
    let width = min(320, side ? max(right, left) : screen.width)
    let below = anchor.minY - screen.minY - 6
    let above = screen.maxY - anchor.maxY - 6
    let limit = min(300, side ? screen.height : max(below, above))
    guard width >= 120, limit >= 70 else {
      hide()
      return
    }
    let content = Self.content(entry)
    let innerWidth = width - 30
    let measured = content.boundingRect(
      with: NSSize(width: innerWidth, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading])
    let height = ceil(measured.height) + 8
    let size = NSSize(width: width, height: min(limit, height + 20))
    let x =
      side
      ? (right >= width ? anchor.maxX + 6 : anchor.minX - width - 6)
      : min(anchor.minX, screen.maxX - width)
    let y =
      side
      ? max(screen.minY, anchor.maxY - size.height)
      : (below >= size.height ? anchor.minY - size.height - 6 : anchor.maxY + 6)
    let sameWord = label.attributedStringValue.isEqual(to: content)
    window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: false)
    scroll.frame = NSRect(x: 14, y: 10, width: width - 20, height: size.height - 20)
    label.preferredMaxLayoutWidth = innerWidth
    label.attributedStringValue = content
    label.frame = NSRect(x: 0, y: 0, width: innerWidth, height: height)
    if !sameWord { label.scrollToVisible(NSRect(x: 0, y: 0, width: 1, height: 1)) }
    if !window.isVisible { window.orderFrontRegardless() }
  }
}
