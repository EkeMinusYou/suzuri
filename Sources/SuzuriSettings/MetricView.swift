import SuzuriHistory
import SwiftUI

enum MetricPage: String, CaseIterable {
  case rules = "規則"
  case sequences = "連続かな"
  case pairs = "キー間隔"
  case edits = "打ち直し"
  case fingers = "運指"
  case days = "日別"
  case activity = "操作・変換"
}

private func rate(_ part: Int, _ total: Int) -> String {
  total == 0
    ? "—" : (Double(part) / Double(total)).formatted(.percent.precision(.fractionLength(1)))
}

struct MetricView: View {
  let page: MetricPage
  let report: TypingReport
  @State private var length = 2
  @State private var boundary: Bool?
  @State private var byRule = false
  @State private var slow = false
  @State private var sameFinger = false
  @State private var editing = false
  @AppStorage("typingFingers") private var saved = ""

  var body: some View {
    switch page {
    case .rules: EmptyView()
    case .sequences: sequences
    case .pairs: pairs
    case .edits: edits
    case .fingers: fingers
    case .days: days
    case .activity: ActivityView(data: report.activity)
    }
  }

  private struct Entry: Identifiable {
    let id: String
    let amount: Int
    let detail: String
    init(_ name: String, _ n: Int, _ text: String) {
      id = name
      amount = n
      detail = text
    }
  }

  private func list(_ rows: [Entry]) -> some View {
    let peak = max(1, rows.map(\.amount).max() ?? 0)
    return ScrollView {
      LazyVStack(spacing: 7) {
        ForEach(rows) { row in
          HStack {
            Text(row.id).frame(width: 88, alignment: .leading)
            ProgressView(value: Double(row.amount), total: Double(peak)).progressViewStyle(.linear)
            Text(row.detail).monospacedDigit().fixedSize()
          }
        }
      }.padding(10)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
      .overlay { if rows.isEmpty { Text("対象のデータがありません").foregroundStyle(.secondary) } }
  }

  @ViewBuilder private var sequences: some View {
    Picker("文字数", selection: $length) {
      ForEach(2...4, id: \.self) { Text("\($0)文字").tag($0) }
    }.pickerStyle(.segmented)
    let values = report.sequences.filter { $0.key.count == length }
    let total = values.values.reduce(0, +)
    let sorted = values.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
    list(
      sorted.prefix(200).map {
        Entry($0.key, $0.value, "\($0.value)回  ·  " + rate($0.value, total))
      })
    Text("全\(values.count)種類・\(total)回の上位200件。重なる並びも数えます。").font(.caption)
  }

  @ViewBuilder private var pairs: some View {
    let mapping = Fingering(saved.components(separatedBy: "\n"))
    HStack {
      Picker("", selection: $boundary) {
        Text("全区間").tag(nil as Bool?)
        Text("規則内").tag(false as Bool?)
        Text("規則間").tag(true as Bool?)
      }.labelsHidden().pickerStyle(.segmented)
      if mapping != nil { Toggle("同指別キー", isOn: $sameFinger) }
      Toggle("遅い順（30回以上）", isOn: $slow)
    }
    let values = report.pairs.compactMap { pair, data -> Entry? in
      if sameFinger, let mapping {
        guard let a = pair.first, let b = pair.last, a != b,
          let finger = mapping.map[a], finger == mapping.map[b]
        else { return nil }
      }
      let d = data.distribution(across: boundary)
      guard d.count > 0, !slow || d.count >= 30 else { return nil }
      let label = pair.map { $0 == " " ? "␣" : String($0) }.joined(separator: " → ")
      return Entry(
        label, slow ? d.median : d.count, "\(d.count)回   中央 \(d.median) ms   P90 \(d.p90) ms")
    }
    list(values.sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount })
    Text("500 ms 超を除外。P90 は観測の90%が収まる時間です。").font(.caption)
  }

