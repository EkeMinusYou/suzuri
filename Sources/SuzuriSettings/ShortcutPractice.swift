import AppKit
import SuzuriHistory
import SwiftUI

// A responder confined to the practice sheet. Avoid sending these keys through
// the system input method, dictionary or normal typing statistics.
private struct PracticePad: NSViewRepresentable {
  let receive: (NSEvent) -> Void
  final class Pad: NSView {
    var receive: ((NSEvent) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override var inputContext: NSTextInputContext? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.makeFirstResponder(self)
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func keyDown(with event: NSEvent) { receive?(event) }
  }
  func makeNSView(context: Context) -> Pad { Pad() }
  func updateNSView(_ view: Pad, context: Context) { view.receive = receive }
}

struct ShortcutPractice: View {
  @Environment(\.dismiss) private var dismiss
  let advice: Advice
  @State private var round = 0
  @State private var typed = ""
  @State private var start: TimeInterval?
  @State private var results = [[Int](), [Int]()]
  @State private var misses = [0, 0]
  private let order = [0, 1, 1, 0, 0, 1]
  private var routes: [String] { [advice.current, advice.shortcut.keys] }

  var body: some View {
    VStack(spacing: 16) {
      Text("打ち比べ · 「\(advice.shortcut.reading)」").font(.title2.bold())
      if round < order.count {
        let index = order[round]
        Text("\(round+1) / \(order.count)   " + (index == 0 ? "今の打ち方" : "提案された打ち方"))
        HStack(spacing: 0) {
          Text(typed).foregroundStyle(.green)
          Text(String(routes[index].dropFirst(typed.count)))
        }.font(.system(size: 30, weight: .medium, design: .monospaced))
          .frame(width: 420, height: 90).background(
            .quaternary, in: RoundedRectangle(cornerRadius: 12)
          )
          .overlay { PracticePad { event in handle(event) } }
        Text("表示されたキーを順に押してください。練習は統計に残りません。").font(.caption)
      } else {
        ForEach(0..<2, id: \.self) { i in
          Text("\(routes[i])    中央値 \(results[i].sorted()[1]) ms    ミス \(misses[i])回").monospaced()
        }
        Text("最初のキーから最後のキーまでの時間です。").font(.caption)
        Button("もう一度") {
          results = [[], []]
          misses = [0, 0]
          round = 0
        }
      }
      Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
    }.padding(28)
  }

  private func handle(_ event: NSEvent) {
    guard round < order.count, !event.isARepeat else { return }
    if event.keyCode == 53 {
      dismiss()
      return
    }
    let index = order[round]
    if event.keyCode == 51 {
      if !typed.isEmpty { typed.removeLast() }
      if typed.isEmpty { start = nil }
      return
    }
    guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
      let value = event.characters, value.count == 1
    else { return }
    guard routes[index].hasPrefix(typed + value) else {
      misses[index] += 1
      return
    }
    if start == nil { start = event.timestamp }
    typed += value
    if typed == routes[index] {
      results[index].append(Int(((event.timestamp - (start ?? event.timestamp)) * 1000).rounded()))
      round += 1
      start = nil
      typed = ""
    }
  }
}
