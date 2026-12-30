import SuzuriHistory
import SwiftUI

struct PersonalDictionaryView: View {
  @Environment(\.dismiss) private var dismiss
  @State private var search = ""
  @State private var page = 0
  @State private var revision = 0
  @State private var rows = [PersonalEntry]()
  @State private var selection: PersonalEntry.ID?
  @State private var editor: Draft?
  @State private var removing: PersonalEntry?
  @State private var message = ""
  @State private var busy = false
  private let size = 100

  private struct Draft: Identifiable {
    let id = UUID()
    let original: PersonalEntry?
    var value: PersonalEntry
    init(_ entry: PersonalEntry? = nil) {
      original = entry
      value = entry ?? PersonalEntry()
    }
  }
  private var selected: PersonalEntry? { rows.first { $0.id == selection } }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("個人辞書").font(.title2.bold())
        Spacer()
        Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      HStack {
        TextField("読み・表記・注釈を検索", text: $search)
          .onChange(of: search) { _ in
            page = 0
            selection = nil
            message = ""
          }
        Button("クリア") { search = "" }.disabled(search.isEmpty)
        Button("更新") { revision += 1 }
      }
      Table(Array(rows.prefix(size)), selection: $selection) {
        TableColumn("読み", value: \.reading)
        TableColumn("表記", value: \.word)
        TableColumn("注釈", value: \.note)
      }.contextMenu(forSelectionType: PersonalEntry.ID.self) { ids in
        if let entry = rows.first(where: { ids.contains($0.id) }) {
          Button("編集…") { editor = Draft(entry) }
          Button("削除…") { removing = entry }
        }
      } primaryAction: { ids in
        if let entry = rows.first(where: { ids.contains($0.id) }) { editor = Draft(entry) }
      }
      HStack {
        Button("追加…") { editor = Draft() }
        Button("編集…") { editor = Draft(selected) }.disabled(selected == nil)
        Button("削除…") { removing = selected }.disabled(selected == nil)
        Spacer()
        Text(rows.isEmpty ? "該当なし" : "\(page*size+1)〜\(page*size+min(rows.count,size)) 件")
        Button("前へ") { page -= 1 }.disabled(page == 0)
        Button("次へ") { page += 1 }.disabled(rows.count <= size)
      }
      Text(message.isEmpty ? "変更は個人辞書に保存します。読み込み元のファイルは変更しません。" : message)
        .font(.caption).foregroundStyle(.secondary)
    }.padding(20).frame(width: 680, height: 480)
      .disabled(busy)
      .task(id: [search, String(page), String(revision)]) { await reload() }
      .sheet(item: $editor) { draft in
        EntryForm(original: draft.original, value: draft.value, busy: $busy, message: $message) {
          apply($0, replacing: draft.original)
        }
      }
      .alert(
        "個人辞書から削除しますか？",
        isPresented: Binding(
          get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
      ) { entry in
        Button("キャンセル", role: .cancel) {}
        Button("削除", role: .destructive) { apply(nil, replacing: entry) }
      } message: { entry in
        Text("「\(entry.reading)」→「\(entry.word)」")
      }
  }

  private func reload() async {
    selection = nil
    rows = []
    let query = search
    let offset = page * size
    let limit = size + 1
    do {
      try await Task.sleep(for: .milliseconds(120))
      let result = try await Task.detached(priority: .userInitiated) {
        try Store(url: Pipeline.historyDatabase).personalEntries(
          search: query, offset: offset, limit: limit)
      }.value
      try Task.checkCancellation()
      if result.isEmpty && page > 0 { page -= 1 } else { rows = result }
    } catch {
      if !Task.isCancelled { message = "辞書を読み込めませんでした。" }
    }
  }

  private func apply(_ entry: PersonalEntry?, replacing old: PersonalEntry?) {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await Task.detached(priority: .userInitiated) {
          let db = try Store(url: Pipeline.historyDatabase)
          if let entry {
            try db.savePersonal(entry, replacing: old)
          } else if let old {
            try db.deletePersonal(old)
          }
        }.value
        editor = nil
        message = entry == nil ? "削除しました。" : "保存しました。"
        revision += 1
      } catch PersonalEditError.duplicate {
        message = "同じ読みと表記が既にあります。"
      } catch PersonalEditError.stale {
        message = "辞書が変更されました。更新してからやり直してください。"
      } catch { message = "変更を保存できませんでした。" }
    }
  }
}

private struct EntryForm: View {
  @Environment(\.dismiss) private var dismiss
  let original: PersonalEntry?
  @State var value: PersonalEntry
  @Binding var busy: Bool
  @Binding var message: String
  let save: (PersonalEntry) -> Void

  var body: some View {
    Form {
      Text(original == nil ? "単語を追加" : "単語を編集").font(.headline)
      TextField("読み", text: $value.reading)
      TextField("表記", text: $value.word)
      TextField("注釈", text: $value.note)
      if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
      HStack {
        Button("キャンセル") {
          message = ""
          dismiss()
        }.keyboardShortcut(.cancelAction)
        Button("保存") { save(value) }.keyboardShortcut(.defaultAction)
          .disabled(!value.valid || original == value)
      }
    }.padding(24).frame(width: 440).disabled(busy)
      .onAppear { message = "" }
      .interactiveDismissDisabled()
  }
}
