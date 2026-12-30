import SuzuriCore
import SuzuriHistory
import SwiftUI

private struct Dashboard: Sendable {
  let state: AdvisorState
  let env: ShortcutEnvironment
  let settings: SuzuriCore.Settings
  let report: TypingReport
  let heat: Heatmap
  let advisor: ShortcutAdvisor
  let token: String?
  var enabled: Bool { token != nil }
  let conflict: Bool
  let activeTrial: Bool
  var results = [TrialResult]()

  init(mode: Bool?, fingers: String) throws {
    let state = try AdvisorState.load()
    let env = try ShortcutEnvironment(folder: ShortcutEnvironment.folder)
    let db = try Store(url: Pipeline.historyDatabase)
    let active = state.active(env)
    let valid = try? state.resolved(env, using: active)
    let settings = try valid ?? state.resolved(env, using: [])
    let report = try db.typingReport(rules: settings.rules, converting: mode, includingPaths: true)
    self.state = state
    self.env = env
    self.settings = settings
    self.report = report
    token = try db.typingToken()
    conflict = valid == nil
    activeTrial = valid != nil && state.trial != nil && active.last?.id == state.trial?.id
    heat = Heatmap(
      report, profile: state.profile, fingering: Fingering(fingers.components(separatedBy: "\n")))
    advisor = ShortcutAdvisor(report, state: state, environment: env, settings: settings)
    if let batch = state.batches.last, batch.profile == state.profile.scope, valid != nil,
      batch.fingerprint == env.fingerprint
    {
      let base = try state.resolved(env, using: Array(state.batches.dropLast()))
      let candidate = try state.resolved(env, using: state.batches)
      let before = try db.typingReport(rules: base.rules, converting: mode, includingPaths: true)
      let after = try db.typingReport(
        rules: candidate.rules, converting: mode, includingPaths: true)
      results = batch.additions.map {
        TrialResult($0, before: before, after: after, started: batch.started)
      }
    }
  }
}