  @ViewBuilder private var edits: some View {
    Picker("", selection: $byRule) {
      Text("キー別").tag(false)
      Text("変換中のかな規則別").tag(true)
    }.labelsHidden().pickerStyle(.segmented)
    let completed =
      byRule
      ? report.completed
      : Dictionary(uniqueKeysWithValues: report.keys.map { (String($0.key), $0.value) })
    let edited =
      byRule
      ? report.replaced
      : Dictionary(uniqueKeysWithValues: report.corrections.map { (String($0.key), $0.value) })
    let keys = Set(completed.keys).union(edited.keys)
    let count = edited.values.reduce(0, +)
    let total = completed.values.reduce(0, +) + count
    Text("打ち直し \(count)回 / \(total)回  ·  " + rate(count, total))
    let values = keys.map { key -> Entry in
      let n = edited[key] ?? 0
      let attempts = n + (completed[key] ?? 0)
      return Entry(
        key == " " ? "␣" : key, attempts, "\(attempts)回   打ち直し \(n)回   " + rate(n, attempts))
    }
    list(values.sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount })
    Text(byRule ? "変換中の1かなを削除し、500 ms 以内に打ち直した場合の目安です。" : "未確定の1打鍵を削除し、500 ms 以内に打ち直した場合の目安です。")
      .font(.caption)
  }

  @ViewBuilder private var days: some View {
    let rows = report.daily.sorted { $0.key < $1.key }.map { offset, day -> Entry in
      let date = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
      let label = date.formatted(.dateTime.month().day().weekday())
      return Entry(
        label, day.strokes,
        "\(day.kana)かな   \(day.strokes)打鍵   \(day.strokes * 1000 / max(1,day.kana))打鍵/千かな")
    }
    list(rows)
  }

  @ViewBuilder private var fingers: some View {
    let groups = saved.components(separatedBy: "\n")
    let mapping = Fingering(groups)
    HStack {
      Button("担当指を設定…") { editing = true }
      if let mapping {
        let load = mapping.load(report)
        Text("割当済み \(load.mapped) / \(report.keys.values.reduce(0,+)) 打鍵  ·  連続 \(load.pairs) 組")
      }
    }.sheet(isPresented: $editing) {
      FingerEditor(saved: $saved, groups: mapping == nil ? Array(repeating: "", count: 10) : groups)
    }
    if let mapping {
      let load = mapping.load(report)
      let left = load.fingers.prefix(5).reduce(0, +)
      Text(
        "左 \(rate(left, load.mapped))    右 \(rate(load.mapped-left, load.mapped))    左右交互 \(rate(load.alternate, load.pairs))    同指別キー \(rate(load.sameFinger, load.pairs))    同キー \(rate(load.repeated, load.pairs))"
      ).font(.caption)
      list(
        load.fingers.enumerated().map { i, n in
          Entry(Fingering.names[i], n, "\(n)打鍵  ·  " + rate(n, load.mapped))
        })
    } else {
      Spacer()
      Text("キーを押す指を設定すると、左右の偏りと同指連打率を確認できます。").foregroundStyle(.secondary)
      Spacer()
    }
  }
}

private struct FingerEditor: View {
  @Environment(\.dismiss) private var dismiss
  @Binding var saved: String
  @State var groups: [String]
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("担当指の設定").font(.headline)
      Text("各指で入力する文字を区切らず入力してください。空白も1キーです。\n未割り当てのキーは除外します。保存すると過去の統計にも反映します。")
      Grid(alignment: .leading) {
        ForEach(0..<5, id: \.self) { i in
          GridRow {
            ForEach([i, 9 - i], id: \.self) { j in
              Text(Fingering.names[j])
              TextField("", text: $groups[j]).frame(width: 126)
            }
          }
        }
      }
      if Fingering(groups) == nil && !groups.joined().isEmpty {
        Text("同じキーを複数回指定できません。").foregroundStyle(.red)
      }
      HStack {
        Button("QWERTY の例") {
          groups = [
            "1qaz", "2wsx", "3edc", "45rftgvb", "", "", "67yhnujm", "8ik,", "9ol.", "0p;/-",
          ]
        }
        Button("クリア") { groups = Array(repeating: "", count: 10) }
        Spacer()
        Button("キャンセル") { dismiss() }
        Button("保存") {
          saved = groups.joined(separator: "\n")
          dismiss()
        }
        .disabled(!groups.joined().isEmpty && Fingering(groups) == nil)
      }
    }.padding(22)
  }
}
