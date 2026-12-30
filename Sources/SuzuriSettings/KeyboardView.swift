import SuzuriCore
import SuzuriHistory
import SwiftUI

private func label(_ ch: Character) -> String { ch == " " ? "␣" : String(ch) }

private struct Board<Content: View>: View {
  let profile: KeyboardProfile
  @ViewBuilder var cap: (Character) -> Content
  var body: some View {
    let positions = profile.positions
    let extent = (positions.values.map(\.x).max() ?? 1) + 1
    GeometryReader { bounds in
      let unit = min(bounds.size.width / extent, 55)
      let origin = (bounds.size.width - extent * unit) / 2
      ForEach(Array(profile.rows.joined()), id: \.self) { key in
        if let p = positions[key] {
          cap(key)
            .frame(width: unit - 4, height: 42)
            .position(x: origin + (p.x + 0.5) * unit, y: p.y * 46 + 22)
        }
      }
    }.frame(height: CGFloat(profile.rows.count) * 46)
  }
}

struct KeyboardView: View {
  let profile: KeyboardProfile
  let heat: Heatmap
  let report: TypingReport
  let configured: Bool
  @State private var mode = Heatmap.Mode.frequency
  @State private var selected: Character?
  @State private var incoming = false

  var body: some View {
    let values = heat.keys.compactMapValues { $0.value(mode) }
    let peak = values.values.max() ?? 0
    let links = heat.pairs.filter { pair in
      guard let selected else { return false }
      return (incoming ? pair.pair.last : pair.pair.first) == selected
    }
    VStack(alignment: .leading, spacing: 10) {
      Picker("", selection: $mode) {
        ForEach(Heatmap.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.labelsHidden().pickerStyle(.segmented)
      HStack {
        Text(profile.shape.rawValue + (profile.confirmed ? " · 設定済み" : " · QWERTY（推定）"))
        Spacer()
        Text("配置上の打鍵 \(heat.located) / \(heat.measured)")
        Text("少")
        ForEach(1...5, id: \.self) { i in
          RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(Double(i) / 5)).frame(
            width: 15, height: 10)
        }
        Text("多  ·  — 未観測・対象外")
      }.font(.caption).foregroundStyle(.secondary)
      Board(profile: profile) { key in
        let value = values[key]
        let strength = value.map { sqrt($0 / max(peak, 0.001)) } ?? 0
        let related = links.contains { (incoming ? $0.pair.first : $0.pair.last) == key }
        Button {
          selected = selected == key ? nil : key
        } label: {
          VStack(spacing: 1) {
            Text(label(key)).font(.system(size: 15, weight: .semibold, design: .monospaced))
            Text(value.map(format) ?? "—").font(.system(size: 10)).monospacedDigit()
              .lineLimit(1).minimumScaleFactor(0.65)
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(strength > 0.65 ? Color.white : .primary)
            .background(
              value == nil
                ? Color.secondary.opacity(0.09) : Color.accentColor.opacity(0.10 + 0.88 * strength),
              in: RoundedRectangle(cornerRadius: 7)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 7).stroke(
                selected == key ? Color.orange : related ? Color.primary.opacity(0.6) : Color.clear,
                lineWidth: selected == key ? 3 : 1))
        }.buttonStyle(.plain)
      }
      Text(explanation).font(.caption).foregroundStyle(.secondary)
      Divider()
      if let selected {
        HStack {
          Text(label(selected)).font(.headline.monospaced())
          Picker("", selection: $incoming) {
            Text("直前のキー").tag(true)
            Text("直後のキー").tag(false)
          }.labelsHidden().pickerStyle(.segmented).frame(width: 210)
          Spacer()
          let rows = report.rows.filter { $0.rule.keys.contains(selected) }.sorted {
            $0.count > $1.count
          }
          Text(
            rows.prefix(4).map { "\($0.rule.reading) (\($0.rule.keys)) \($0.count)回" }.joined(
              separator: "   ")
          ).lineLimit(1).font(.caption)
          Button("解除") { self.selected = nil }
        }
        transitions(links, empty: "この方向の連続打鍵はまだありません。")
      } else {
        HStack {
          Text("時間のかかる組み合わせ").font(.headline)
          Spacer()
          if let median = heat.median {
            Text("全体の中央値 \(median) ms · 各30回以上").foregroundStyle(.secondary)
          }
        }
        transitions(heat.slow, empty: "キーを選ぶと前後の打鍵と使用した規則を確認できます。")
      }
    }
  }

  private func transitions(_ data: [Heatmap.Transition], empty: String) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      if data.isEmpty { Text(empty).foregroundStyle(.secondary) }
      ForEach(data, id: \.pair) { row in
        HStack {
          Text(row.pair.map(label).joined(separator: " → ")).monospaced().bold().frame(
            width: 66, alignment: .leading)
          Text("\(row.all.count)回（規則間 \(row.across)回）")
          Spacer()
          if row.same == true { Text("同指推定").foregroundStyle(.orange) }
          if let d = row.distance {
            Text("約\(d.formatted(.number.precision(.fractionLength(1))))キー幅")
          }
          Text("中央値 \(row.all.median) ms   P90 \(row.all.p90) ms").frame(
            width: 225, alignment: .trailing)
        }.monospacedDigit()
      }
    }
  }

  private func format(_ value: Double) -> String {
    switch mode {
    case .frequency, .delay: return String(Int(value))
    case .edits, .finger: return String(format: "%.1f%%", value)
    case .travel: return String(format: "%.1f", value)
    }
  }
  private var explanation: String {
    switch mode {
    case .frequency: "確定したかなに使った打鍵数。キーを選ぶと関連するキーを枠で示します。"
    case .edits: "未確定の1打鍵を消して打ち直した割合。試行20回以上を表示します。"
    case .delay: "このキーに到着する打鍵間隔の中央値（ms）。30回以上を表示します。"
    case .finger: (configured ? "担当指の設定" : "標準的な指使い") + "から推定した、異なるキーを同じ指で続けて打つ割合。30組以上が対象です。"
    case .travel: "直前のキーからの平均直線距離（キー幅単位）。実際の指の移動量とは異なります。"
    }
  }
}