struct AdvisorView: View {
  @Environment(\.dismiss) private var dismiss
  @AppStorage("typingFingers") private var fingers = ""
  @State private var mode: Bool?
  @State private var snapshot: Dashboard?
  @State private var page = 0
  @State private var busy = false
  @State private var error = ""
  @State private var edit = false
  @State private var practice: Advice?
  @State private var requested: [Shortcut] = []
  @State private var confirm = false
  @State private var confirmUndo = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("配列と提案").font(.title2.bold())
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Picker("", selection: $mode) {
          Text("すべて").tag(nil as Bool?)
          Text("通常").tag(false as Bool?)
          Text("変換中").tag(true as Bool?)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 230).disabled(busy)
        Button("更新") { load() }.disabled(busy)
        Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if !error.isEmpty { Text(error).foregroundStyle(.red) }
      if let data = snapshot {
        HStack {
          Text(
            "直近28日   \(data.report.days)日  ·  \(data.report.kana)かな  ·  \(data.report.strokes)打鍵"
          ).font(.callout)
          if !data.enabled { Text("集計オフ").foregroundStyle(.secondary) }
          Spacer()
          if data.activeTrial { Button("試用中 · 結果を見る") { page = 2 } }
          Button("配置を編集…") { edit = true }.disabled(data.state.trial != nil)
        }
        Picker("", selection: $page) {
          Text("キーボード").tag(0)
          Text("おすすめ").tag(1)
          Text("試用と効果測定").tag(2)
        }.pickerStyle(.segmented).labelsHidden()
        if data.conflict { Text("設定の変更で追加規則が使用できません。「試用と効果測定」から解除できます。").foregroundStyle(.orange) }
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            switch page {
            case 0:
              KeyboardView(
                profile: data.state.profile, heat: data.heat, report: data.report,
                configured: Fingering(fingers.components(separatedBy: "\n")) != nil
              ).id(data.state.profile.scope)
            case 1: recommendations(data)
            default: history(data)
            }
          }.padding(.horizontal, 4).padding(.vertical, 6).frame(
            maxWidth: .infinity, alignment: .leading)
        }.disabled(busy)
          .sheet(isPresented: $edit) {
            KeyboardEditor(draft: data.state.profile, profiles: data.state.profiles) { value in
              update(data) { state in state.select(value) }
            }
          }
          .sheet(item: $practice) { item in ShortcutPractice(advice: item) }
          .alert("7日間試しますか？", isPresented: $confirm) {
            Button("キャンセル", role: .cancel) {}
            Button("試用を開始") {
              let items = requested
              update(data) { state in
                let db = try Store(url: Pipeline.historyDatabase)
                guard data.enabled, try db.typingToken() == data.token else {
                  throw AdvisorError.stale
                }
                try state.begin(items, in: data.env)
              }
              page = 2
            }
          } message: {
            Text(
              requested.map(\.line).joined(separator: "\n")
                + "\n次の入力から追加します。元ファイルは変更しません。入力メニューからいつでも戻せます。")
          }
          .alert("直前の追加を解除しますか？", isPresented: $confirmUndo) {
            Button("キャンセル", role: .cancel) {}
            Button("元に戻す", role: .destructive) { update(data, check: false) { $0.undo() } }
          } message: {
            Text(data.state.batches.last?.additions.map(\.line).joined(separator: "\n") ?? "")
          }
      }
      Spacer(minLength: 0)
    }.padding(20).frame(width: 860, height: 640)
      .onAppear { load() }
      .onChange(of: mode) { _ in load() }
  }

  @ViewBuilder private func recommendations(_ data: Dashboard) -> some View {
    let advisor = data.advisor
    HStack {
      Picker(
        "提案の方針",
        selection: Binding(
          get: { data.state.policy },
          set: { value in
            update(data) { $0.policy = value }
          })
      ) {
        ForEach(AdvisorState.Policy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).frame(width: 380)
      Spacer()
      if !data.state.dismissed.isEmpty {
        Button("見送りを解除") { update(data) { $0.dismissed.removeAll() } }
      }
    }
    Text(policyText(data.state.policy)).foregroundStyle(.secondary)
    if data.state.trial != nil || data.conflict {
      Button("試用・追加した規則を確認") { page = 2 }
    } else if !data.enabled {
      Text("「打鍵統計」で集計をオンにすると提案を開始します。")
    } else if advisor.remainingDays > 0 || advisor.remainingKana > 0 {
      Text("提案まであと \(advisor.remainingDays) 入力日・\(advisor.remainingKana) かな").font(.headline)
      ProgressView(value: min(Double(data.report.days) / 3, Double(data.report.kana) / 1000, 1))
      Text("3日以上・1,000かな以上で、2日以上にわたり20回以上入力した読みを調べます。")
    } else {
      Text("候補となる読み \(advisor.eligible)件  ·  未使用の2打鍵 \(advisor.vacancies)通り").foregroundStyle(
        .secondary)
      if advisor.suggestions.isEmpty {
        Text(
          advisor.eligible == 0
            ? "入力経路を集計中です。2日以上にわたり20回以上使った読みが対象です。" : "安全な短縮が見つかりませんでした。現在の打ち方を続けてください。")
      }
      if !advisor.combined.isEmpty {
        Button("まとめて試す…  " + advisor.combined.map(\.line).joined(separator: "　")) {
          requested = advisor.combined
          confirm = true
        }
      }
      ForEach(advisor.suggestions) { item in
        VStack(alignment: .leading, spacing: 9) {
          HStack {
            Text(item.isNew ? "新しい短縮入力" : "今の規則で使える近道").font(.caption.bold()).foregroundStyle(
              Color.accentColor)
            Text("「\(item.shortcut.reading)」").font(.headline)
            Text(item.current + "  →  " + item.shortcut.keys).font(.headline.monospaced())
            Spacer()
            Text("最大 \(item.saved) 打鍵削減").font(.headline)
          }
          Text("対象 \(item.uses)回  ·  現行の最短候補 \(item.existing)  ·  提案の使用済み \(item.already)回")
            .textSelection(.enabled)
          if item.isNew {
            Text(
              "追加行  \(item.shortcut.line)   ·   追加で減る分 \(item.extra)打鍵   ·   接頭辞・操作キー・通常/変換入力を検査済み"
            ).font(.caption).textSelection(.enabled)
          }
          HStack {
            Text(item.observedMS.map { "同じキー対の中央値 \($0) ms" } ?? "速度は要練習・要試用").font(.caption)
              .foregroundStyle(.secondary)
            Spacer()
            Button("30日間見送る") {
              update(data) {
                $0.dismissed[
                  AdvisorState.dismissalID(data.settings.rules.layoutID, item.shortcut.reading)] =
                  Date()
                  .addingTimeInterval(30 * 86400)
              }
            }
            Button("練習…") { practice = item }
            if item.isNew {
              Button("7日間試す…") {
                requested = [item.shortcut]
                confirm = true
              }.buttonStyle(.borderedProminent)
            }
          }
        }.padding(14).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
      }
      Text("削減量は集計期間中の該当経路をすべて置き換えた場合の推定です。各案の効果は単純に加算できません。").font(.caption)
    }
  }

  private func policyText(_ value: AdvisorState.Policy) -> String {
    switch value {
    case .conservative: "既存の近道と、削減効果の大きい追加案を1件まで表示します。"
    case .balanced: "打鍵数と本人の打鍵間隔から最大3件を提案します。"
    case .ambitious: "7日・5,000かな以上で、直近2日にも効果があり重複しない複数案の同時試用を検討します。"
    }
  }

  @ViewBuilder private func history(_ data: Dashboard) -> some View {
    if let batch = data.state.batches.last {
      HStack {
        Text(batch.adopted != nil ? "採用済み" : data.activeTrial ? "試用中" : "試用停止中・元の配列に復帰").font(
          .headline)
        if batch.adopted == nil { Text("期限 " + batch.expires.formatted()) }
        Spacer()
        Button("元に戻す…") { confirmUndo = true }
        if data.activeTrial {
          Button("採用する") { update(data) { try $0.adopt(in: data.env) } }.buttonStyle(
            .borderedProminent)
        }
      }
      Text("直前の追加  " + batch.additions.map(\.line).joined(separator: "    ")).monospaced()
      if data.results.isEmpty { Text("入力設定または配置が変更されたため、比較を保留しています。") }
      ForEach(data.results, id: \.item) { result in
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("「\(result.item.reading)」 \(result.item.keys)").font(.headline)
            Spacer()
            Text(result.verdict).bold().foregroundStyle(Color.accentColor)
          }
          Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 6) {
            GridRow {
              Text("期間")
              Text("出現")
              Text("短縮使用")
              Text("平均打鍵")
              Text("所要時間中央値")
              Text("直前の修正あり")
            }.foregroundStyle(.secondary)
            sample("試用前", result.before)
            sample("初日", result.first)
            sample("2日目以降", result.later)
            sample("開始後計", result.after)
          }.monospacedDigit()
        }.padding(14).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
      }
      Text("同じ読みを比較します。前後各20回・提案の使用10回未満は判定を保留し、所要時間は30回から比較します。").font(.caption)
      Divider()
      Text("追加履歴（新しい順）").font(.headline)
      ForEach(data.state.batches.reversed(), id: \.id) { entry in
        Text(
          entry.started.formatted() + "   " + entry.additions.map(\.line).joined(separator: "    ")
        ).textSelection(.enabled)
      }
      if !data.conflict {
        HStack {
          Button("差分を書き出す…") { export(data, full: false) }
          Button("規則全体を書き出す…") { export(data, full: true) }
        }
      }
    } else {
      Text("試用・採用した短縮入力はありません。").font(.headline)
      Text("「おすすめ」で試用を始めると、同じ読みの打鍵数・時間・打ち直しを比較できます。採用しなければ7日後に元に戻ります。")
    }
  }
  private func sample(_ title: String, _ value: TrialResult.Sample) -> some View {
    GridRow {
      Text(title)
      Text("\(value.count)回")
      Text("\(value.used)回")
      Text(value.count == 0 ? "—" : String(format: "%.2f", value.mean))
      Text(value.duration.count < 30 ? "—" : "\(value.duration.median) ms")
      Text(
        value.count == 0
          ? "—" : String(format: "%.1f%%", 100 * Double(value.edits) / Double(value.count)))
    }
  }

  private func export(_ data: Dashboard, full: Bool) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = full ? "kana-rule-personal.conf" : "shortcuts.conf"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let env = try ShortcutEnvironment(folder: ShortcutEnvironment.folder)
      guard env.fingerprint == data.env.fingerprint,
        url.resolvingSymlinksInPath()
          != ShortcutEnvironment.folder.appendingPathComponent("kana-rule.conf")
          .resolvingSymlinksInPath()
      else { throw AdvisorError.stale }
      let additions = data.state.active(env).flatMap(\.additions)
      _ = try env.checked(additions)
      let text = full ? env.expanded(additions) : additions.map { $0.line + "\n" }.joined()
      try text.write(to: url, atomically: true, encoding: .utf8)
    } catch { self.error = error.localizedDescription }
  }

  private func update(
    _ data: Dashboard, check: Bool = true, _ action: (inout AdvisorState) throws -> Void
  ) {
    do {
      if check {
        let env = try ShortcutEnvironment(folder: ShortcutEnvironment.folder)
        guard env.fingerprint == data.env.fingerprint else { throw AdvisorError.stale }
      }
      var state = data.state
      try action(&state)
      try state.save()
      load()
    } catch { self.error = error.localizedDescription }
  }

  private func load() {
    busy = true
    let filter = mode
    let mapping = fingers
    Task {
      defer { busy = false }
      do {
        snapshot = try await Task.detached(priority: .utility) {
          try Dashboard(mode: filter, fingers: mapping)
        }.value
        error = ""
      } catch {
        snapshot = nil
        self.error = String(describing: error)
      }
    }
  }
}
