import SuzuriCore
import SuzuriHistory
import SwiftUI

struct ActivityView: View {
  let data: ActivityReport
  @State private var tab = 0
  @AppStorage("typingFingers") private var fingers = ""
  @State private var profile = KeyboardProfile()
  private let names = [
    "sticky": "Sticky Shift", "okuri": "送り開始", "input": "文字・記号", "convert": "変換", "enter": "確定・終了",
    "space": "空白", "cancel": "取消", "next": "次候補", "previous": "前候補", "row": "番号選択",
    "complete": "補完",
    "previousCompletion": "前の補完", "undo": "確定取消", "backspace": "後退削除", "delete": "前方削除",
    "shorten": "文節縮小", "extend": "文節拡張", "abbrev": "Abbrev 開始", "direct": "直接入力へ",
    "japanese": "日本語へ",
    "kana": "カタカナ", "wide": "全角", "halfKana": "半角カナ", "left": "左", "right": "右", "home": "先頭",
    "end": "末尾",
    "explicitSpace": "空白挿入", "reconvert": "再変換", "unregister": "登録解除", "removal": "解除確認",
  ]
  private func ratio(_ n: Int, _ d: Int, percent: Bool = true) -> String {
    guard d > 0 else { return "—" }
    let value = Double(n) / Double(d)
    return percent ? String(format: "%.1f%%", value * 100) : String(format: "%.2f", value)
  }
  private func line(_ label: String, _ detail: String) -> some View {
    HStack {
      Text(label)
      Spacer()
      Text(detail).monospacedDigit()
    }
  }
  var body: some View {
    Picker("", selection: $tab) {
      Text("効率・品質").tag(0)
      Text("操作別").tag(1)
      Text("全キー").tag(2)
      Text("前後の間隔").tag(3)
      Text("配置・運指").tag(4)
    }.labelsHidden().pickerStyle(.segmented)
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 9) {
        if data.total == 0 {
          Text("操作キーの集計は更新後の入力から始まります。")
        } else if tab == 0 {
          quality
        } else if tab == 1 {
          ForEach(data.actions.keys.sorted { data.frequency($0) > data.frequency($1) }, id: \.self)
          { key in
            let n = data.frequency(key)
            line(names[key] ?? key, "\(n)回  ·  " + ratio(n, data.total)).font(.headline)
            ForEach((data.actions[key] ?? [:]).sorted { $0.value > $1.value }, id: \.key) { k, v in
              if key != "input" { line(k, "\(v)回  ·  " + ratio(v, n)).padding(.leading, 16) }
            }
          }
        } else if tab == 2 {
          ForEach(data.keys.sorted { $0.value > $1.value }, id: \.key) { k, n in
            line(k, "\(n)回  ·  " + ratio(n, data.total))
          }
        } else if tab == 3 {
          ForEach(
            data.pairs.mapValues { $0.distribution(across: nil) }.sorted {
              $0.value.count > $1.value.count
            }, id: \.key
          ) { k, v in
            line(k, "\(v.count)回   中央値 \(v.median) ms   P90 \(v.p90) ms")
          }
        } else {
          keyboard
        }
      }.padding(10)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
    Text("Suzuri が処理したキーが対象。修飾キーは組み合わせで1打鍵。直接入力・Abbrev・登録の本文を除外。").font(.caption).foregroundStyle(
      .secondary
    )
    .onAppear { profile = (try? AdvisorState.load().profile) ?? KeyboardProfile() }
  }
  @ViewBuilder private var quality: some View {
    let commits = data.count("commit")
    let menus = data.count("menu")
    let ranks = data.count("rank")
    let aborted = data.count("aborted")
    line("総打鍵数 / 操作キーの割合", "\(data.total) 打鍵  ·  " + ratio(data.controls, data.total))
    line(
      "1かな / 確定1文字あたりの打鍵",
      ratio(data.total, data.sum("kanaCount"), percent: false) + " / "
        + ratio(data.total, data.sum("characters"), percent: false))
    line("削除キーの割合", ratio(data.frequency("backspace") + data.frequency("delete"), data.total))
    line("変換開始から確定までの操作数", ratio(data.sum("operations"), data.count("operations"), percent: false))
    forTime("duration", "変換開始から確定まで")
    line("変換範囲の確定 / 一覧を開かず確定", "\(commits) 回  ·  " + ratio(data.count("withoutMenu"), commits))
    line("文節伸縮あり / 取消操作", ratio(data.count("boundary"), commits) + "  ·  \(data.count("cancel")) 回")
    line("未確定で終了した割合", ratio(aborted, commits + aborted))
    line("辞書登録開始", "\(data.count("register")) 回")
    Divider()
    Text("候補の採用状況").font(.headline)
    line("候補一覧から確定 / 平均選択順位", "\(menus) 回  ·  " + ratio(data.sum("rank"), ranks, percent: false))
    line(
      "第一候補 / 別候補",
      ratio(data.count("first"), ranks) + " / " + ratio(ranks - data.count("first"), ranks))
    line("Zenz 評価首位 / 辞書首位と一致", "\(data.count("modelHit")) 回 / \(data.count("dictionaryHit")) 回")
    line("個人化した候補を採用 / 元の首位に変更", "\(data.count("learnedHit")) 回 / \(data.count("learnedMiss")) 回")
    forTime("wait", "候補待ち")
    Divider()
    zenzQuality
    Divider()
    Text("日別の第一候補採用率と確定までの Zenz 使用率").font(.headline)
    ForEach(data.days.keys.sorted(), id: \.self) { delta in
      let d = data.days[delta] ?? [:]
      line(
        delta == 0 ? "今日" : "\(delta)日前",
        ratio(d["first"] ?? 0, d["rank"] ?? 0) + " / "
          + ratio(d[ZenzOutcome.used.finalKey] ?? 0, d["zenzMenus"] ?? 0))
    }
    Text("候補変更・文節修正のあった読み（4かなまで）").font(.headline)
    ForEach(
      data.readings.filter { $0.value.changes + $0.value.boundaries > 0 }.sorted {
        $0.value.changes + $0.value.boundaries > $1.value.changes + $1.value.boundaries
      }.prefix(30), id: \.key
    ) { k, v in
      line(k, "別候補 \(v.changes) / \(v.total) 回  ·  伸縮 \(v.boundaries) 回")
    }
    Text("順位は文全体を選択した場合のみ。採用率は正解率とは異なります。").font(.caption)
  }
  private func outcomeLabel(_ outcome: ZenzOutcome) -> String {
    switch outcome {
    case .used: "Zenz を使用"
    case .notApplicable: "推論対象外"
    case .unavailable: "モデル未準備"
    case .inferenceFailed: "推論結果なし・エラー"
    case .timeout: "表示期限までに応答なし"
    case .earlyCommit: "応答前に確定"
    }
  }
  @ViewBuilder private var zenzQuality: some View {
    let total = data.count("zenzMenus")
    let initial = data.count(ZenzOutcome.used.initialKey)
    let final = data.count(ZenzOutcome.used.finalKey)
    line("Zenz の利用状況", "対象 \(total) 回").font(.headline)
    line(
      "初回表示後に初めて使用 / 暫定表示",
      "\(data.count("zenzLate")) 回 / \(data.count("zenzProvisional")) 回")
    line("使用状況と未使用の理由", "初回表示 / 確定まで").foregroundStyle(.secondary)
    line("使用率", ratio(initial, total) + " / " + ratio(final, total))
    line("未使用率", ratio(total - initial, total) + " / " + ratio(total - final, total))
    ForEach(ZenzOutcome.allCases, id: \.self) { outcome in
      line(
        outcomeLabel(outcome),
        "\(data.count(outcome.initialKey)) 回 / \(data.count(outcome.finalKey)) 回")
    }
    Text("更新後に候補一覧を要求してキーで確定した変換が対象です。キャッシュを含む Zenz の結果を使った割合で、候補の採用率とは異なります。")
      .font(.caption).foregroundStyle(.secondary)
  }
  private func forTime(_ key: String, _ title: String) -> some View {
    let v = data.distribution(key)
    return line(title, v.count == 0 ? "—" : "中央値 \(v.median) ms  ·  P95 \(v.p95) ms")
  }
  @ViewBuilder private var keyboard: some View {
    let report = data.physical.report
    let counts = report.keys
    let maximum = Double(max(1, counts.values.max() ?? 0))
    let layout = extended
    Board(profile: layout) { ch in
      let n = counts[ch, default: 0]
      VStack(spacing: 1) {
        Text(ch == " " ? "␣" : String(ch)).bold()
        Text(n == 0 ? "—" : String(n)).font(.caption2)
      }.frame(maxWidth: .infinity, maxHeight: .infinity).background(
        Color.accentColor.opacity(0.05 + 0.65 * sqrt(Double(n) / maximum)),
        in: RoundedRectangle(cornerRadius: 5))
    }
    Text("操作キーは最下段にまとめて表示。⑧ は F8、⑩ は F10。修飾の有無を合算します。").font(.caption)
    let mapping = Fingering(fingers.components(separatedBy: "\n")) ?? estimate
    if let load = mapping?.load(report) {
      line("担当指あり", "\(load.mapped) / \(data.total) 打鍵")
      line(
        "左手 / 右手",
        ratio(load.fingers.prefix(5).reduce(0, +), load.mapped) + " / "
          + ratio(load.fingers.suffix(5).reduce(0, +), load.mapped))
      line(
        "同指別キー / 左右交互",
        ratio(load.sameFinger, load.pairs) + " / " + ratio(load.alternate, load.pairs))
      ForEach(Fingering.names.indices, id: \.self) { i in
        line(Fingering.names[i], ratio(load.fingers[i], load.mapped))
      }
    }
    Text("指設定がなければ標準的な運指を推定し、担当指が不明なキーは割合から除きます。").font(.caption)
  }
  private var estimate: Fingering? {
    var groups = Array(repeating: "", count: 10)
    for (key, p) in profile.positions { if let f = p.finger { groups[f].append(key) } }
    if profile.shape == .us || profile.shape == .jis {
      groups[0] += "⇥⎋"
      groups[9] += "↩⌫"
    }
    return Fingering(groups)
  }
  private var extended: KeyboardProfile {
    var copy = profile
    let extra = "⎋⇥⌫⌦↩←↑↓→か英⑧⑩ ".filter { !profile.rows.joined().contains($0) }
    if !extra.isEmpty { copy.rows.append(extra) }
    return copy
  }
}