struct KeyboardEditor: View {
  @Environment(\.dismiss) private var dismiss
  @State var draft: KeyboardProfile
  let profiles: [KeyboardProfile]
  let save: (KeyboardProfile) -> Void
  @State private var selected: Character?
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("キーボードの配置").font(.title2.bold())
        Spacer()
        if !profiles.isEmpty {
          Menu("保存した配置") {
            ForEach(profiles, id: \.scope) { value in
              Button(value.shape.rawValue + " · " + value.rows.joined(separator: " / ")) {
                draft = value
                selected = nil
              }
            }
          }.fixedSize()
        }
      }
      Picker(
        "形状",
        selection: Binding(
          get: { draft.shape },
          set: {
            draft = KeyboardProfile($0)
            selected = nil
          })
      ) {
        ForEach(KeyboardProfile.Shape.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented)
      Text("2つのキーを順に選ぶと入れ替わります。各段は Suzuri に届く文字で編集できます。")
      if draft.valid {
        Board(profile: draft) { ch in
          Button {
            if let first = selected {
              draft.rows = draft.rows.map {
                String($0.map { $0 == first ? ch : $0 == ch ? first : $0 })
              }
              selected = nil
            } else {
              selected = ch
            }
          } label: {
            Text(label(ch)).font(.headline.monospaced()).frame(
              maxWidth: .infinity, maxHeight: .infinity
            )
            .background(
              (selected == ch ? Color.accentColor : Color.secondary).opacity(0.2),
              in: RoundedRectangle(cornerRadius: 6))
          }.buttonStyle(.plain)
        }
      } else {
        Text("各段に重複のない文字を1〜16個ずつ指定してください。空白も1キーです。").foregroundStyle(.red)
      }
      ForEach(draft.rows.indices, id: \.self) { i in
        TextField("\(i+1)段目", text: $draft.rows[i]).monospaced()
      }
      if draft.shape == .custom {
        HStack {
          Button("段を追加") { draft.rows.append("") }.disabled(draft.rows.count >= 7)
          Button("最終段を削除") { draft.rows.removeLast() }.disabled(draft.rows.count < 2)
        }
      }
      Text("配置ごとに統計を分けます。以前の配置に戻すと保存期間内の集計が再表示されます。").font(.caption)
      HStack {
        Button("未確認の QWERTY に戻す") {
          save(KeyboardProfile())
          dismiss()
        }
        Spacer()
        Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("この配置を使う") {
          draft.confirmed = true
          save(draft)
          dismiss()
        }
        .disabled(!draft.valid).keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 810)
  }
}
