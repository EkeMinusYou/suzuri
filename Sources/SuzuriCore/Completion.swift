/// Character n-grams with variable-order backoff and a confidence cutoff.
public struct Completion: Sendable {
  private var counts = [String: [Character: Int]]()
  public init() {
    for sentence in [
      "いつもお世話になっております。", "お世話になっております。", "よろしくお願いいたします。", "どうぞよろしくお願いいたします。",
      "お疲れ様です。", "ご確認よろしくお願いいたします。", "ご確認いただけますでしょうか。", "ありがとうございます。",
      "ご連絡ありがとうございます。", "ご返信ありがとうございます。", "承知しました。", "申し訳ございません。",
      "お手数をおかけしますが、よろしくお願いいたします。", "お忙しいところ恐れ入ります。", "ご検討のほどよろしくお願いいたします。",
      "引き続きよろしくお願いいたします。", "おはようございます。", "お待たせしました。", "おめでとうございます。",
      "お時間をいただきありがとうございます。", "ご対応ありがとうございました。", "お知らせいたします。", "失礼いたします。",
    ] { train(sentence) }
  }
  public mutating func train(_ text: String) {
    var prefix = ""
    for c in text {
      for n in 3...10 where n <= prefix.count {
        counts[String(prefix.suffix(n)), default: [:]][c, default: 0] += 1
      }
      prefix = String(prefix.suffix(9)) + String(c)
    }
  }
  public func predict(_ text: String) -> String {
    guard let last = text.last, !"。！？".contains(last) else { return "" }
    var context = String(text.suffix(10))
    var output = ""
    for _ in 0..<20 {
      guard context.count >= 3,
        let distribution = stride(from: context.count, through: 3, by: -1).lazy.compactMap({
          [context] n in counts[String(context.suffix(n))]
        }).first,
        let (c, weight) = distribution.max(by: { $0.value < $1.value }),
        weight * 3 >= distribution.values.reduce(0, +) * 2
      else { break }
      output.append(c)
      context = String(context.suffix(9)) + String(c)
      if "。！？".contains(c) { break }
    }
    return output
  }
}
