import SuzuriCore
import SuzuriHistory
import SwiftUI

@main enum EntryPoint {
  @MainActor static func main() throws {
    if CommandLine.arguments.dropFirst().first == "--self-check" {
      let config = try JSONDecoder().decode(
        LocalOptions.self, from: JSONEncoder().encode(LocalOptions()))
      guard !config.syncDictionary && !config.syncSettings else { exit(1) }
      print("Settings package check passed")
      return
    }
    SettingsApp.main()
  }
}
private struct SettingsApp: App {
  var body: some Scene {
    Window("Suzuri 設定", id: "preferences") { PreferencesView() }
      .windowResizability(.contentSize)
  }
}

private struct PreferencesView: View {
  @State private var zenz: ZenzStatus?
  @State private var input = InputPreferences()
  @State private var config: InputConfiguration?
  @State private var configError = ""
  @State private var options = LocalOptions()
  @State private var status = ""
  @State private var sources = [DictionarySourceInfo]()
  @State private var busy = false
  @State private var editingDictionary = false
  @State private var loaded = false
  @State private var selection: String?
  private var selected: Int? { sources.firstIndex { $0.id == selection } }
  private func refreshZenz() {
    let apps = NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.ekeminusyou.inputmethod.Suzuri")
    zenz =
      apps.lazy.compactMap { app -> ZenzStatus? in
        guard let launched = app.launchDate else { return nil }
        return ZenzStatus.read(pid: app.processIdentifier, launched: launched)
      }.first
  }
  @ViewBuilder private var zenzLabel: some View {
    switch zenz {
    case .ready: Label("Zenz 読み込み済み", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
    case .loading: Label("Zenz 読み込み中", systemImage: "clock")
    case .retrying:
      Label("Zenz 読み込み失敗・自動再試行中", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
    case .disabled: Text("Zenz 無効")
    case nil: Text("Zenz の稼働状態を確認できません").foregroundStyle(.secondary)
    }
  }
  private func refreshInput(discard: Bool = false) {
    do {
      let latest = try InputConfiguration()
      if let config, !discard {
        if config.values != latest.values {
          input = try config.rebased(input, onto: latest)
          status = "ファイルの変更を反映しました"
        }
      } else {
        input = latest.values
      }
      config = latest
      configError = ""
    } catch { configError = error.localizedDescription }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      TabView {
        Form {
          zenzLabel
          Toggle("ライブ変換", isOn: $input.live)
          Toggle("句点後の自動確定", isOn: $input.autoCommit)
          Toggle("英単語の前後に空白", isOn: $input.spacing)
          Toggle("変換履歴の学習", isOn: $input.learning)
          Toggle("読み補完の表示", isOn: $input.showCompletion)
          TextField("日付の書式", text: $input.dateFormats)
          Text("書式は | で区切ります。空欄で日付変換を無効にします。").font(.caption)
          HStack {
            Button("設定フォルダを開く") {
              NSWorkspace.shared.open(InputConfiguration.file.deletingLastPathComponent())
            }
            Button("ファイルを再読込") { refreshInput(discard: true) }
            Button("既定値に戻す") { input = InputPreferences() }
          }
          Text("「設定を保存」で config.toml の共通設定を更新します。アプリ別の指定が優先されます。")
            .font(.caption).foregroundStyle(.secondary)
        }.padding(20).tabItem { Label("入力", systemImage: "keyboard") }
        VStack(alignment: .leading, spacing: 12) {
          Text("個人辞書").font(.headline)
          HStack {
            Button("個人辞書を編集…") { editingDictionary = true }
              .sheet(isPresented: $editingDictionary) { PersonalDictionaryView() }
            Button("読み込む…") { choose() }
            Button("書き出す…") { export() }
          }
          Text("読みと表記が同じ登録は保持します。元ファイルは変更しません。").font(.caption)
          Divider()
          Text("追加辞書").font(.headline)
          Text("個人辞書の次に上から順に検索します。変更はすぐに保存されます。").font(.caption)
          List(sources, selection: $selection) { row in
            Toggle(
              row.name,
              isOn: Binding(
                get: { row.enabled },
                set: { enabled in
                  var rows = sources
                  if let i = rows.firstIndex(where: { $0.id == row.id }) {
                    rows[i].enabled = enabled
                    order(rows)
                  }
                }))
          }.border(.quaternary)
          HStack {
            Button("追加…") { choose(additional: true) }
            Button("上へ") { move(-1) }.disabled((selected ?? 0) == 0)
            Button("下へ") { move(1) }.disabled((selected ?? sources.count) + 1 >= sources.count)
            Spacer()
            Button("一覧から外す") {
              if let selection {
                work { db in
                  try db.removeSource(selection)
                  return "追加辞書を外しました"
                }
              }
            }.disabled(selected == nil)
          }
        }.padding(20).tabItem { Label("辞書", systemImage: "books.vertical") }
        TypingView().tabItem { Label("打鍵統計", systemImage: "chart.bar") }
        VStack(alignment: .leading, spacing: 18) {
          Text("iCloud Drive で Mac 間を同期").font(.headline)
          Toggle("個人辞書（読み、表記、注釈、削除情報）", isOn: $options.syncDictionary)
          Toggle("この画面の入力設定", isOn: $options.syncSettings)
          Text(
            "iCloud Drive の Suzuri フォルダに端末別の JSON を保存します。「入力」の共通項目だけが設定の同期対象です。アプリ別設定や辞書のパス、学習履歴は同期しません。"
          )
          Text("設定は最後に保存した内容が優先されます。オフにしても保存済みのファイルは残ります。").foregroundStyle(.secondary)
          Spacer()
        }.padding(24).tabItem { Label("iCloud", systemImage: "icloud") }
      }
      HStack {
        if busy { ProgressView().controlSize(.small) }
        Text(configError.isEmpty ? status : configError).lineLimit(2).textSelection(.enabled)
        Spacer()
        Button("設定を保存") { save() }.keyboardShortcut(.defaultAction).disabled(
          !loaded || config == nil || !configError.isEmpty)
      }
    }.padding(20).frame(width: 620, height: 490).disabled(busy).onAppear {
      do {
        options = try LocalOptions.load()
        refreshInput()
        loaded = true
        try FileManager.default.createDirectory(
          at: Pipeline.historyDatabase.deletingLastPathComponent(),
          withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        sources = try Store(url: Pipeline.historyDatabase).sources()
      } catch { status = error.localizedDescription }
    }.task {
      while !Task.isCancelled {
        refreshZenz()
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        if !busy { refreshInput() }
      }
    }
  }
  func work(_ action: @escaping @Sendable (Store) throws -> String) {
    busy = true
    status = "処理中…"
    Task {
      defer { busy = false }
      do {
        let result = try await Task.detached(priority: .utility) {
          let db = try Store(url: Pipeline.historyDatabase)
          let message = try action(db)
          return (message, try db.sources())
        }.value
        status = result.0
        sources = result.1
      } catch { status = "処理できませんでした。" + error.localizedDescription }
    }
  }
  func order(_ rows: [DictionarySourceInfo]) {
    work {
      try $0.reorder(rows)
      return "辞書の設定を保存しました"
    }
  }
  func move(_ offset: Int) {
    guard let i = selected, sources.indices.contains(i + offset) else { return }
    var rows = sources
    rows.swapAt(i, i + offset)
    order(rows)
  }
  func choose(additional: Bool = false) {
    let panel = NSOpenPanel()
    guard panel.runModal() == .OK, let url = panel.url else { return }
    work { db in
      let n = try db.loadDictionary(url, additional: additional)
      return "\(n) 件を取り込みました"
    }
  }
  func export() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "suzuri-jisyo.utf8"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    work { db in
      try db.exportSKK().write(to: url, atomically: true, encoding: .utf8)
      return "書き出しました"
    }
  }
  func save() {
    do {
      guard let config else { return }
      let saved = try config.save(input)
      self.config = saved
      input = saved.values
      try options.save()
      status = "保存しました"
      if options.syncSettings || options.syncDictionary {
        busy = true
        Task {
          defer { busy = false }
          do {
            try await Task.detached(priority: .utility) { try DriveSync.run() }.value
            options = try LocalOptions.load()
            refreshInput()
            status = "iCloud Drive のファイルに反映しました"
          } catch { status = "保存しました。同期は未完了です。" + error.localizedDescription }
        }
      }
    } catch { status = error.localizedDescription }
  }
}
