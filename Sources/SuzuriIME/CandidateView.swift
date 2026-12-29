import AppKit

/// One nonactivating panel for candidate pages, mode indicators and errors.
@MainActor
final class CandidateView: NSView {
  private var list = false
  private var rows = [String]()
  private var highlight = 0
  private var footer = ""
  private var isError = false
  private let rowHeight: CGFloat = 25
  private let font = NSFont.systemFont(ofSize: 14)
  private let small = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
  override var isFlipped: Bool { true }

  func configure(
    candidates: [String], selected: Int, pageSize: Int, message: String,
    isError: Bool, maxWidth: CGFloat
  ) -> NSSize {
    let page = selected / pageSize
    list = !candidates.isEmpty
    rows = list ? Array(candidates.dropFirst(page * pageSize).prefix(pageSize)) : [message]
    highlight = selected % pageSize
    footer = candidates.count > pageSize ? "\(page + 1) / \((candidates.count + pageSize - 1) / pageSize)" : ""
    self.isError = isError
    let widest = rows.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    needsDisplay = true
    return NSSize(
      width: min(maxWidth, max(list ? 158 : 36, ceil(widest) + (list ? 54 : 24))),
      height: rowHeight * CGFloat(rows.count) + (footer.isEmpty ? 10 : 34))
  }

  override func draw(_ dirtyRect: NSRect) {
    let frame = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
    NSColor.controlBackgroundColor.setFill()
    frame.fill()
    NSColor.separatorColor.setStroke()
    frame.stroke()
    func label(
      _ text: String, _ face: NSFont, _ color: NSColor, _ rect: NSRect,
      alignment: NSTextAlignment = .left
    ) {
      let style = NSMutableParagraphStyle()
      style.alignment = alignment
      style.lineBreakMode = .byTruncatingMiddle
      let h = ceil(face.ascender - face.descender + face.leading)
      let box = NSRect(x: rect.minX, y: floor(rect.midY - h / 2), width: rect.width, height: h + 2)
      (text as NSString).draw(
        in: box,
        withAttributes: [
          .font: face, .foregroundColor: color, .paragraphStyle: style,
        ])
    }
    for (index, text) in rows.enumerated() {
      let row = NSRect(
        x: 5, y: 5 + CGFloat(index) * rowHeight, width: bounds.width - 10, height: rowHeight)
      let selected = list && index == highlight
      if selected {
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: row, xRadius: 5, yRadius: 5).fill()
      }
      if list {
        label(
          String(index + 1), small,
          selected ? .alternateSelectedControlTextColor : .secondaryLabelColor,
          NSRect(x: 8, y: row.minY, width: 20, height: rowHeight), alignment: .center)
      }
      let color: NSColor =
        selected
        ? .alternateSelectedControlTextColor
        : (isError ? .systemRed : (list ? .labelColor : .secondaryLabelColor))
      let x: CGFloat = list ? 34 : 12
      label(
        text, font, color,
        NSRect(x: x, y: row.minY, width: bounds.width - x - 12, height: rowHeight),
        alignment: !list && !isError ? .center : .left)
    }
    if !footer.isEmpty {
      NSColor.separatorColor.setFill()
      NSRect(x: 10, y: bounds.height - 26, width: bounds.width - 20, height: 1).fill()
      label(
        footer, small, .secondaryLabelColor,
        NSRect(x: 10, y: bounds.height - 25, width: bounds.width - 22, height: 23),
        alignment: .right)
    }
  }
}
