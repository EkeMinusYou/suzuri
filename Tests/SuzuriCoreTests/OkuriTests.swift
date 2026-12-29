import Foundation
import SuzuriCore
import SuzuriHistory
import Testing

@Test func stickyOkuri() throws {
  var e = Editor(rules: try Rules("ka,か\nku,く\na,あ\nz:,：\nji,じ\ntt,っ,ッ,/,t\nta,た"))
  e.feed(":ka::k:")
  #expect(e.presentation.text == "▽か*k" && e.request == nil)
  e.feed("u")
  #expect(e.selecting && e.marked == "書く")
  let request = try #require(e.request)
  #expect(request.okuri?.key == "かk")
  _ = e.act(.cancel)
  #expect(e.presentation.text == "▽かく")
  _ = e.commit()
  e.feed(":kan:")
  #expect(e.presentation.text == "▽かん*")
  e.feed("ji")
  #expect(e.request?.okuri?.key == "かんj")
  _ = e.commit()
  e.feed(":a:tt")
  #expect(e.presentation.text == "▽あ*っt")
  e.feed("a")
  #expect(e.request?.okuri?.suffix == "った")
  _ = e.commit()
  e.feed(":kaz:")
  #expect(e.marked == "か：" && e.request != nil)
  _ = e.commit()
  e.feed(":ka:")
  _ = e.act(.backspace)
  #expect(e.presentation.text == "▽か")
  e.feed(": ")
  #expect(e.selecting && e.request?.okuri == nil)
}

@Test func explicitOkuriUsesSKKPersonalEntry() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("terms")
  try "かk /描/書/\nかく /角/".write(to: file, atomically: true, encoding: .utf8)
  var e = Editor(rules: try Rules("ka,か\nku,く"))
  var settings = Settings(rules: e.rules)
  settings.dictionary = file.path
  e.feed(":ka:ku")
  let job = try #require(e.request)
  let pipeline = Pipeline(weights: nil, database: folder.appendingPathComponent("test.sqlite"))
  e.receive(await pipeline.predict(job, settings: settings), for: job, openingMenu: true)
  #expect(e.candidates == ["描く", "書く", "かく"])
  _ = e.act(.space)
  let events = e.type(":")
  guard case .commit(let event) = events.first else {
    Issue.record("Missing commit")
    return
  }
  #expect(event.text == "書く" && e.presentation.text == "▽")
}

@Test func registrationCancelsToJoinedReadingAndRejectsStaleResults() throws {
  var e = Editor(rules: try Rules("ka,か\nku,く"))
  let settings = Settings(rules: e.rules)
  e.feed(":ka:ku")
  let job = try #require(e.request)
  e.receive(Response([job.pieces]), for: job, openingMenu: true)
  #expect(e.presentation.text == "[登録：か*く]")
  _ = e.key("escape", character: nil, settings: settings)
  e.receive(Response([job.pieces.merged("書く")]), for: job)
  #expect(e.presentation.text == "▽かく" && e.request?.okuri == nil)
}
