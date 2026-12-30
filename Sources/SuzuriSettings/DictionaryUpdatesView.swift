import SuzuriDictionary
import SuzuriHistory
import SwiftUI
import UserNotifications

private let schedule = UpdateSchedule(executable: Bundle.main.executableURL!)

private func refresh(_ id: String, automatic: Bool) throws -> Bool {
  if let kind = StandardDictionary(rawValue: id) {
    return try StandardStore(kind).update(automatic: automatic)
  }
  return try Store(url: Pipeline.historyDatabase).refreshSource(id, automatic: automatic)
}

@MainActor func runScheduledUpdate(id: String) {
  NSApplication.shared.setActivationPolicy(.prohibited)
  Task {
    do {
      _ = try await Task.detached(priority: .background) { try refresh(id, automatic: true) }.value
      exit(0)
    } catch {
      let name =
        StandardDictionary(rawValue: id)?.name
        ?? (try? Store(url: Pipeline.historyDatabase).sources().first(where: { $0.id == id })?.name)
        ?? "追加辞書"
      let content = UNMutableNotificationContent()
      content.title = "辞書を更新できませんでした"
      content.body = name + " の自動更新に失敗しました。Suzuri 設定の「辞書」を確認してください。"
      try? await UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: id, content: content, trigger: nil))
      exit(1)
    }
  }
  NSApplication.shared.run()
}

private struct DictionaryRow: Identifiable, Sendable {
  let id: String
  let name: String
  let origin: String
  let enabled: Bool
  let updated: Date?
  let checked: Date?
  let error: String?
  let canRollback: Bool
  let frequency: UpdateFrequency
  var standard: StandardDictionary? { StandardDictionary(rawValue: id) }
  var canUpdate: Bool { standard != nil || !origin.isEmpty }

  static func load() throws -> [Self] {
    let defaults = try StandardDictionary.allCases.map { kind in
      let state = try StandardStore(kind).status()
      return Self(
        id: kind.rawValue, name: kind.name, origin: "GitHub", enabled: state.enabled,
        updated: state.updated,
        checked: state.checked, error: state.error, canRollback: state.canRollback,
        frequency: try schedule.frequency(kind.rawValue))
    }
    let extra = try Store(url: Pipeline.historyDatabase).sources().map { item in
      let origin = item.origin.map { $0.isFileURL ? $0.path : $0.absoluteString } ?? ""
      return Self(
        id: item.id, name: item.name, origin: origin, enabled: item.enabled, updated: item.updated,
        checked: item.checked, error: item.error, canRollback: item.canRollback,
        frequency: try schedule.frequency(item.id))
    }
    return defaults + extra
  }
}

