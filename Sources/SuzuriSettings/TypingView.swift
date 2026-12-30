import SuzuriCore
import SuzuriHistory
import SwiftUI

struct TypingView: View {
  @State private var advisor = false
  @State private var enabled = false
  @State private var report = TypingReport()
  @State private var converting: Bool?
  @State private var page = MetricPage.rules
  @State private var sort = Order.frequency
  @State private var confirm = false
  @State private var error = ""
  @State private var busy = false

  private enum Order: String, CaseIterable {
    case frequency = "使用回数"
    case strokes = "総打鍵数"
    case interval = "打鍵間隔"
    func value(_ row: TypingReport.Row) -> Int {
      switch self {
      case .frequency: row.count
      case .strokes: row.strokes
      case .interval: row.observations >= 30 ? row.median ?? 0 : 0
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Toggle(
          "打鍵統計を取る（即時保存）",
          isOn: Binding(
            get: { enabled }, set: { value in load { try $0.setTypingEnabled(value) } }))
        Spacer()
        Button("配列と提案…") { advisor = true }.buttonStyle(.borderedProminent)
        Button("更新") { load() }
        Button("統計を削除…") { confirm = true }
      }
      Text("学習が有効なアプリのみ。最大4文字のかな列と入力経路、キー間隔、打ち直しの集計をこの Mac に28日間保存します。").font(.caption)
        .foregroundStyle(.secondary)
      if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption) }
      Divider()
      HStack {
        Text("現在の配列 · 直近28日").font(.headline)
        if report.kana > 0 {
          Text("\(Int((Double(report.strokes) * 1000 / Double(report.kana)).rounded())) 打鍵 / 千かな")
            .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Picker("", selection: $converting) {
          Text("すべて").tag(nil as Bool?)
          Text("通常").tag(false as Bool?)
          Text("変換中").tag(true as Bool?)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 230)
      }
      Picker("", selection: $page) {
        ForEach(MetricPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.labelsHidden().pickerStyle(.segmented)
      if page == .rules {
        HStack {
          Text("\(report.days)日  ·  \(report.kana)かな  ·  \(report.strokes)打鍵")
          Spacer()
          Picker("並び順", selection: $sort) {
            ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.fixedSize()
        }
        HStack {
          Text("読み").frame(width: 68, alignment: .leading)
          Text("キー").frame(width: 72, alignment: .leading)
          Spacer()
          Text("回数").frame(width: 58, alignment: .trailing)
          Text("打鍵数").frame(width: 68, alignment: .trailing)
          Text("間隔中央値").frame(width: 84, alignment: .trailing)
        }.foregroundStyle(.secondary).font(.caption).padding(.horizontal, 10)
        ranking
        Text("間隔は規則内の連続打鍵のみ。500 ms 超を除き、30回以上の観測で表示します。").font(.caption).foregroundStyle(.secondary)
      } else {
        MetricView(page: page, report: report)
      }
    }.padding(14).disabled(busy)
      .onAppear { load() }
      .sheet(isPresented: $advisor, onDismiss: { load() }) { AdvisorView() }
      .onChange(of: converting) { _ in load() }
      .alert("すべての配列の打鍵統計を削除しますか？", isPresented: $confirm) {
        Button("キャンセル", role: .cancel) {}
        Button("削除", role: .destructive) { load { try $0.resetTyping() } }
      } message: {
        Text("集計のオン・オフや変換履歴は変わりません。")
      }
  }

  private var ranking: some View {
    let rows = report.rows.sorted { sort.value($0) > sort.value($1) }
    let peak = max(1, rows.first.map(sort.value) ?? 0)
    return ScrollView {
      LazyVStack(spacing: 6) {
        ForEach(rows) { row in
          HStack {
            Text(row.rule.reading).frame(width: 68, alignment: .leading)
            Text(row.rule.keys).monospaced().frame(width: 72, alignment: .leading).help(
              row.rule.keys)
            ProgressView(value: Double(sort.value(row)), total: Double(peak)).progressViewStyle(
              .linear)
            Text(row.count.formatted()).frame(width: 58, alignment: .trailing)
            Text(row.strokes.formatted()).frame(width: 68, alignment: .trailing)
            Text(row.observations >= 30 ? "\(row.median ?? 0) ms" : "—")
              .frame(width: 84, alignment: .trailing).help("観測 \(row.observations) 回")
          }.monospacedDigit().lineLimit(1)
        }
      }.padding(10)
    }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
      .overlay {
        if rows.isEmpty {
          Text(enabled ? "かなを入力してから「更新」を押してください" : "この配列の統計はありません")
            .foregroundStyle(.secondary)
        }
      }
  }

  private func load(_ change: @escaping @Sendable (Store) throws -> Void = { _ in }) {
    busy = true
    let filter = converting
    Task {
      defer { busy = false }
      do {
        let result = try await Task.detached(priority: .utility) {
          let db = try Store(url: Pipeline.historyDatabase)
          try change(db)
          let active = try db.typingToken() != nil
          var loader = SettingsLoader(
            folder: ShortcutEnvironment.folder, advisor: AdvisorState.file)
          let rules = try? loader.load(app: "").rules
          return (active, try rules.map { try db.typingReport(rules: $0, converting: filter) })
        }.value
        enabled = result.0
        report = result.1 ?? TypingReport()
        error = result.1 == nil ? "kana-rule.conf を読み込めません。" : ""
      } catch {
        self.error = "打鍵統計にアクセスできません。"
      }
    }
  }
}