struct DictionaryUpdatesView: View {
  @Binding var status: String
  @Binding var busy: Bool
  @State private var rows = [DictionaryRow]()
  @State private var selection: String? = StandardDictionary.skk.rawValue
  @State private var askingURL = false
  @State private var address = ""
  @State private var confirmRemoval = false
  @State private var confirmRollback = false
  private var current: DictionaryRow? { rows.first { $0.id == selection } }
  private var extra: [DictionaryRow] { rows.filter { $0.standard == nil } }
  private var index: Int? { extra.firstIndex { $0.id == selection } }
  private var sourceURL: URL? {
    guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
      url.scheme?.lowercased() == "https", url.host?.isEmpty == false, url.user == nil,
      url.password == nil
    else { return nil }
    return url
  }
  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      VStack(spacing: 6) {
        List(selection: $selection) {
          Section("標準辞書") { items(rows.filter { $0.standard != nil }) }
          Section("追加辞書") { items(extra) }
        }.listStyle(.inset).border(.quaternary)
        HStack {
          Menu("追加") {
            Button("ファイルから…") {
              let panel = NSOpenPanel()
              if panel.runModal() == .OK, let url = panel.url { add(url) }
            }
            Button("URL から…") {
              address = ""
              askingURL = true
            }
          }.fixedSize()
          Button {
            confirmRemoval = true
          } label: {
            Image(systemName: "minus")
          }.disabled(index == nil).help("追加辞書を外す")
          Spacer()
          Button {
            move(-1)
          } label: {
            Image(systemName: "chevron.up")
          }.disabled((index ?? 0) == 0).help("優先順位を上げる")
          Button {
            move(1)
          } label: {
            Image(systemName: "chevron.down")
          }.disabled(!extra.indices.contains((index ?? -2) + 1)).help("優先順位を下げる")
        }.controlSize(.small)
      }.frame(width: 220)
      if let row = current {
        details(row)
      } else {
        Text("左の一覧から辞書を選んでください。").foregroundStyle(.secondary)
      }
    }
    .task {
      while !Task.isCancelled {
        if !busy { await reload() }
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
      }
    }
    .sheet(isPresented: $askingURL) {
      VStack(alignment: .leading, spacing: 14) {
        Text("URL から追加辞書を読み込む").font(.headline)
        Text("UTF-8 または EUC-JP の SKK 辞書（64 MiB 以下）を指定してください。認証情報を含まない HTTPS の URL をこの Mac に保存します。")
        TextField("https://…", text: $address)
        HStack {
          Spacer()
          Button("キャンセル") { askingURL = false }.keyboardShortcut(.cancelAction)
          Button("追加") {
            guard let url = sourceURL else { return }
            askingURL = false
            add(url)
          }.keyboardShortcut(.defaultAction).disabled(sourceURL == nil)
        }
      }.padding(24).frame(width: 440)
    }
    .confirmationDialog("追加辞書を一覧から外しますか？", isPresented: $confirmRemoval, presenting: current) {
      row in
      Button("外す", role: .destructive) {
        work {
          try schedule.set(.off, for: row.id)
          try Store(url: Pipeline.historyDatabase).removeSource(row.id)
          return "追加辞書を外しました"
        }
      }
    } message: { row in
      Text("「" + row.name + "」の自動更新と保存したコピーを削除します。元ファイルは残ります。")
    }
    .confirmationDialog("直前の版に戻しますか？", isPresented: $confirmRollback, presenting: current) { row in
      Button("前の版に戻す") {
        work {
          if let kind = row.standard {
            try StandardStore(kind).rollback()
          } else {
            try Store(url: Pipeline.historyDatabase).rollbackSource(row.id)
          }
          return "前の版に戻しました"
        }
      }
    } message: { row in
      Text("「" + row.name + "」を復元します。自動更新の設定は変わりません。")
    }
  }

  private func items(_ list: [DictionaryRow]) -> some View {
    ForEach(list) { row in
      HStack {
        Image(systemName: row.enabled ? "checkmark.circle.fill" : "circle").foregroundStyle(
          row.enabled ? Color.accentColor : .secondary)
        Text(row.name).lineLimit(1)
        Spacer()
        if row.error != nil {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
      }.tag(row.id)
    }
  }
  private func details(_ row: DictionaryRow) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(row.name).font(.headline).lineLimit(1).help(row.name)
      Text(row.canUpdate ? row.origin : "更新元なし。ファイルから追加し直してください。")
        .font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(
          row.origin)
      Toggle(
        "この辞書を使用",
        isOn: Binding(
          get: { row.enabled },
          set: { enabled in
            work {
              if let kind = row.standard {
                try StandardStore(kind).enable(enabled)
              } else {
                let db = try Store(url: Pipeline.historyDatabase)
                var sources = try db.sources()
                if let i = sources.firstIndex(where: { $0.id == row.id }) {
                  sources[i].enabled = enabled
                  try db.reorder(sources)
                }
              }
              return "辞書の使用設定を保存しました"
            }
          }))
      Picker(
        "自動更新",
        selection: Binding(
          get: { row.frequency },
          set: { frequency in
            work {
              try schedule.set(frequency, for: row.id)
              return "自動更新の設定を保存しました"
            }
            if frequency != .off {
              Task {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [
                  .alert
                ])
              }
            }
          })
      ) {
        Text("オフ").tag(UpdateFrequency.off)
        Text("毎日 正午").tag(UpdateFrequency.daily)
        Text("毎週 月曜 正午").tag(UpdateFrequency.weekly)
        Text("毎月 1 日 正午").tag(UpdateFrequency.monthly)
      }.disabled(!row.canUpdate)
      if !row.enabled && row.frequency != .off { Text("使用しない間は自動更新を休止します。").font(.caption) }
      Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
        GridRow {
          Text("最終更新")
          Text(
            row.updated?.formatted()
              ?? (row.standard == .skk ? "同梱版" : row.standard == nil ? "不明" : "未取得"))
        }
        GridRow {
          Text("最終確認")
          Text(row.checked?.formatted() ?? "未確認")
        }
      }.font(.caption).foregroundStyle(.secondary)
      if let error = row.error {
        Text("更新失敗　" + error).foregroundStyle(.red).font(.caption).lineLimit(2).help(error)
      }
      if row.updated == nil && row.standard != nil && row.standard != .skk && row.error == nil {
        Text("「今すぐ更新」で初回の辞書を取得できます。").font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      HStack {
        Button("今すぐ更新") {
          work { try refresh(row.id, automatic: false) ? "辞書を更新しました" : "最新です" }
        }.disabled(!row.canUpdate)
        Button("前の版に戻す…") { confirmRollback = true }.disabled(!row.canRollback)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private func move(_ delta: Int) {
    guard let id = selection else { return }
    work {
      let db = try Store(url: Pipeline.historyDatabase)
      var sources = try db.sources()
      if let i = sources.firstIndex(where: { $0.id == id }), sources.indices.contains(i + delta) {
        sources.swapAt(i, i + delta)
        try db.reorder(sources)
      }
      return "優先順位を保存しました"
    }
  }
  private func add(_ url: URL) {
    work(selectLast: true) {
      let count = try Store(url: Pipeline.historyDatabase).addSource(url)
      return "\(count) 件を読み込みました"
    }
  }
  private func reload() async {
    do {
      let latest = try await Task.detached(priority: .utility) { try DictionaryRow.load() }.value
      rows = latest
      if current == nil { selection = rows.first?.id }
    } catch { status = error.localizedDescription }
  }
  private func work(selectLast: Bool = false, _ action: @escaping @Sendable () throws -> String) {
    busy = true
    status = "辞書を処理中…"
    Task {
      defer { busy = false }
      do {
        status = try await Task.detached(priority: .utility) { try action() }.value
        await reload()
        if selectLast { selection = rows.last?.id }
      } catch {
        await reload()
        status = "処理できませんでした。" + error.localizedDescription
      }
    }
  }
}
